using System;
using System.Buffers.Binary;
using System.IO;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using ZstdSharp;

namespace SCModLauncher;

internal sealed record EnglishGameBuild(string Branch, string Change, long ArchiveSize, DateTime ArchiveModifiedAt)
{
    public static EnglishGameBuild Read(string gamePath)
    {
        using var manifest = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(gamePath, "build_manifest.id")));
        var data = manifest.RootElement.GetProperty("Data");
        var branch = data.GetProperty("Branch").GetString();
        var changeValue = data.GetProperty("RequestedP4ChangeNum");
        var change = changeValue.ValueKind == JsonValueKind.String ? changeValue.GetString() : changeValue.GetRawText();
        if (string.IsNullOrWhiteSpace(branch) || string.IsNullOrWhiteSpace(change) ||
            !long.TryParse(change, out var changeNumber) || changeNumber <= 0)
        {
            throw new InvalidDataException("Сборка Star Citizen не определена по build_manifest.id.");
        }

        var archive = new FileInfo(Path.Combine(gamePath, "Data.p4k"));
        return new EnglishGameBuild(branch, change, archive.Length, archive.LastWriteTimeUtc);
    }
}

internal static class EnglishGameText
{
    private const int MaxTextSize = 32 * 1024 * 1024;
    private const long MaxDirectorySize = 1024L * 1024 * 1024;
    private const string EntryName = "Data\\Localization\\english\\global.ini";
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);

    public static byte[] Read(string gamePath, EnglishGameBuild expectedBuild)
    {
        if (EnglishGameBuild.Read(gamePath) != expectedBuild)
        {
            throw new IOException("Сборка игры изменилась. Выбери папку заново и повтори.");
        }

        using var file = new FileStream(Path.Combine(gamePath, "Data.p4k"), FileMode.Open, FileAccess.Read, FileShare.Read);
        using var archive = new BufferedStream(file, 1024 * 1024);
        var entry = FindEntry(archive);
        var content = ReadEntry(archive, entry);
        if (EnglishGameBuild.Read(gamePath) != expectedBuild)
        {
            throw new IOException("Data.p4k изменился во время подготовки английской основы.");
        }

        return content;
    }

    private static (long Offset, long Size) ReadDirectoryLocation(Stream archive)
    {
        var tail = new byte[(int)Math.Min(archive.Length, ushort.MaxValue + 22L)];
        var tailOffset = archive.Length - tail.Length;
        archive.Position = tailOffset;
        archive.ReadExactly(tail);
        Span<byte> locator = stackalloc byte[20];
        Span<byte> directory = stackalloc byte[56];
        for (var index = tail.Length - 22; index >= 0; index--)
        {
            var candidate = tail.AsSpan(index);
            if (BinaryPrimitives.ReadUInt32LittleEndian(candidate) != 0x06054b50 ||
                BinaryPrimitives.ReadUInt16LittleEndian(candidate[20..]) > candidate.Length - 22)
            {
                continue;
            }

            var size = BinaryPrimitives.ReadUInt32LittleEndian(candidate[12..]);
            var offset = BinaryPrimitives.ReadUInt32LittleEndian(candidate[16..]);
            var locatorOffset = tailOffset + index - 20;
            if (locatorOffset >= 0)
            {
                archive.Position = locatorOffset;
                archive.ReadExactly(locator);
                if (BinaryPrimitives.ReadUInt32LittleEndian(locator) == 0x07064b50)
                {
                    if (BinaryPrimitives.ReadUInt32LittleEndian(locator[4..]) != 0 ||
                        BinaryPrimitives.ReadUInt32LittleEndian(locator[16..]) != 1)
                    {
                        throw new InvalidDataException("Многотомный Data.p4k не поддерживается.");
                    }

                    var endOffset = checked((long)BinaryPrimitives.ReadUInt64LittleEndian(locator[8..]));
                    if (endOffset > locatorOffset - 56)
                    {
                        throw new InvalidDataException("Неверное положение каталога ZIP64 в Data.p4k.");
                    }

                    archive.Position = endOffset;
                    archive.ReadExactly(directory);
                    if (BinaryPrimitives.ReadUInt32LittleEndian(directory) != 0x06064b50)
                    {
                        throw new InvalidDataException("Каталог ZIP64 в Data.p4k повреждён.");
                    }

                    var directoryOffset = checked((long)BinaryPrimitives.ReadUInt64LittleEndian(directory[48..]));
                    var directorySize = checked((long)BinaryPrimitives.ReadUInt64LittleEndian(directory[40..]));
                    if (directorySize > endOffset || directoryOffset > endOffset - directorySize)
                        throw new InvalidDataException("Каталог ZIP64 перекрывает служебные записи Data.p4k.");
                    return (directoryOffset, directorySize);
                }
            }

            if (BinaryPrimitives.ReadUInt16LittleEndian(candidate[20..]) == candidate.Length - 22 &&
                size != uint.MaxValue && offset != uint.MaxValue &&
                BinaryPrimitives.ReadUInt32LittleEndian(candidate[4..]) == 0)
            {
                return (offset, size);
            }

        }

        throw new InvalidDataException("Не найден каталог Data.p4k.");
    }

    private static ArchiveEntry FindEntry(Stream archive)
    {
        var (offset, size) = ReadDirectoryLocation(archive);
        if (size <= 0 || size > MaxDirectorySize || offset > archive.Length - size)
        {
            throw new InvalidDataException("Размер каталога Data.p4k выходит за допустимые границы.");
        }

        var end = offset + size;
        archive.Position = offset;
        Span<byte> header = stackalloc byte[46];
        Span<byte> name = stackalloc byte[EntryName.Length];
        ArchiveEntry? result = null;
        while (archive.Position < end)
        {
            if (end - archive.Position < header.Length)
            {
                throw new InvalidDataException("Неполная запись каталога Data.p4k.");
            }

            archive.ReadExactly(header);
            if (BinaryPrimitives.ReadUInt32LittleEndian(header) != 0x02014b50)
            {
                throw new InvalidDataException("Неверная запись каталога Data.p4k.");
            }

            var nameSize = BinaryPrimitives.ReadUInt16LittleEndian(header[28..]);
            var extraSize = BinaryPrimitives.ReadUInt16LittleEndian(header[30..]);
            var commentSize = BinaryPrimitives.ReadUInt16LittleEndian(header[32..]);
            var next = archive.Position + nameSize + extraSize + commentSize;
            if (next > end)
            {
                throw new InvalidDataException("Запись каталога выходит за границы Data.p4k.");
            }

            if (nameSize == name.Length)
            {
                archive.ReadExactly(name);
                if (Encoding.ASCII.GetString(name).Replace('/', '\\').Equals(EntryName, StringComparison.OrdinalIgnoreCase))
                {
                    if (result is not null)
                    {
                        throw new InvalidDataException("В Data.p4k найдено несколько английских таблиц.");
                    }

                    var extra = new byte[extraSize];
                    archive.ReadExactly(extra);
                    result = ReadEntryMetadata(header, extra);
                }
            }

            archive.Position = next;
        }

        return result ?? throw new InvalidDataException("В Data.p4k нет штатного английского global.ini.");
    }

    private static ArchiveEntry ReadEntryMetadata(ReadOnlySpan<byte> header, ReadOnlySpan<byte> extra)
    {
        var flags = BinaryPrimitives.ReadUInt16LittleEndian(header[8..]);
        if ((flags & (1 | 64 | 8192)) != 0)
        {
            throw new InvalidDataException("Английская таблица Data.p4k недоступна для обычного чтения.");
        }

        long packed = BinaryPrimitives.ReadUInt32LittleEndian(header[20..]);
        long unpacked = BinaryPrimitives.ReadUInt32LittleEndian(header[24..]);
        long offset = BinaryPrimitives.ReadUInt32LittleEndian(header[42..]);
        if (packed == uint.MaxValue || unpacked == uint.MaxValue || offset == uint.MaxValue)
        {
            while (extra.Length >= 4)
            {
                var id = BinaryPrimitives.ReadUInt16LittleEndian(extra);
                var length = BinaryPrimitives.ReadUInt16LittleEndian(extra[2..]);
                extra = extra[4..];
                if (length > extra.Length)
                {
                    throw new InvalidDataException("Неверное поле ZIP64 для global.ini.");
                }

                if (id == 1)
                {
                    var values = extra[..length];
                    if (unpacked == uint.MaxValue) unpacked = ReadZip64Value(ref values);
                    if (packed == uint.MaxValue) packed = ReadZip64Value(ref values);
                    if (offset == uint.MaxValue) offset = ReadZip64Value(ref values);
                    break;
                }

                extra = extra[length..];
            }
        }

        if (packed <= 0 || packed > MaxTextSize || unpacked <= 0 || unpacked > MaxTextSize || offset == uint.MaxValue)
        {
            throw new InvalidDataException("Размер или положение английской таблицы недействительны.");
        }

        return new ArchiveEntry(offset, (int)packed, (int)unpacked,
            BinaryPrimitives.ReadUInt16LittleEndian(header[10..]), BinaryPrimitives.ReadUInt32LittleEndian(header[16..]));
    }

    private static long ReadZip64Value(ref ReadOnlySpan<byte> values)
    {
        if (values.Length < 8)
        {
            throw new InvalidDataException("Поле ZIP64 для global.ini обрезано.");
        }

        var value = checked((long)BinaryPrimitives.ReadUInt64LittleEndian(values));
        values = values[8..];
        return value;
    }

    private static byte[] ReadEntry(Stream archive, ArchiveEntry entry)
    {
        archive.Position = entry.Offset;
        Span<byte> header = stackalloc byte[30];
        archive.ReadExactly(header);
        if (BinaryPrimitives.ReadUInt32LittleEndian(header) != 0x04034b50 ||
            (BinaryPrimitives.ReadUInt16LittleEndian(header[6..]) & (1 | 64 | 8192)) != 0 ||
            BinaryPrimitives.ReadUInt16LittleEndian(header[8..]) != entry.Method ||
            BinaryPrimitives.ReadUInt16LittleEndian(header[26..]) != EntryName.Length)
        {
            throw new InvalidDataException("Заголовок английской таблицы не совпал с каталогом Data.p4k.");
        }

        Span<byte> name = stackalloc byte[EntryName.Length];
        archive.ReadExactly(name);
        if (!Encoding.ASCII.GetString(name).Replace('/', '\\').Equals(EntryName, StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidDataException("Путь к английской таблице не совпал с каталогом Data.p4k.");
        }

        archive.Position += BinaryPrimitives.ReadUInt16LittleEndian(header[28..]);
        var packed = new byte[entry.PackedSize];
        archive.ReadExactly(packed);
        var decoded = new byte[entry.Size];
        switch (entry.Method)
        {
            case 0 when packed.Length == decoded.Length:
                decoded = packed;
                break;
            case 8:
                using (var stream = new DeflateStream(new MemoryStream(packed, writable: false), CompressionMode.Decompress))
                {
                    stream.ReadExactly(decoded);
                    if (stream.ReadByte() != -1) throw new InvalidDataException("Размер английской таблицы не совпал.");
                }
                break;
            case 93:
            case 100:
                using (var decoder = new Decompressor())
                {
                    if (decoder.Unwrap(packed.AsSpan(), decoded.AsSpan()) != decoded.Length)
                        throw new InvalidDataException("Размер английской таблицы не совпал.");
                }
                break;
            default:
                throw new InvalidDataException("Метод сжатия английской таблицы не поддерживается.");
        }

        if (entry.Checksum != Checksum(decoded, 0x82f63b78) && entry.Checksum != Checksum(decoded, 0xedb88320))
            throw new InvalidDataException("Контрольная сумма английской таблицы не совпала.");

        var text = StrictUtf8.GetString(decoded);
        if (!text.Contains('\n') || !text.Contains('=') || text.Contains('\0'))
            throw new InvalidDataException("Штатная английская таблица не похожа на global.ini.");
        return decoded;
    }

    private static uint Checksum(ReadOnlySpan<byte> data, uint polynomial)
    {
        Span<uint> table = stackalloc uint[256];
        for (var index = 0; index < table.Length; index++)
        {
            var value = (uint)index;
            for (var bit = 0; bit < 8; bit++)
                value = (value & 1) == 0 ? value >> 1 : (value >> 1) ^ polynomial;
            table[index] = value;
        }

        var checksum = uint.MaxValue;
        foreach (var value in data)
            checksum = (checksum >> 8) ^ table[(int)((checksum ^ value) & 0xff)];
        return ~checksum;
    }

    private sealed record ArchiveEntry(long Offset, int PackedSize, int Size, ushort Method, uint Checksum);
}
