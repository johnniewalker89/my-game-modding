using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading.Tasks;
using System.Windows;

namespace SCModLauncher;

public partial class MainWindow
{
    private bool _languageViewsReady;
    private bool _englishSelected;
    private bool _englishOperation;
    private bool _overviewShowsRuScUpdate;
    private string? _verifiedEnglishPath;
    private EnglishGameBuild? _verifiedEnglishBuild;

    private void InitializeLanguageViews()
    {
        EnglishGameTextOption.IsChecked = _englishSelected;
        RussianGameTextOption.IsChecked = !_englishSelected;
        _languageViewsReady = true;
        LivePathBox.TextChanged += (_, _) => UpdateLanguageViews();
        UpdateLanguageViews();
    }

    private void GameLanguageChanged(object sender, RoutedEventArgs e)
    {
        if (!_languageViewsReady || _englishOperation)
            return;

        _englishSelected = ReferenceEquals(sender, EnglishGameTextOption);
        RefreshLocalizationStatusLocal();
        SaveLauncherState();
    }

    private void OverviewLocalizationAction(object sender, RoutedEventArgs e)
    {
        if (_overviewShowsRuScUpdate)
            UpdateLocalization(sender, e);
        else
            ShowLocalization(sender, e);
    }

    private void UpdateLanguageViews()
    {
        if (!_languageViewsReady)
            return;

        var ruVisibility = _englishSelected ? Visibility.Collapsed : Visibility.Visible;
        RuScActionsPanel.Visibility = ruVisibility;
        RuScInfoPanel.Visibility = ruVisibility;
        EnglishGameTextPanel.Visibility = _englishSelected ? Visibility.Visible : Visibility.Collapsed;
        RestoreEnglishGameTextButton.Visibility = Visibility.Collapsed;
        var canRestore = false;

        _overviewShowsRuScUpdate = false;
        var valid = TryResolveLivePath(LivePathBox.Text, out var gamePath);
        var actualSlot = "";
        var buildStatus = "Выбери папку Star Citizen.";
        if (valid)
        {
            try
            {
                actualSlot = EnglishLocalizationInstallation.ReadLanguage(Path.Combine(gamePath, "user.cfg"));
                if (_englishSelected)
                {
                    var build = EnglishGameBuild.Read(gamePath);
                    var verified = _verifiedEnglishBuild == build &&
                        string.Equals(_verifiedEnglishPath, gamePath, StringComparison.OrdinalIgnoreCase);
                    buildStatus = verified
                        ? $"Английская основа проверена · сборка {build.Change}"
                        : $"Сборка {build.Change} · английскую основу проверим при применении";
                    var installation = new EnglishLocalizationInstallation(gamePath, _rootPath);
                    canRestore = installation.CanRestore;
                    if (canRestore)
                        RestoreEnglishGameTextButton.Visibility = Visibility.Visible;
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException or InvalidOperationException or ArgumentException or System.Collections.Generic.KeyNotFoundException)
            {
                buildStatus = "Проверь папку игры и её локальные файлы.";
            }
        }

        if (_englishSelected)
            EnglishGameTextStatus.Text = buildStatus;
        if (!valid)
        {
            OverviewLocalizationVersionText.Text = "Папка игры не выбрана";
            OverviewLocalizationStatusText.Text = "";
        }
        else if (actualSlot == LocalizationSlot)
        {
            _overviewShowsRuScUpdate = !_englishSelected;
            if (_englishSelected)
                OverviewLocalizationStatusText.Text = "Английский выбран · ждёт применения";
        }
        else
        {
            OverviewLocalizationVersionText.Text = actualSlot switch
            {
                "english" => "Текст игры на английском",
                "" => "Язык игры не определён",
                _ => actualSlot
            };
            OverviewLocalizationStatusText.Text = _englishSelected
                ? (actualSlot == "english" ? "" : "Английский выбран · ждёт применения")
                : "RuSC выбран · ждёт применения";
        }

        OverviewUpdateLocalizationButton.Content = _overviewShowsRuScUpdate ? T("updateLocalization") : "Открыть";
        OverviewUpdateLocalizationButton.IsEnabled = !_englishOperation &&
            (_overviewShowsRuScUpdate ? UpdateLocalizationButton.IsEnabled : true);
        RestoreEnglishGameTextButton.IsEnabled = !_englishOperation;
        EnglishBackupRestoreButton.IsEnabled = canRestore && !_englishOperation;
        EnglishBackupStatus.Text = canRestore
            ? "Сохранён файл и прежний языковой режим до применения английских подсказок."
            : "Для этой установки пока нет бэкапа английской локализации.";
    }

    private async Task ApplyEnglishGameTextAsync(string gamePath)
    {
        var work = Path.Combine(Path.GetTempPath(), $"sc-english-{Guid.NewGuid():N}");
        SetEnglishOperation(true);
        var applying = false;
        var completed = false;
        try
        {
            var installation = new EnglishLocalizationInstallation(gamePath, _rootPath);
            var target = await Task.Run(installation.Inspect);
            var replace = target.Foreign && System.Windows.MessageBox.Show(this,
                "Найден сторонний английский global.ini. Сохранить его в бэкап и применить подсказки на штатной основе?",
                "Английская локализация", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) == MessageBoxResult.Yes;
            if (target.Foreign && !replace)
                return;

            applying = true;
            var elapsed = Stopwatch.StartNew();
            AddHeadingLog("Предстартовая проверка LIVE...");
            StartBackendProgress("Английский · проверка кэша", softCap: 96);
            var preflight = await RunProcessAsync("powershell.exe",
                BuildBackendArguments(BackendRunMode.CachePreflight, null).ToString(), timeout: PreflightProcessTimeout);
            if (!ReportApplyPreflight(preflight))
                return;
            AddHeadingLog(T("runningLiveApply"));

            SetBackendProgressStage("Английский · чтение базы", 8);
            SetJournalState("Читаю английскую основу текущей сборки.");
            var build = await Task.Run(() => EnglishGameBuild.Read(gamePath));
            await Task.Run(() =>
            {
                var stock = EnglishGameText.Read(gamePath, build);
                Directory.CreateDirectory(work);
                File.WriteAllBytes(Path.Combine(work, "stock.ini"), stock);
            });
            _verifiedEnglishBuild = build;
            _verifiedEnglishPath = gamePath;
            SetBackendProgressStage("Английский · сборка подсказок", 12);
            SetJournalState("Добавляю подсказки к английскому тексту.");
            var options = WriteSelectedOptionsFile();
            ProcessResult result;
            string diagnostic;
            try
            {
                var arguments = BuildBackendArguments(BackendRunMode.LiveApply, options);
                arguments.Append(" -EnglishWorkDirectory ").Append(Quote(work));
                result = await RunProcessAsync("powershell.exe", arguments.ToString(),
                    line => HandleBackendProgressLine(BackendRunMode.LiveApply, line), LiveApplyProcessTimeout);
                diagnostic = WriteBackendDiagnosticLog(BackendRunMode.LiveApply, result, LiveApplyProcessTimeout);
                if (result.ExitCode != 0)
                {
                    AddPathLog("Диагностика", diagnostic);
                    throw new InvalidOperationException(string.IsNullOrWhiteSpace(result.Error)
                        ? "Сборка подсказок остановлена. Подробности в диагностике."
                        : ShortError(result.Error.Trim()));
                }
            }
            finally
            {
                TryDelete(options);
            }

            SetBackendProgressStage("Английский · применение в LIVE", 92);
            var changed = await Task.Run(() => installation.Apply(target, build,
                File.ReadAllBytes(Path.Combine(work, "preview.ini")), replace));
            completed = true;
            StopBackendProgress(success: true);
            AddLiveApplySummary(result.Output, elapsed.Elapsed, diagnostic, changed, changed ? installation.BackupPath : null);
        }
        catch (Exception ex)
        {
            AddError(ShortError(ex.Message));
        }
        finally
        {
            if (applying && !completed)
                StopBackendProgress(success: false);
            TryDelete(Path.Combine(work, "preview.ini"));
            TryDelete(Path.Combine(work, "stock.ini"));
            try { if (Directory.Exists(work)) Directory.Delete(work); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            SetEnglishOperation(false);
            RefreshLocalizationStatusLocal();
        }
    }

    private async void RestoreEnglishGameText(object sender, RoutedEventArgs e)
    {
        if (_englishOperation || !EnsureLivePathSelected())
            return;

        var installation = new EnglishLocalizationInstallation(LivePathBox.Text.Trim(), _rootPath);
        SetEnglishOperation(true);
        try
        {
            await Task.Run(installation.Restore);
            SetJournalState("Английские подсказки убраны.");
            AddHeadingLog("Предыдущая английская локализация восстановлена.");
        }
        catch (Exception ex)
        {
            AddError(ShortError(ex.Message));
        }
        finally
        {
            SetEnglishOperation(false);
            RefreshLocalizationStatusLocal();
        }
    }

    private void SetEnglishOperation(bool running)
    {
        _englishOperation = running;
        GameLanguageChooser.IsEnabled = !running;
        LivePathBox.IsReadOnly = running;
        BrowseButton.IsEnabled = !running;
        CheckPathButton.IsEnabled = !running;
        DryRunButton.IsEnabled = !running;
        WarmCacheButton.IsEnabled = !running;
        ApplyLiveButton.IsEnabled = !running;
        RestoreBackupButton.IsEnabled = !running;
        UpdateLanguageViews();
    }

    private void ActivateRuScAfterApply(string gamePath)
    {
        var configPath = Path.Combine(gamePath, "user.cfg");
        if (EnglishLocalizationInstallation.ReadLanguage(configPath) == LocalizationSlot)
            return;

        var current = File.Exists(configPath) ? File.ReadAllBytes(configPath) : null;
        var updated = EnglishLocalizationInstallation.SetLanguage(current, LocalizationSlot);
        var stamp = DateTime.UtcNow.ToString("yyyyMMdd-HHmmssfff", System.Globalization.CultureInfo.InvariantCulture);
        BackupFileIfExists(configPath, $"user.cfg.{stamp}.before-rusc-activation.bak");
        var temp = configPath + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllBytes(temp, updated);
            File.Move(temp, configPath, overwrite: true);
        }
        finally
        {
            TryDelete(temp);
        }
        AddMetricLog("Выбран русский текст игры (RuSC).");
    }
}
