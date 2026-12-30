using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;

namespace SCModLauncher;

internal sealed class EnglishLocalizationInstallation
{
    private const int MaxIniBytes = 32 * 1024 * 1024;
    private const int MaxConfigBytes = 1024 * 1024;
    private static readonly UTF8Encoding Utf8 = new(false, true);
    private static readonly Regex LanguageLine = new(
        @"^(?<prefix>\uFEFF?[ \t]*g_language[ \t]*=[ \t]*)(?<slot>""[^""\r\n]*""|[^ \t\r\n;#]+)",
        RegexOptions.Multiline | RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    private readonly string _gamePath;
    private readonly string _target;
    private readonly string _config;
    private readonly string _receiptPath;
    private readonly string _pathKey;

    public EnglishLocalizationInstallation(string gamePath, string launcherRoot)
    {
        _gamePath = Path.TrimEndingDirectorySeparator(Path.GetFullPath(gamePath));
        _target = Path.Combine(_gamePath, "data", "Localization", "english", "global.ini");
        _config = Path.Combine(_gamePath, "user.cfg");
        _pathKey = Hash(Utf8.GetBytes(_gamePath.ToUpperInvariant()));
        _receiptPath = Path.Combine(launcherRoot, "backups", "english", _pathKey + ".json");
    }

    public bool CanRestore => File.Exists(_receiptPath);
    public string BackupPath => _receiptPath;

    public EnglishTarget Inspect()
    {
        ValidateGamePaths();
        var existing = ReadFile(_target, MaxIniBytes);
        var config = ReadFile(_config, MaxConfigBytes);
        var receipt = ReadReceipt();
        var existingHash = HashOrNull(existing);
        var owned = receipt is not null && receipt.AppliedIniHash == existingHash;
        var foreign = existing is not null && !owned;
        return new EnglishTarget(existingHash, HashOrNull(config), foreign);
    }

    public bool Apply(EnglishTarget expected, EnglishGameBuild build, byte[] result, bool replaceForeign)
    {
        if (result.Length == 0 || result.Length > MaxIniBytes)
            throw new InvalidDataException("Патч английской таблицы пуст или слишком велик.");

        return Locked(() =>
        {
            if (EnglishGameBuild.Read(_gamePath) != build || Inspect() != expected)
                throw new IOException("Сборка, английский файл или user.cfg изменились. Повтори проверку.");

            if (expected.Foreign && !replaceForeign)
                throw new InvalidOperationException("Сторонний английский global.ini требует явного выбора.");

            var oldReceipt = ReadReceipt();
            var beforeIni = ReadFile(_target, MaxIniBytes);
            var beforeConfig = ReadFile(_config, MaxConfigBytes);
            var configAfter = SetLanguage(beforeConfig, "english");
            var existingIsOurs = oldReceipt is not null && oldReceipt.AppliedIniHash == expected.IniHash;
            var beforeConfigIsOurs = oldReceipt is not null && oldReceipt.AppliedConfigHash == expected.ConfigHash;
            var newIniHash = Hash(result);
            var newConfigHash = Hash(configAfter);
            if (existingIsOurs && expected.IniHash == newIniHash && expected.ConfigHash == newConfigHash)
                return false;

            // Record the original before publishing the two game files. Re-applying never replaces the clean backup.
            var receipt = new EnglishReceipt(
                _gamePath, build.Change, existingIsOurs ? oldReceipt!.OriginalIniBuild : build.Change,
                existingIsOurs ? oldReceipt!.OriginalIni : beforeIni,
                beforeConfigIsOurs ? oldReceipt!.OriginalConfig : beforeConfig,
                beforeConfigIsOurs ? oldReceipt!.ConfigWasChanged : !Same(beforeConfig, configAfter),
                newIniHash, newConfigHash);
            Commit(
                (_receiptPath, ReadFile(_receiptPath, MaxIniBytes * 2), JsonSerializer.SerializeToUtf8Bytes(receipt)),
                (_target, beforeIni, result),
                (_config, beforeConfig, configAfter));
            return true;
        });
    }

    public void Restore()
    {
        Locked(() =>
        {
            ValidateGamePaths();
            var receipt = ReadReceipt() ?? throw new InvalidOperationException("Нет сохранённого состояния английского режима.");
            var beforeIni = ReadFile(_target, MaxIniBytes);
            var beforeConfig = ReadFile(_config, MaxConfigBytes);
            if (beforeIni is not null && Hash(beforeIni) != receipt.AppliedIniHash)
                throw new IOException("Английский файл изменён другой программой. Откат остановлен.");
            if (receipt.OriginalIni is not null && EnglishGameBuild.Read(_gamePath).Change != receipt.OriginalIniBuild)
                throw new IOException("Сохранённый сторонний файл от предыдущей сборки. Его копия осталась в бэкапе.");

            var configAfter = beforeConfig;
            if (receipt.ConfigWasChanged && ReadLanguage(beforeConfig) == "english")
            {
                if (HashOrNull(beforeConfig) != receipt.AppliedConfigHash)
                    throw new IOException("user.cfg изменён после применения. Откат остановлен, чтобы сохранить настройки.");
                configAfter = receipt.OriginalConfig;
            }

            Commit(
                (_config, beforeConfig, configAfter),
                (_target, beforeIni, receipt.OriginalIni),
                (_receiptPath, ReadFile(_receiptPath, MaxIniBytes * 2), null));
            return true;
        });
    }

    public static string ReadLanguage(byte[]? bytes)
    {
        if (bytes is null)
            return "english";
        var matches = LanguageLine.Matches(ReadConfig(bytes));
        return matches.Count == 0 ? "english" : matches[^1].Groups["slot"].Value.Trim('"').ToLowerInvariant();
    }

    public static string ReadLanguage(string path) => ReadLanguage(ReadFile(path, MaxConfigBytes));

    public static byte[] SetLanguage(byte[]? config, string slot)
    {
        var text = config is null ? "" : ReadConfig(config);
        var matches = LanguageLine.Matches(text);
        if (matches.Count == 1 && string.Equals(ReadLanguage(config), slot, StringComparison.OrdinalIgnoreCase))
            return config!;

        if (matches.Count == 0)
        {
            var newline = text.Contains("\r\n", StringComparison.Ordinal) || !text.Contains('\n') ? "\r\n" : "\n";
            if (text.Length != 0 && !text.EndsWith('\n'))
                text += newline;
            text += $"g_language = {slot}{newline}";
        }
        else
        {
            // Normalize all active assignments so the effective slot does not depend on their precedence.
            text = LanguageLine.Replace(text, match => match.Groups["prefix"].Value + slot);
        }

        return Utf8.GetBytes(text);
    }

    private static string ReadConfig(byte[] bytes)
    {
        // Keep a UTF-8 BOM, if present, in the decoded text so it round-trips with other settings.
        var text = Utf8.GetString(bytes);
        if (text.Contains('\0'))
            throw new InvalidDataException("Кодировка user.cfg не поддерживается. Ожидается UTF-8.");
        return text;
    }

    private EnglishReceipt? ReadReceipt()
    {
        var bytes = ReadFile(_receiptPath, MaxIniBytes * 2);
        if (bytes is null)
            return null;
        var receipt = JsonSerializer.Deserialize<EnglishReceipt>(bytes)
            ?? throw new InvalidDataException("Бэкап английского режима повреждён.");
        if (!string.Equals(receipt.GamePath, _gamePath, StringComparison.OrdinalIgnoreCase) ||
            receipt.AppliedIniHash?.Length != 64 || receipt.AppliedConfigHash?.Length != 64)
            throw new InvalidDataException("Бэкап английского режима не соответствует выбранной установке.");
        return receipt;
    }

    private void ValidateGamePaths()
    {
        // A linked localization directory could send a write to a different installation.
        var current = _target;
        while (!string.Equals(current, _gamePath, StringComparison.OrdinalIgnoreCase))
        {
            RejectLink(current);
            current = Path.GetDirectoryName(current)!;
        }
        RejectLink(_config);
    }

    private static void RejectLink(string path)
    {
        try
        {
            if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Путь к локализации проходит через символическую ссылку.");
        }
        catch (FileNotFoundException) { }
        catch (DirectoryNotFoundException) { }
    }

    private T Locked<T>(Func<T> action)
    {
        using var mutex = new Mutex(false, "Local\\SCModLauncher-English-" + _pathKey);
        var acquired = false;
        try
        {
            try { acquired = mutex.WaitOne(TimeSpan.FromSeconds(5)); }
            catch (AbandonedMutexException) { acquired = true; }
            if (!acquired)
                throw new IOException("Другой экземпляр лаунчера уже применяет английскую локализацию.");
            return action();
        }
        finally
        {
            if (acquired) mutex.ReleaseMutex();
        }
    }

    private static byte[]? ReadFile(string path, int maxBytes)
    {
        if (!File.Exists(path))
            return null;
        using var file = File.OpenRead(path);
        if (file.Length > maxBytes)
            throw new IOException($"Файл {Path.GetFileName(path)} превышает допустимый размер.");
        var bytes = new byte[(int)file.Length];
        file.ReadExactly(bytes);
        return bytes;
    }

    private static string Hash(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes));
    private static string? HashOrNull(byte[]? bytes) => bytes is null ? null : Hash(bytes);
    private static bool Same(byte[]? left, byte[]? right) =>
        left is null ? right is null : right is not null && left.AsSpan().SequenceEqual(right);

    private void Commit(params (string Path, byte[]? Before, byte[]? After)[] files)
    {
        var changed = new Stack<(string Path, byte[]? Before)>();
        try
        {
            foreach (var file in files.Where(file => !Same(file.Before, file.After)))
            {
                Write(file.Path, file.After);
                changed.Push((file.Path, file.Before));
            }
        }
        catch (Exception error)
        {
            var rollbackErrors = new List<Exception>();
            foreach (var file in changed)
            {
                if (file.Path == _receiptPath && rollbackErrors.Count != 0)
                    continue;
                try { Write(file.Path, file.Before); }
                catch (Exception rollbackError) { rollbackErrors.Add(rollbackError); }
            }
            if (rollbackErrors.Count != 0)
                throw new IOException("Запись прервалась, автоматический откат не завершился.",
                    new AggregateException(new[] { error }.Concat(rollbackErrors)));
            throw;
        }
    }

    private static void Write(string path, byte[]? bytes)
    {
        if (bytes is null)
        {
            File.Delete(path);
            return;
        }

        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temp, path, overwrite: true);
        }
        finally
        {
            File.Delete(temp);
        }
    }

    private sealed record EnglishReceipt(string GamePath, string AppliedBuild, string OriginalIniBuild,
        byte[]? OriginalIni, byte[]? OriginalConfig, bool ConfigWasChanged, string AppliedIniHash, string AppliedConfigHash);
}

internal sealed record EnglishTarget(string? IniHash, string? ConfigHash, bool Foreign);
