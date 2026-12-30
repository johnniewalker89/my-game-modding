param(
    [string]$AppPath = '',
    [switch]$Build,
    [string]$EnglishApplyFixture,
    [string]$LanguageSwitchFixture,
    [string]$RuScRemovalFixture,
    [int]$TimeoutSeconds = 20
)

$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectDir = Split-Path -Parent $ScriptDir

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )

    if (-not $Condition) {
        throw "ASSERT FAILED: $Message"
    }
}

function Wait-Until {
    param(
        [scriptblock]$Condition,
        [string]$Message,
        [int]$Seconds = $TimeoutSeconds
    )

    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        $value = & $Condition
        if ($value) {
            return $value
        }

        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)

    throw "Timed out: $Message"
}

function Find-ByAutomationId {
    param(
        [System.Windows.Automation.AutomationElement]$Root,
        [string]$AutomationId
    )

    $condition = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty,
        $AutomationId
    )
    return $Root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
}

function Invoke-Button {
    param([System.Windows.Automation.AutomationElement]$Button)

    $null = Wait-Until -Message "button should be enabled" -Condition {
        if ($Button.Current.IsEnabled) { return $true }
    }
    $pattern = $Button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
    $pattern.Invoke()
}

function Get-AutomationText {
    param([System.Windows.Automation.AutomationElement]$Element)

    try {
        $textPattern = $Element.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern)
        if ($textPattern) {
            return $textPattern.DocumentRange.GetText(-1)
        }
    }
    catch {
    }

    try {
        $valuePattern = $Element.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
        if ($valuePattern) {
            return [string]$valuePattern.Current.Value
        }
    }
    catch {
    }

    return ''
}

if ($Build) {
    & (Join-Path $ScriptDir 'Build-WpfLauncher.ps1') | Out-Host
}

if ([string]::IsNullOrWhiteSpace($AppPath)) {
    $AppPath = Join-Path $ProjectDir 'app\SCModLauncher.exe'
}

if (-not (Test-Path -LiteralPath $AppPath -PathType Leaf)) {
    throw "Launcher executable not found: $AppPath"
}

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

$process = $null
try {
    $process = Start-Process -FilePath $AppPath -WorkingDirectory (Split-Path -Parent $AppPath) -WindowStyle Hidden -PassThru
    try {
        [void]$process.WaitForInputIdle(7000)
    }
    catch {
    }

    $window = Wait-Until -Message 'launcher window should open' -Condition {
        $condition = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::ProcessIdProperty,
            $process.Id
        )
        [System.Windows.Automation.AutomationElement]::RootElement.FindFirst(
            [System.Windows.Automation.TreeScope]::Children,
            $condition
        )
    }

    Assert-True ($window.Current.Name -eq 'SC Mod Launcher') 'Window title should be SC Mod Launcher.'

    if ($RuScRemovalFixture) {
        $fixture = (Resolve-Path -LiteralPath $RuScRemovalFixture).ProviderPath
        $isolatedRoot = [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($AppPath)))
        Assert-True ((Split-Path -Parent $fixture) -eq $isolatedRoot -and (Split-Path -Leaf $fixture) -eq 'fixture-rusc-removal') 'Removal must target its fixture beside the test package.'
        $liveBox = Find-ByAutomationId -Root $window -AutomationId 'LivePathBox'
        $value = $liveBox.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
        Assert-True ($value.Current.Value -eq $fixture) 'Launcher is configured for the RuSC removal fixture.'
        $ruScIni = Join-Path $fixture 'data\Localization\korean_(south_korea)\global.ini'
        $englishIni = Join-Path $fixture 'data\Localization\english\global.ini'
        $languages = Join-Path $fixture 'data\languages.ini'
        $cfg = Join-Path $fixture 'user.cfg'
        $protected = @(Get-FileHash -LiteralPath $englishIni,$languages,$cfg -Algorithm SHA256)
        Invoke-Button -Button (Find-ByAutomationId -Root $window -AutomationId 'LocalizationNavButton')
        $remove = Wait-Until -Message 'RuSC removal should be available on the fixture' -Condition {
            $candidate = Find-ByAutomationId -Root $window -AutomationId 'RemoveLocalizationButton'
            if ($candidate -and $candidate.Current.IsEnabled) { return $candidate }
        }
        Invoke-Button -Button $remove
        $null = Wait-Until -Message 'RuSC removal should complete' -Condition {
            if (-not (Test-Path -LiteralPath $ruScIni) -and -not $remove.Current.IsEnabled) { return $true }
        }
        foreach ($entry in $protected) {
            Assert-True (Test-Path -LiteralPath $entry.Path -PathType Leaf) "RuSC removal must preserve $([IO.Path]::GetFileName($entry.Path))."
            Assert-True ((Get-FileHash -LiteralPath $entry.Path -Algorithm SHA256).Hash -eq $entry.Hash) "RuSC removal must leave $([IO.Path]::GetFileName($entry.Path)) unchanged."
        }
        Write-Host 'PASS: RuSC removal preserves the active English config, override and unowned languages.ini.'
        return
    }

    if ($LanguageSwitchFixture) {
        $fixture = (Resolve-Path -LiteralPath $LanguageSwitchFixture).ProviderPath
        $isolatedRoot = [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($AppPath)))
        Assert-True ((Split-Path -Parent $fixture) -eq $isolatedRoot -and (Split-Path -Leaf $fixture) -eq 'fixture') 'Switch tests must run on the isolated fixture beside the test package.'
        $liveBox = Find-ByAutomationId -Root $window -AutomationId 'LivePathBox'
        $value = $liveBox.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
        Assert-True ($value.Current.Value -eq $fixture) 'Launcher is configured for the switch fixture.'
        $cfg = Join-Path $fixture 'user.cfg'
        $ruScIni = Join-Path $fixture 'data\Localization\korean_(south_korea)\global.ini'
        $englishIni = Join-Path $fixture 'data\Localization\english\global.ini'
        Assert-True (-not (Test-Path -LiteralPath $englishIni)) 'Fixture must start in RuSC without an English override.'
        $ruScOriginal = (Get-FileHash -LiteralPath $ruScIni -Algorithm SHA256).Hash
        $configOriginal = (Get-FileHash -LiteralPath $cfg -Algorithm SHA256).Hash

        Invoke-Button -Button (Find-ByAutomationId -Root $window -AutomationId 'LocalizationNavButton')
        $english = Wait-Until -Message 'English profile is visible' -Condition {
            Find-ByAutomationId -Root $window -AutomationId 'EnglishGameTextOption'
        }
        $russian = Find-ByAutomationId -Root $window -AutomationId 'RussianGameTextOption'
        $english.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
        Assert-True ((Get-FileHash -LiteralPath $cfg -Algorithm SHA256).Hash -eq $configOriginal) 'Selecting English must leave user.cfg alone.'
        $apply = Find-ByAutomationId -Root $window -AutomationId 'ApplyLiveButton'
        Invoke-Button -Button $apply
        $null = Wait-Until -Message 'English apply should switch from RuSC' -Seconds 240 -Condition {
            if ($apply.Current.IsEnabled -and (Test-Path -LiteralPath $englishIni) -and
                (Get-Content -Raw -Encoding utf8 -LiteralPath $cfg) -match '(?m)^g_language = english\r?$') { return $true }
        }
        Assert-True ((Get-FileHash -LiteralPath $ruScIni -Algorithm SHA256).Hash -eq $ruScOriginal) 'English apply must leave RuSC unchanged.'
        $installedEnglish = (Get-FileHash -LiteralPath $englishIni -Algorithm SHA256).Hash
        $englishConfig = (Get-FileHash -LiteralPath $cfg -Algorithm SHA256).Hash
        Write-Host 'PASS: RuSC -> English; the RuSC file was unchanged.'

        $russian.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
        Assert-True ((Get-FileHash -LiteralPath $cfg -Algorithm SHA256).Hash -eq $englishConfig) 'Selecting RuSC must leave the currently active English slot alone.'
        Invoke-Button -Button $apply
        $null = Wait-Until -Message 'Russian apply should activate RuSC again' -Seconds 240 -Condition {
            if ($apply.Current.IsEnabled -and (Get-Content -Raw -Encoding utf8 -LiteralPath $cfg) -match '(?m)^g_language = korean_\(south_korea\)\r?$') { return $true }
        }
        Assert-True ((Get-FileHash -LiteralPath $englishIni -Algorithm SHA256).Hash -eq $installedEnglish) 'Russian apply must leave the English override unchanged.'
        $appliedRussian = (Get-FileHash -LiteralPath $ruScIni -Algorithm SHA256).Hash
        $appliedConfig = (Get-FileHash -LiteralPath $cfg -Algorithm SHA256).Hash
        Assert-True ($appliedRussian -ne $ruScOriginal) 'Russian apply should actually update the RuSC fixture.'
        Assert-True ($appliedConfig -eq $configOriginal) 'Round trip should restore the initial configuration bytes.'
        Write-Host 'PASS: English -> RuSC; the English override and unrelated config were unchanged.'

        $english.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
        Invoke-Button -Button (Find-ByAutomationId -Root $window -AutomationId 'RestoreBackupButton')
        $restore = Wait-Until -Message 'English restore is visible' -Condition {
            $candidate = Find-ByAutomationId -Root $window -AutomationId 'EnglishBackupRestoreButton'
            if ($candidate -and $candidate.Current.IsEnabled) { return $candidate }
        }
        Invoke-Button -Button $restore
        $null = Wait-Until -Message 'English restore should remove the inactive English override' -Condition {
            if (-not (Test-Path -LiteralPath $englishIni)) { return $true }
        }
        Assert-True ((Get-FileHash -LiteralPath $ruScIni -Algorithm SHA256).Hash -eq $appliedRussian) 'Removing the inactive English override must leave RuSC unchanged.'
        Assert-True ((Get-FileHash -LiteralPath $cfg -Algorithm SHA256).Hash -eq $appliedConfig) 'Removing the inactive English override must leave RuSC active.'
        Write-Host 'PASS: English undo left the active RuSC profile and game config in place.'

        [IO.File]::WriteAllText($englishIni, "Foreign_Key=External English pack")
        $foreign = (Get-FileHash -LiteralPath $englishIni -Algorithm SHA256).Hash
        Invoke-Button -Button $apply
        $noButton = Wait-Until -Message 'Confirmation should offer cancel for an existing English pack' -Condition {
            $modal = Find-ByAutomationId -Root $window -AutomationId '7'
            if ($modal) { return $modal }
            $dialogs = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
                [System.Windows.Automation.TreeScope]::Children,
                (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id))
            )
            foreach ($dialog in $dialogs) {
                if ($dialog.Current.Name -eq 'Английская локализация') {
                    Find-ByAutomationId -Root $dialog -AutomationId '7'
                }
            }
        }
        Invoke-Button -Button $noButton
        $null = Wait-Until -Message 'Cancel should complete without applying English' -Condition {
            if ($apply.Current.IsEnabled) { return $true }
        }
        Assert-True ((Get-FileHash -LiteralPath $englishIni -Algorithm SHA256).Hash -eq $foreign) 'Cancel must preserve the third-party English pack.'
        Assert-True ((Get-FileHash -LiteralPath $cfg -Algorithm SHA256).Hash -eq $appliedConfig) 'Cancel must preserve the active language.'
        Write-Host 'PASS: canceling replacement preserves the external English file and the active RuSC profile.'
        return
    }

    $expectedControls = @(
        'LivePathBox',
        'BrowseButton',
        'CheckPathButton',
        'DryRunButton',
        'WarmCacheButton',
        'ApplyLiveButton',
        'RestoreBackupButton',
        'SignatureButton',
        'OverviewNavButton',
        'ModulesNavButton',
        'LocalizationNavButton',
        'InstallUpdateButton',
        'ScreenTitleText',
        'LogBox'
    )

    foreach ($controlId in $expectedControls) {
        $control = Find-ByAutomationId -Root $window -AutomationId $controlId
        Assert-True ($null -ne $control) "Control should exist: $controlId"
    }

    $expectedButtonNames = @{
        BrowseButton = 'Выбрать'
        CheckPathButton = 'Проверить путь'
        DryRunButton = 'Проверить'
        WarmCacheButton = 'Прогреть кэш'
        ApplyLiveButton = 'Применить в LIVE'
        RestoreBackupButton = 'Backup'
        SignatureButton = 'Johnnie на связи / Star Citizen RU'
        OverviewNavButton = 'Обзор'
        ModulesNavButton = 'Модули'
        LocalizationNavButton = 'Локализация'
        InstallUpdateButton = 'Обновить'
    }

    foreach ($pair in $expectedButtonNames.GetEnumerator()) {
        $button = Find-ByAutomationId -Root $window -AutomationId $pair.Key
        Assert-True ($button.Current.Name -eq $pair.Value) "Button '$($pair.Key)' should be Russian text '$($pair.Value)'."
    }

    $screenTitle = Find-ByAutomationId -Root $window -AutomationId 'ScreenTitleText'
    Assert-True ($screenTitle.Current.Name -eq 'Панель корабельного техника') 'Overview title should be technician panel.'

    $navChecks = @(
        @{ Button = 'ModulesNavButton'; Title = 'Модульная сборка' },
        @{ Button = 'LocalizationNavButton'; Title = 'Локализация' },
        @{ Button = 'RestoreBackupButton'; Title = 'Backup' },
        @{ Button = 'OverviewNavButton'; Title = 'Панель корабельного техника' }
    )

    foreach ($check in $navChecks) {
        Invoke-Button -Button (Find-ByAutomationId -Root $window -AutomationId $check.Button)
        $title = Wait-Until -Message "screen title should become $($check.Title)" -Condition {
            $current = Find-ByAutomationId -Root $window -AutomationId 'ScreenTitleText'
            if ($current -and $current.Current.Name -eq $check.Title) {
                return $current
            }

            return $null
        }
        Assert-True ($title.Current.Name -eq $check.Title) "Navigation should show title: $($check.Title)"

        if ($check.Button -eq 'RestoreBackupButton') {
            $backupControls = @(
                'BackupListBox',
                'RefreshBackupsButton',
                'RestoreLatestBackupButton',
                'RestoreSelectedBackupButton',
                'DeleteSelectedBackupButton'
            )

            foreach ($controlId in $backupControls) {
                $control = Find-ByAutomationId -Root $window -AutomationId $controlId
                Assert-True ($null -ne $control) "Control should exist after opening backup tab: $controlId"
            }

            $backupButtonNames = @{
                RefreshBackupsButton = 'Обновить'
                RestoreLatestBackupButton = 'Восстановить последний'
                RestoreSelectedBackupButton = 'Восстановить выбранный'
                DeleteSelectedBackupButton = 'Удалить выбранный'
            }

            foreach ($pair in $backupButtonNames.GetEnumerator()) {
                $button = Find-ByAutomationId -Root $window -AutomationId $pair.Key
                Assert-True ($button.Current.Name -eq $pair.Value) "Button '$($pair.Key)' should be Russian text '$($pair.Value)'."
            }
        }

        if ($check.Button -eq 'LocalizationNavButton') {
            $russian = Find-ByAutomationId -Root $window -AutomationId 'RussianGameTextOption'
            $russian.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
            $localizationControls = @(
                'InstallLocalizationButton',
                'UpdateLocalizationButton',
                'RemoveLocalizationButton'
            )

            foreach ($controlId in $localizationControls) {
                $control = Wait-Until -Message "Russian profile should show $controlId" -Condition {
                    Find-ByAutomationId -Root $window -AutomationId $controlId
                }
                Assert-True ($null -ne $control) "Control should exist after opening localization tab: $controlId"
            }

            $localizationButtonNames = @{
                InstallLocalizationButton = 'Установить'
                UpdateLocalizationButton = 'Обновить'
                RemoveLocalizationButton = 'Удалить'
            }

            foreach ($pair in $localizationButtonNames.GetEnumerator()) {
                $button = Find-ByAutomationId -Root $window -AutomationId $pair.Key
                Assert-True ($button.Current.Name -eq $pair.Value) "Button '$($pair.Key)' should be Russian text '$($pair.Value)'."
            }

            $english = Find-ByAutomationId -Root $window -AutomationId 'EnglishGameTextOption'
            $english.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
            $status = Wait-Until -Message 'English profile should show its own status' -Condition {
                Find-ByAutomationId -Root $window -AutomationId 'EnglishGameTextStatus'
            }
            Assert-True ($null -ne $status) 'English profile should show the game-base status.'
            $russian.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
        }
    }

    $overviewLocalizationUpdateButton = Find-ByAutomationId -Root $window -AutomationId 'OverviewUpdateLocalizationButton'
    Assert-True ($overviewLocalizationUpdateButton.Current.Name -in @('Обновить', 'Открыть')) 'Overview should show the action for the effective language.'

    $livePathBox = Find-ByAutomationId -Root $window -AutomationId 'LivePathBox'
    $valuePattern = $livePathBox.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
    Assert-True (-not [string]::IsNullOrWhiteSpace($valuePattern.Current.Value)) 'LIVE path field should be populated or user-editable.'

    $dryRunButton = Find-ByAutomationId -Root $window -AutomationId 'DryRunButton'
    Invoke-Button -Button $dryRunButton
    $logBox = Find-ByAutomationId -Root $window -AutomationId 'LogBox'
    $logText = Wait-Until -Message 'preflight should finish without WPF animation errors' -Seconds 45 -Condition {
        $text = Get-AutomationText -Element $logBox
        if ($text -match 'Источники доступны|ХЬЮСТОН, У НАС ПРОБЛЕМА|Источник SCMDB|Cache ') {
            return $text
        }

        if ($dryRunButton.Current.IsEnabled) {
            if ([string]::IsNullOrWhiteSpace($text)) {
                return 'completed-without-readable-log'
            }

            return $text
        }

        return $null
    }
    Assert-True ($logText -notmatch 'анимировать свойство|SolidColorBrush|запечатан|заморожен') 'Preflight should not log WPF brush animation errors.'

    if ($EnglishApplyFixture) {
        $fixture = (Resolve-Path -LiteralPath $EnglishApplyFixture).ProviderPath
        $isolatedRoot = [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($AppPath)))
        Assert-True ((Split-Path -Parent $fixture) -eq $isolatedRoot -and (Split-Path -Leaf $fixture) -eq 'fixture') 'English apply must target the isolated fixture beside the test package.'
        Assert-True ($valuePattern.Current.Value -eq $fixture) 'Launcher is configured for the isolated fixture.'
        $cfg = Join-Path $fixture 'user.cfg'
        $englishIni = Join-Path $fixture 'data\Localization\english\global.ini'
        $ruScIni = Join-Path $fixture 'data\Localization\korean_(south_korea)\global.ini'
        Assert-True (-not (Test-Path -LiteralPath $englishIni) -and -not (Test-Path -LiteralPath $ruScIni)) 'Fixture must start without overrides.'
        $originalConfig = (Get-FileHash -LiteralPath $cfg -Algorithm SHA256).Hash

        Invoke-Button -Button (Find-ByAutomationId -Root $window -AutomationId 'ApplyLiveButton')
        $null = Wait-Until -Message 'missing RuSC should lead to the localization tab' -Condition {
            $title = Find-ByAutomationId -Root $window -AutomationId 'ScreenTitleText'
            if ($title.Current.Name -eq 'Локализация') { return $title }
        }
        Assert-True (((Get-FileHash -LiteralPath $cfg -Algorithm SHA256).Hash -eq $originalConfig)) 'Missing RuSC must leave game config untouched.'
        $english = Find-ByAutomationId -Root $window -AutomationId 'EnglishGameTextOption'
        $english.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
        $apply = Find-ByAutomationId -Root $window -AutomationId 'ApplyLiveButton'
        Assert-True (-not (Test-Path -LiteralPath $englishIni)) 'Selecting English must not install an override.'
        Invoke-Button -Button $apply
        $null = Wait-Until -Message 'English apply should keep progress visible under the preflight messages' -Condition {
            if ($apply.Current.IsEnabled) { return }
            $journal = Get-AutomationText -Element $logBox
            $progressPattern = 'Английский · (чтение базы|сборка подсказок) \[[#-]+\] \d+%\.*'
            if ($journal -notmatch 'Предстартовая проверка: OK' -or ($journal.TrimEnd() -split '\r?\n')[-1] -notmatch "^$progressPattern$") { return }
            $textPattern = $logBox.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern)
            $visibleText = ($textPattern.GetVisibleRanges() | ForEach-Object { $_.GetText(-1) }) -join ''
            if ($visibleText -match $progressPattern) { return $true }
        }
        $null = Wait-Until -Message 'English apply should create an override on the fixture' -Seconds 240 -Condition {
            if ((Test-Path -LiteralPath $englishIni) -and $apply.Current.IsEnabled) { return $true }
        }
        Assert-True ((Get-Content -Raw -Encoding utf8 -LiteralPath $cfg) -match '(?m)^g_language = english') 'Apply must activate the English slot.'
        $englishText = Get-Content -Raw -Encoding utf8 -LiteralPath $englishIni
        Assert-True ($englishText -match '(?m)^Frontend_PU_Version(?:,P)?=[^\r\n]*\\nSC Mod Launcher: \d+\.\d+\.\d+') 'English menu should keep its original label and show the launcher version.'
        Assert-True ($englishText -match '<EM[0-9]>Reputation(?: by variant)?</EM[0-9]>') 'English output should include translated reputation hints.'
        Assert-True ($englishText -notmatch '<EM[0-9]>Репутация(?: по вариантам)?</EM[0-9]>') 'English output should not contain Russian reputation blocks.'
        $journal = Get-AutomationText -Element $logBox
        $journalStart = $journal.LastIndexOf('Предстартовая проверка LIVE...')
        Assert-True ($journalStart -ge 0) 'English apply must log its preflight.'
        $journal = $journal.Substring($journalStart)
        Assert-True ($journal -match 'Применение в LIVE \(английский\): записано \d+ правок, конфликтов 0 · \d+' -and
            $journal -notmatch '(?m)^Этап |^Кэш .*: HIT') "English apply should show a compact result with counts and duration. Journal: $journal"
        $timestamp = (Get-Item -LiteralPath $englishIni).LastWriteTimeUtc
        Invoke-Button -Button $apply
        $null = Wait-Until -Message 'English repeat should finish without another write' -Seconds 240 -Condition {
            if ($apply.Current.IsEnabled -and (Get-AutomationText -Element $logBox) -match 'Применение в LIVE \(английский\): уже применено') { return $true }
        }
        Assert-True ((Get-Item -LiteralPath $englishIni).LastWriteTimeUtc -eq $timestamp) 'Repeated apply must leave the override timestamp unchanged.'

        Invoke-Button -Button (Find-ByAutomationId -Root $window -AutomationId 'RestoreBackupButton')
        $restoreEnglish = Wait-Until -Message 'English backup action should be available' -Condition {
            $button = Find-ByAutomationId -Root $window -AutomationId 'EnglishBackupRestoreButton'
            if ($button -and $button.Current.IsEnabled) { return $button }
        }
        Invoke-Button -Button $restoreEnglish
        $null = Wait-Until -Message 'English undo should remove only its override' -Condition {
            if (-not (Test-Path -LiteralPath $englishIni)) { return $true }
        }
        Assert-True ((Get-FileHash -LiteralPath $cfg -Algorithm SHA256).Hash -eq $originalConfig) 'Undo must restore the original user.cfg.'
        Assert-True (-not (Test-Path -LiteralPath $ruScIni)) 'English apply and undo must leave the RuSC slot untouched.'
        Write-Host 'PASS: WPF profile selection, missing-RuSC guard, English apply, repeat and restore on the isolated fixture.'
    }

    Write-Host 'SC_Mod_Launcher WPF smoke test passed.'
    Write-Host "Launcher: $AppPath"
}
finally {
    if ($process -and -not $process.HasExited) {
        [void]$process.CloseMainWindow()
        if (-not $process.WaitForExit(3000)) {
            Stop-Process -Id $process.Id -Force
        }
    }
}
