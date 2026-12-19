$ErrorActionPreference = 'Stop'

$script:SCLocalizationRelativePath = 'data\Localization\korean_(south_korea)\global.ini'

function Get-SCFileSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)

    $resolvedPath = [System.IO.Path]::GetFullPath($Path)
    $stream = $null
    $sha256 = $null
    try {
        $stream = [System.IO.File]::OpenRead($resolvedPath)
        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        $hashBytes = $sha256.ComputeHash($stream)
        return ([System.BitConverter]::ToString($hashBytes)).Replace('-', '')
    }
    finally {
        if ($null -ne $sha256) {
            $sha256.Dispose()
        }
        if ($null -ne $stream) {
            $stream.Dispose()
        }
    }
}

function Get-SCGlobalIniPath {
    param([string]$LivePath)

    if ([string]::IsNullOrWhiteSpace($LivePath)) {
        return $null
    }

    return (Join-Path $LivePath $script:SCLocalizationRelativePath)
}

function Resolve-SCGlobalIniPath {
    param(
        [string]$LivePath,
        [string]$GlobalIniPath
    )

    if (-not [string]::IsNullOrWhiteSpace($GlobalIniPath)) {
        $resolved = [System.IO.Path]::GetFullPath($GlobalIniPath)
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            throw "global.ini not found: $resolved"
        }
        return $resolved
    }

    if ([string]::IsNullOrWhiteSpace($LivePath)) {
        throw 'LivePath is required.'
    }

    $root = [System.IO.Path]::GetFullPath($LivePath)
    $candidates = @(
        (Join-Path $root $script:SCLocalizationRelativePath),
        (Join-Path (Join-Path $root 'LIVE') $script:SCLocalizationRelativePath)
    )

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return [System.IO.Path]::GetFullPath($candidate)
        }
    }

    throw "global.ini not found. Expected: <LIVE>\$($script:SCLocalizationRelativePath)"
}

function Test-SCLivePath {
    param([string]$LivePath)

    $globalIni = Get-SCGlobalIniPath -LivePath $LivePath
    return (-not [string]::IsNullOrWhiteSpace($globalIni) -and (Test-Path -LiteralPath $globalIni -PathType Leaf))
}

function Find-SCDefaultLivePath {
    $candidates = @(
        'C:\Games\StarCitizen\LIVE',
        'C:\Program Files\Roberts Space Industries\StarCitizen\LIVE',
        'C:\Program Files (x86)\Roberts Space Industries\StarCitizen\LIVE',
        (Join-Path $env:USERPROFILE 'Games\StarCitizen\LIVE')
    )

    foreach ($candidate in $candidates) {
        if (Test-SCLivePath -LivePath $candidate) {
            return $candidate
        }
    }

    return ''
}

function Get-SCTextEncodingInfo {
    param([Parameter(Mandatory = $true)][string]$Path)

    $bytes = [System.IO.File]::ReadAllBytes($Path)

    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return [pscustomobject]@{
            Encoding = New-Object System.Text.UTF8Encoding($true)
            Name = 'UTF-8 BOM'
        }
    }

    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        return [pscustomobject]@{
            Encoding = [System.Text.Encoding]::Unicode
            Name = 'UTF-16 LE'
        }
    }

    return [pscustomobject]@{
        Encoding = New-Object System.Text.UTF8Encoding($false)
        Name = 'UTF-8'
    }
}

function Repair-SCEmphasisTags {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value)

    $repaired = $Value

    for ($tagNumber = 1; $tagNumber -le 5; $tagNumber++) {
        $tag = "EM$tagNumber"
        $repaired = [regex]::Replace(
            $repaired,
            "<$tag>(~mission\([^)]+\))<$tag>",
            "<$tag>`$1</$tag>"
        )
    }

    $repaired = [regex]::Replace(
        $repaired,
        '</EM([1-5])(?=[\s\.,;:!?\)]|\\n|$)',
        '</EM$1>'
    )

    return $repaired
}

function Read-SCLocalizationData {
    param(
        [string]$LivePath,
        [string]$GlobalIniPath
    )

    $globalIni = Resolve-SCGlobalIniPath -LivePath $LivePath -GlobalIniPath $GlobalIniPath
    if (-not (Test-Path -LiteralPath $globalIni -PathType Leaf)) {
        throw "global.ini not found: $globalIni"
    }

    $encodingInfo = Get-SCTextEncodingInfo -Path $globalIni
    $originalHash = Get-SCFileSha256 -Path $globalIni
    $originalSize = (Get-Item -LiteralPath $globalIni).Length
    $lines = [System.IO.File]::ReadAllLines($globalIni, $encodingInfo.Encoding)
    $values = @{}
    $keyLineIndexes = @{}

    for ($index = 0; $index -lt $lines.Count; $index++) {
        $line = $lines[$index]
        if ($line -match '^\s*([^=;\[][^=]*)=(.*)$') {
            $key = $Matches[1].Trim()
            $values[$key] = $Matches[2]
            $keyLineIndexes[$key] = $index
        }
    }

    return [pscustomobject]@{
        LivePath = $LivePath
        GlobalIniPath = $globalIni
        EncodingInfo = $encodingInfo
        OriginalSha256 = $originalHash
        OriginalSize = $originalSize
        Lines = $lines
        Values = $values
        KeyLineIndexes = $keyLineIndexes
        LineCount = @($lines).Count
        KeyCount = $values.Count
    }
}

function New-SCEmphasisRepairOperations {
    param([object]$Context)

    $operations = @()
    foreach ($key in @($Context.Values.Keys)) {
        $current = [string]$Context.Values[$key]
        $repaired = Repair-SCEmphasisTags -Value $current
        if ($repaired -ne $current) {
            $operations += [pscustomobject]@{
                ModuleId = 'shared'
                OptionId = 'emTagRepair'
                Key = $key
                Operation = 'replaceValue'
                OriginalValue = $current
                NewValue = $repaired
                OwnedMarkers = @()
            }
            $Context.Values[$key] = $repaired
        }
    }

    return @($operations)
}

function Import-SCModManifests {
    param([string]$ModulesRoot)

    if (-not (Test-Path -LiteralPath $ModulesRoot -PathType Container)) {
        throw "Modules folder not found: $ModulesRoot"
    }

    $manifestFiles = Get-ChildItem -LiteralPath $ModulesRoot -Filter 'manifest.json' -File -Recurse |
        Sort-Object FullName

    $modules = @()
    foreach ($file in $manifestFiles) {
        $manifest = Get-Content -Raw -LiteralPath $file.FullName -Encoding UTF8 | ConvertFrom-Json
        if ([string]::IsNullOrWhiteSpace($manifest.id)) {
            throw "Module manifest has no id: $($file.FullName)"
        }
        if ([string]::IsNullOrWhiteSpace($manifest.script)) {
            throw "Module manifest has no script: $($file.FullName)"
        }
        if ([string]::IsNullOrWhiteSpace($manifest.planFunction)) {
            throw "Module manifest has no planFunction: $($file.FullName)"
        }

        $modulePath = Split-Path -Parent $file.FullName
        $scriptPath = Join-Path $modulePath $manifest.script
        if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
            throw "Module script not found: $scriptPath"
        }

        $modules += [pscustomobject]@{
            Id = [string]$manifest.id
            Name = [string]$manifest.name
            Description = [string]$manifest.description
            Version = [string]$manifest.version
            Manifest = $manifest
            ModulePath = $modulePath
            ScriptPath = $scriptPath
        }
    }

    return @($modules)
}

function Get-SCDefaultOptionsForModule {
    param([object]$Module)

    $selected = @()
    foreach ($option in @($Module.Manifest.options)) {
        if ($option.default -eq $true) {
            $selected += [string]$option.id
        }
    }

    return @($selected)
}

function Get-SCSelectedOptionsForModule {
    param(
        [object]$Module,
        [hashtable]$SelectedOptionsByModule
    )

    if ($SelectedOptionsByModule -and $SelectedOptionsByModule.ContainsKey($Module.Id)) {
        return @($SelectedOptionsByModule[$Module.Id])
    }

    return @(Get-SCDefaultOptionsForModule -Module $Module)
}

function Invoke-SCModulePlan {
    param(
        [object]$Module,
        [object]$Context,
        [string[]]$SelectedOptions
    )

    . $Module.ScriptPath
    $command = Get-Command -Name ([string]$Module.Manifest.planFunction) -CommandType Function -ErrorAction Stop
    $result = & $command -Context $Context -SelectedOptions $SelectedOptions

    if ($null -eq $result) {
        return [pscustomobject]@{
            ModuleId = $Module.Id
            Operations = @()
            Warnings = @("Module '$($Module.Id)' returned no patch plan.")
            Metadata = @{}
        }
    }

    return $result
}

function Test-SCPatchConflicts {
    param([object[]]$Operations)

    $conflicts = @()
    $operationsWithKeys = @($Operations | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Key) })

    foreach ($group in ($operationsWithKeys | Group-Object Key)) {
        if ($group.Count -le 1) {
            continue
        }

        $signatures = @($group.Group | ForEach-Object {
            "$($_.Operation)`n$($_.NewValue)"
        } | Sort-Object -Unique)

        $moduleIds = @($group.Group | ForEach-Object { $_.ModuleId } | Sort-Object -Unique)
        if ($signatures.Count -gt 1 -and $moduleIds.Count -gt 1) {
            $conflicts += [pscustomobject]@{
                Key = $group.Name
                Reason = 'Different modules want different changes for the same localization key.'
                Modules = $moduleIds
            }
        }
    }

    $markerClaims = @{}
    foreach ($operation in @($Operations)) {
        foreach ($marker in @($operation.OwnedMarkers)) {
            if ([string]::IsNullOrWhiteSpace($marker)) {
                continue
            }

            if (-not $markerClaims.ContainsKey($marker)) {
                $markerClaims[$marker] = @()
            }
            $markerClaims[$marker] += $operation.ModuleId
        }
    }

    foreach ($marker in $markerClaims.Keys) {
        $owners = @($markerClaims[$marker] | Sort-Object -Unique)
        if ($owners.Count -gt 1) {
            $conflicts += [pscustomobject]@{
                Key = $null
                Reason = "Different modules claim the same cleanup marker: $marker"
                Modules = $owners
            }
        }
    }

    return @($conflicts)
}

function Test-SCOperationOwnsMarker {
    param(
        [object]$Operation,
        [string]$Marker
    )

    foreach ($ownedMarker in @($Operation.OwnedMarkers)) {
        if ([string]$ownedMarker -eq $Marker) {
            return $true
        }
    }

    return $false
}

function Get-SCWikeloItemHintBlock {
    param([AllowEmptyString()][string]$Value)

    $stopLabels = @(
        'Крафт:',
        'Базовые ТТХ',
        'Базовые ТТХ \(Erkul\)',
        'ТТХ \(Erkul\)'
    ) -join '|'
    $match = [regex]::Match(
        [string]$Value,
        '(?s)(?<block>\\n\\n<EM\d>Wikelo(?:-| )заказы:?</EM\d>.*?)(?=(?:\\n\\n(?:<EM[1-5]>)?(?:' + $stopLabels + '))|$)')
    if (-not $match.Success) {
        return ''
    }

    return [string]$match.Groups['block'].Value
}

function Remove-SCWikeloItemHintBlock {
    param([AllowEmptyString()][string]$Value)

    $stopLabels = @(
        'Крафт:',
        'Базовые ТТХ',
        'Базовые ТТХ \(Erkul\)',
        'ТТХ \(Erkul\)'
    ) -join '|'
    return [regex]::Replace(
        [string]$Value,
        '\\n\\n<EM\d>Wikelo(?:-| )заказы:?</EM\d>.*?(?=(?:\\n\\n(?:<EM[1-5]>)?(?:' + $stopLabels + '))|$)',
        '',
        [System.Text.RegularExpressions.RegexOptions]::Singleline)
}

function Merge-SCComposableModuleOperations {
    param([object[]]$Operations)

    $result = @()
    $operationsWithKey = @($Operations | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Key) })
    $processedKeys = @{}

    foreach ($group in ($operationsWithKey | Group-Object Key)) {
        if ($group.Count -le 1) {
            continue
        }

        $wikeloOps = @($group.Group | Where-Object { Test-SCOperationOwnsMarker -Operation $_ -Marker 'SCMDB_WIKELO_ITEM_HINT' })
        $baseOps = @($group.Group | Where-Object { -not (Test-SCOperationOwnsMarker -Operation $_ -Marker 'SCMDB_WIKELO_ITEM_HINT') })

        if ($wikeloOps.Count -ne 1 -or $baseOps.Count -ne 1) {
            continue
        }

        $wikeloBlock = Get-SCWikeloItemHintBlock -Value ([string]$wikeloOps[0].NewValue)
        $wikeloWasPresent = -not [string]::IsNullOrWhiteSpace((Get-SCWikeloItemHintBlock -Value ([string]$wikeloOps[0].OriginalValue)))
        if ([string]::IsNullOrWhiteSpace($wikeloBlock) -and -not $wikeloWasPresent) {
            continue
        }

        $base = $baseOps[0]
        $wikelo = $wikeloOps[0]
        $baseValue = (Remove-SCWikeloItemHintBlock -Value ([string]$base.NewValue)).TrimEnd()
        $combinedValue = if ([string]::IsNullOrWhiteSpace($wikeloBlock)) { $baseValue } else { $baseValue + $wikeloBlock }

        $result += [pscustomobject]@{
            ModuleId = "$($base.ModuleId)+$($wikelo.ModuleId)"
            OptionId = "$($base.OptionId)+$($wikelo.OptionId)"
            Key = [string]$base.Key
            Operation = [string]$base.Operation
            OriginalValue = [string]$base.OriginalValue
            NewValue = $combinedValue
            OwnedMarkers = @()
        }
        $processedKeys[$group.Name] = $true
    }

    foreach ($operation in @($Operations)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$operation.Key) -and $processedKeys.ContainsKey([string]$operation.Key)) {
            continue
        }

        $result += $operation
    }

    return @($result)
}

function Merge-SCPatchOperations {
    param(
        [object[]]$SharedOperations,
        [object[]]$ModuleOperations
    )

    $moduleKeys = @{}
    $moduleOperations = @(Merge-SCComposableModuleOperations -Operations $ModuleOperations)

    foreach ($operation in @($moduleOperations)) {
        if (-not [string]::IsNullOrWhiteSpace($operation.Key)) {
            $moduleKeys[$operation.Key] = $true
        }
    }

    $merged = @()
    foreach ($operation in @($SharedOperations)) {
        if ([string]::IsNullOrWhiteSpace($operation.Key) -or -not $moduleKeys.ContainsKey($operation.Key)) {
            $merged += $operation
        }
    }

    $merged += @($moduleOperations)
    return @(
        $merged |
            Where-Object {
                $_.Operation -ne 'replaceValue' -or
                [string]$_.OriginalValue -ne [string]$_.NewValue
            }
    )
}

function Apply-SCPatchOperationsToLines {
    param(
        [object]$Context,
        [object[]]$Operations
    )

    $newLines = @($Context.Lines)
    $changedKeys = @()

    foreach ($operation in @($Operations | Where-Object { $_.Operation -eq 'replaceValue' })) {
        if ([string]::IsNullOrWhiteSpace($operation.Key)) {
            throw 'Patch operation key is required.'
        }

        if (-not $Context.KeyLineIndexes.ContainsKey($operation.Key)) {
            throw "Localization key not found: $($operation.Key)"
        }

        $index = [int]$Context.KeyLineIndexes[$operation.Key]
        $line = [string]$newLines[$index]
        if ($line -notmatch '^(\s*[^=;\[][^=]*=)(.*)$') {
            throw "Localization line could not be patched for key: $($operation.Key)"
        }

        $newLine = $Matches[1] + [string]$operation.NewValue
        if ($newLine -ne $line) {
            $newLines[$index] = $newLine
            $changedKeys += $operation.Key
        }
    }

    foreach ($operation in @($Operations | Where-Object { $_.Operation -eq 'insertLine' })) {
        if ([string]::IsNullOrWhiteSpace($operation.Key)) {
            throw 'Patch operation key is required.'
        }
        if ($Context.KeyLineIndexes.ContainsKey($operation.Key)) {
            continue
        }

        $insertIndex = $newLines.Count
        $insertAfterPattern = [string]$operation.InsertAfterPattern
        if (-not [string]::IsNullOrWhiteSpace($insertAfterPattern)) {
            for ($i = $newLines.Count - 1; $i -ge 0; $i--) {
                if ([string]$newLines[$i] -match $insertAfterPattern) {
                    $insertIndex = $i + 1
                    break
                }
            }
        }

        $lineList = New-Object System.Collections.Generic.List[string]
        $lineList.AddRange([string[]]$newLines)
        $lineList.Insert($insertIndex, "$($operation.Key)=$($operation.NewValue)")
        $newLines = $lineList.ToArray()
        $changedKeys += $operation.Key
    }

    $unsupportedOperations = @($Operations | Where-Object { $_.Operation -ne 'replaceValue' -and $_.Operation -ne 'insertLine' })
    if ($unsupportedOperations.Count -gt 0) {
        $operation = $unsupportedOperations[0]
        throw "Unsupported patch operation '$($operation.Operation)' for key '$($operation.Key)'."
    }

    return [pscustomobject]@{
        Lines = $newLines
        ChangedKeys = @($changedKeys | Sort-Object -Unique)
        ChangedLineCount = @($changedKeys | Sort-Object -Unique).Count
    }
}

function Get-SCLocalizationSource {
    param([string]$GlobalIniPath)

    $localization = $null
    $statePath = Join-Path (Split-Path -Parent $GlobalIniPath) 'sc-mod-launcher-rusc.json'
    if (Test-Path -LiteralPath $statePath -PathType Leaf) {
        try {
            $state = Get-Content -LiteralPath $statePath -Encoding UTF8 -Raw | ConvertFrom-Json
            if ($state.tagName) { $localization = $state }
        }
        catch {
            # Manually installed locales may have no readable launcher state.
        }
    }

    if ($null -eq $localization) {
        $reader = [System.IO.File]::OpenText($GlobalIniPath)
        try {
            while ($null -ne ($line = $reader.ReadLine())) {
                if ($line -match '^Frontend_PU_Version(?:,P)?=.*?Русификатор RuSC:\s*(?<tag>\d+\.\d+\.\d+-v\d+(?:-ptu)?)(?:\s|$)') {
                    $localization = [pscustomobject]@{ tagName = $Matches['tag'] }
                    break
                }
            }
        }
        finally {
            $reader.Dispose()
        }
    }

    $build = ''
    $directory = [System.IO.Path]::GetDirectoryName($GlobalIniPath)
    for ($index = 0; $directory -and $index -lt 4; $index++) {
        $manifestPath = Join-Path $directory 'build_manifest.id'
        if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
            try {
                $manifest = Get-Content -LiteralPath $manifestPath -Encoding UTF8 -Raw | ConvertFrom-Json
                if ($manifest.Data.Branch -and $manifest.Data.RequestedP4ChangeNum) {
                    $build = "$($manifest.Data.Branch)|$($manifest.Data.RequestedP4ChangeNum)"
                }
            }
            catch {
                # An incomplete manifest cannot identify the original game build.
            }
            break
        }
        $directory = [System.IO.Path]::GetDirectoryName($directory)
    }

    return [pscustomobject]@{ Path = $GlobalIniPath; Build = $build; Localization = $localization }
}

function New-SCBackup {
    param(
        [Parameter(Mandatory = $true)][string]$GlobalIniPath,
        [Parameter(Mandatory = $true)][string]$BackupDirectory,
        [string]$Suffix = 'sc-mod-launcher',
        [string[]]$LoreHiddenKeys = @()
    )

    if (-not (Test-Path -LiteralPath $BackupDirectory -PathType Container)) {
        New-Item -ItemType Directory -Force -Path $BackupDirectory | Out-Null
    }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backupName = "global.ini.$stamp.$Suffix.bak"
    $backupPath = Join-Path $BackupDirectory $backupName
    Copy-Item -LiteralPath $GlobalIniPath -Destination $backupPath -Force
    Write-SCBackupMetadata -BackupPath $backupPath -Source (Get-SCLocalizationSource -GlobalIniPath $GlobalIniPath) -LoreHiddenKeys $LoreHiddenKeys
    return $backupPath
}

function Get-SCBackupMetadataPath {
    param([Parameter(Mandatory = $true)][string]$BackupPath)

    return "$BackupPath.meta.json"
}

function Get-SCGlobalIniBackupState {
    param([Parameter(Mandatory = $true)][string]$Path)

    $rawMiningMarkers = @(
        'Потенциально добываемые ресурсы (корабль):',
        'Потенциально добываемые ресурсы (наземная техника):',
        'Потенциально добываемые ресурсы (ручная добыча):'
    )
    $launcherMarkers = @(
        'Крафт-подсказка (SCMDB)',
        '<EM4>Доступные чертежи</EM4>'
    )
    $rawFound = New-Object System.Collections.Generic.List[string]
    $found = New-Object System.Collections.Generic.List[string]
    foreach ($marker in $rawMiningMarkers) {
        if (Select-String -LiteralPath $Path -Pattern $marker -SimpleMatch -Quiet) {
            $rawFound.Add($marker)
        }
    }
    foreach ($marker in $launcherMarkers) {
        if (Select-String -LiteralPath $Path -Pattern $marker -SimpleMatch -Quiet) {
            $found.Add($marker)
        }
    }

    return [pscustomobject]@{
        kind = if ($found.Count -gt 0) { 'patched' } elseif ($rawFound.Count -gt 0) { 'clean' } else { 'clean' }
        rawMiningMarkers = @($rawFound.ToArray())
        markers = @($found.ToArray())
    }
}

function Write-SCBackupMetadata {
    param(
        [Parameter(Mandatory = $true)][string]$BackupPath,
        $Source,
        [string[]]$LoreHiddenKeys = @()
    )

    try {
        $state = Get-SCGlobalIniBackupState -Path $BackupPath
        $file = Get-Item -LiteralPath $BackupPath
        $metadata = [ordered]@{
            schemaVersion = 1
            createdAt = (Get-Date).ToString('o')
            fileName = $file.Name
            sha256 = Get-SCFileSha256 -Path $BackupPath
            kind = [string]$state.kind
            rawMiningMarkers = @($state.rawMiningMarkers)
            launcherMarkers = @($state.markers)
        }
        if ($Source.Localization) { $metadata.localization = $Source.Localization }
        if ($LoreHiddenKeys.Count -gt 0) {
            $metadata.loreHiddenKeys = $LoreHiddenKeys
            $metadata.sourceGlobalIniPath = $Source.Path
            $metadata.sourceGameBuild = $Source.Build
        }
        $json = $metadata | ConvertTo-Json -Depth 6
        $encoding = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Get-SCBackupMetadataPath -BackupPath $BackupPath), $json, $encoding)
    }
    catch {
        # An application that hides lore requires a record of where to recover it.
        if ($LoreHiddenKeys.Count -gt 0) { throw }
    }
}

function Write-SCJsonReport {
    param(
        [Parameter(Mandatory = $true)][object]$Report,
        [Parameter(Mandatory = $true)][string]$ReportPath
    )

    $reportDir = Split-Path -Parent $ReportPath
    if (-not (Test-Path -LiteralPath $reportDir -PathType Container)) {
        New-Item -ItemType Directory -Force -Path $reportDir | Out-Null
    }

    $reportJson = $Report | ConvertTo-Json -Depth 12
    $reportEncoding = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($ReportPath, $reportJson, $reportEncoding)
}

function New-SCGameMenuVersionOperations {
    param(
        [object]$Context,
        [string]$LauncherVersion
    )

    if ([string]::IsNullOrWhiteSpace($LauncherVersion)) {
        return @()
    }
    if ($LauncherVersion -notmatch '^\d+\.\d+\.\d+$') {
        throw "Invalid launcher version: $LauncherVersion"
    }

    # Refresh only our existing stamp; preserve RuSC and all other menu text.
    $stampPattern = New-Object System.Text.RegularExpressions.Regex('(SC Mod Launcher:\s*)\d+\.\d+\.\d+')
    foreach ($key in @('Frontend_PU_Version,P', 'Frontend_PU_Version')) {
        if (-not $Context.Values.ContainsKey($key)) {
            continue
        }
        $current = [string]$Context.Values[$key]
        $updated = $stampPattern.Replace($current, ('${1}' + $LauncherVersion), 1)
        if ($updated -ne $current) {
            [pscustomobject]@{
                ModuleId = 'shared'
                OptionId = 'gameMenuVersion'
                Key = $key
                Operation = 'replaceValue'
                OriginalValue = $current
                NewValue = $updated
                OwnedMarkers = @('SC Mod Launcher:')
            }
        }
    }
}

function Invoke-SCModPatchPlan {
    param(
        [string]$LivePath,
        [string]$GlobalIniPath,
        [string]$ScriptRoot,
        [hashtable]$SelectedOptionsByModule,
        [string]$LauncherVersion,
        [string]$BackupDirectory
    )

    $modulesRoot = Join-Path $ScriptRoot 'modules'
    $modules = Import-SCModManifests -ModulesRoot $modulesRoot
    Write-Host 'Progress: apply read'
    $readStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $context = Read-SCLocalizationData -LivePath $LivePath -GlobalIniPath $GlobalIniPath
    $context | Add-Member -NotePropertyName BackupDirectory -NotePropertyValue $BackupDirectory
    $readStopwatch.Stop()
    Write-Host "Timing: apply read: $($readStopwatch.ElapsedMilliseconds) ms"
    $sharedOperations = @(New-SCGameMenuVersionOperations -Context $context -LauncherVersion $LauncherVersion)

    $moduleReports = @()
    $moduleOperations = @()
    $allWarnings = @()

    foreach ($module in $modules) {
        Write-Host "Progress: module $($module.Id) start"
        $selectedOptions = @(Get-SCSelectedOptionsForModule -Module $module -SelectedOptionsByModule $SelectedOptionsByModule)
        $moduleStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $plan = Invoke-SCModulePlan -Module $module -Context $context -SelectedOptions $selectedOptions
        $moduleStopwatch.Stop()
        $operations = @($plan.Operations)
        $warnings = @($plan.Warnings)
        Write-Host "Progress: module $($module.Id) done"
        Write-Host "Timing: module $($module.Id): $($moduleStopwatch.ElapsedMilliseconds) ms"

        $moduleOperations += $operations
        $allWarnings += $warnings
        $moduleReports += [pscustomobject]@{
            id = $module.Id
            name = $module.Name
            selectedOptions = $selectedOptions
            operationCount = $operations.Count
            elapsedMs = $moduleStopwatch.ElapsedMilliseconds
            warnings = $warnings
            metadata = $plan.Metadata
        }
    }

    Write-Host 'Progress: apply merge'
    $mergeStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $allOperations = @(Merge-SCPatchOperations -SharedOperations $sharedOperations -ModuleOperations $moduleOperations)
    $conflicts = @(Test-SCPatchConflicts -Operations $allOperations)
    $mergeStopwatch.Stop()
    Write-Host "Timing: apply merge: $($mergeStopwatch.ElapsedMilliseconds) ms"
    $applyPreview = $null
    $previewElapsedMs = 0
    if ($conflicts.Count -eq 0) {
        Write-Host 'Progress: apply preview'
        $previewStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $applyPreview = Apply-SCPatchOperationsToLines -Context $context -Operations $allOperations
        $previewStopwatch.Stop()
        $previewElapsedMs = $previewStopwatch.ElapsedMilliseconds
        Write-Host "Timing: apply preview: $previewElapsedMs ms"
    }

    return [pscustomobject]@{
        Context = $context
        Modules = $modules
        ModuleReports = $moduleReports
        SharedOperations = $sharedOperations
        ModuleOperations = $moduleOperations
        Operations = $allOperations
        Conflicts = $conflicts
        Warnings = $allWarnings
        ApplyPreview = $applyPreview
        Timings = [pscustomobject]@{
            readMs = $readStopwatch.ElapsedMilliseconds
            mergeMs = $mergeStopwatch.ElapsedMilliseconds
            previewMs = $previewElapsedMs
        }
    }
}

function Invoke-SCModPatch {
    param(
        [string]$LivePath,
        [string]$GlobalIniPath,
        [string]$ScriptRoot,
        [hashtable]$SelectedOptionsByModule,
        [string]$ReportDirectory,
        [string]$BackupDirectory,
        [string]$ReportPrefix = 'sc-mod-launcher',
        [switch]$DryRun,
        [switch]$NoBackup,
        [string]$LauncherVersion
    )

    $totalStopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    if ([string]::IsNullOrWhiteSpace($ReportDirectory)) {
        $ReportDirectory = Join-Path $ScriptRoot 'reports'
    }
    if ([string]::IsNullOrWhiteSpace($BackupDirectory)) {
        $BackupDirectory = Join-Path $ScriptRoot 'backups'
    }

    $planStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $plan = Invoke-SCModPatchPlan -LivePath $LivePath -GlobalIniPath $GlobalIniPath -ScriptRoot $ScriptRoot -SelectedOptionsByModule $SelectedOptionsByModule -LauncherVersion $LauncherVersion -BackupDirectory $BackupDirectory
    $planStopwatch.Stop()
    $context = $plan.Context
    $changedLineCount = 0
    $changedKeys = @()
    if ($plan.ApplyPreview) {
        $changedLineCount = [int]$plan.ApplyPreview.ChangedLineCount
        $changedKeys = @($plan.ApplyPreview.ChangedKeys)
    }

    $backupPath = $null
    $newHash = $null
    $writeAttempted = $false
    $writeSucceeded = $false
    $backupElapsedMs = 0
    $writeElapsedMs = 0
    $hashElapsedMs = 0
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $reportMode = if ($DryRun) { 'dryrun' } else { 'apply' }
    $reportPath = Join-Path $ReportDirectory "$ReportPrefix-$reportMode-$stamp.json"

    if (-not $DryRun -and $plan.Conflicts.Count -eq 0 -and $changedLineCount -gt 0) {
        $writeAttempted = $true
        if (-not $NoBackup) {
            Write-Host 'Progress: apply backup'
            $backupStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            $loreHiddenKeys = @(
                $plan.ModuleOperations |
                    Where-Object { 'SC_LORE_DESCRIPTION_STRIP' -in $_.OwnedMarkers } |
                    Select-Object -ExpandProperty Key -Unique
            )
            $backupPath = New-SCBackup -GlobalIniPath $context.GlobalIniPath -BackupDirectory $BackupDirectory -LoreHiddenKeys $loreHiddenKeys
            $backupStopwatch.Stop()
            $backupElapsedMs = $backupStopwatch.ElapsedMilliseconds
            Write-Host "Timing: apply backup: $backupElapsedMs ms"
        }

        Write-Host 'Progress: apply write'
        $writeStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        [System.IO.File]::WriteAllLines($context.GlobalIniPath, $plan.ApplyPreview.Lines, $context.EncodingInfo.Encoding)
        $writeStopwatch.Stop()
        $writeElapsedMs = $writeStopwatch.ElapsedMilliseconds
        Write-Host "Timing: apply write: $writeElapsedMs ms"
        Write-Host 'Progress: apply hash'
        $hashStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $newHash = Get-SCFileSha256 -Path $context.GlobalIniPath
        $hashStopwatch.Stop()
        $hashElapsedMs = $hashStopwatch.ElapsedMilliseconds
        Write-Host "Timing: apply hash: $hashElapsedMs ms"
        $writeSucceeded = $true
    }

    $totalStopwatch.Stop()
    $timings = [pscustomobject]@{
        totalProcessingMs = $totalStopwatch.ElapsedMilliseconds
        planMs = $planStopwatch.ElapsedMilliseconds
        readMs = $plan.Timings.readMs
        moduleMs = @($plan.ModuleReports | ForEach-Object {
            [pscustomobject]@{ id = [string]$_.id; elapsedMs = [long]$_.elapsedMs }
        })
        mergeMs = $plan.Timings.mergeMs
        previewMs = $plan.Timings.previewMs
        backupMs = $backupElapsedMs
        writeMs = $writeElapsedMs
        hashMs = $hashElapsedMs
    }
    Write-Host "Timing: apply total processing: $($timings.totalProcessingMs) ms"

    $report = [pscustomobject]@{
        schemaVersion = 2
        createdAt = (Get-Date).ToString('o')
        dryRun = [bool]$DryRun
        writeAttempted = $writeAttempted
        writeSucceeded = $writeSucceeded
        livePath = $context.LivePath
        globalIniPath = $context.GlobalIniPath
        encoding = $context.EncodingInfo.Name
        originalSize = $context.OriginalSize
        originalSha256 = $context.OriginalSha256
        newSha256 = $newHash
        backupPath = $backupPath
        reportPath = $reportPath
        lineCount = $context.LineCount
        keyCount = $context.KeyCount
        moduleCount = $plan.Modules.Count
        modules = $plan.ModuleReports
        operationCount = @($plan.Operations).Count
        sharedOperationCount = @($plan.SharedOperations).Count
        moduleOperationCount = @($plan.ModuleOperations).Count
        changedLines = $changedLineCount
        changedKeysSample = @($changedKeys | Select-Object -First 20)
        fixedMalformedEmphasisLines = @($plan.SharedOperations | Where-Object { $_.ModuleId -eq 'shared' -and $_.OptionId -eq 'emTagRepair' }).Count
        fixedMalformedEmphasisKeysSample = @($plan.SharedOperations | Where-Object { $_.ModuleId -eq 'shared' -and $_.OptionId -eq 'emTagRepair' } | ForEach-Object { $_.Key } | Select-Object -First 20)
        conflictCount = $plan.Conflicts.Count
        conflicts = $plan.Conflicts
        warnings = $plan.Warnings
        timings = $timings
        operations = $plan.Operations
    }

    Write-SCJsonReport -Report $report -ReportPath $reportPath

    return [pscustomobject]@{
        Report = $report
        ReportPath = $reportPath
    }
}

function Invoke-SCModDryRun {
    param(
        [string]$LivePath,
        [string]$GlobalIniPath,
        [string]$ScriptRoot,
        [hashtable]$SelectedOptionsByModule,
        [string]$ReportDirectory,
        [string]$LauncherVersion
    )

    return Invoke-SCModPatch -LivePath $LivePath -GlobalIniPath $GlobalIniPath -ScriptRoot $ScriptRoot -SelectedOptionsByModule $SelectedOptionsByModule -ReportDirectory $ReportDirectory -LauncherVersion $LauncherVersion -DryRun
}

function New-SCStagingLiveCopy {
    param(
        [Parameter(Mandatory = $true)][string]$SourceLivePath,
        [Parameter(Mandatory = $true)][string]$StagingRoot
    )

    $sourceGlobalIni = Resolve-SCGlobalIniPath -LivePath $SourceLivePath
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $stageDir = Join-Path $StagingRoot "staging-$stamp"
    $stageLivePath = Join-Path $stageDir 'LIVE'
    $stageLocalizationDir = Join-Path $stageLivePath 'data\Localization\korean_(south_korea)'
    $stageGlobalIni = Join-Path $stageLocalizationDir 'global.ini'

    New-Item -ItemType Directory -Force -Path $stageLocalizationDir | Out-Null
    Copy-Item -LiteralPath $sourceGlobalIni -Destination $stageGlobalIni -Force

    return [pscustomobject]@{
        SourceLivePath = [System.IO.Path]::GetFullPath($SourceLivePath)
        SourceGlobalIniPath = $sourceGlobalIni
        StagingDirectory = $stageDir
        StagingLivePath = $stageLivePath
        StagingGlobalIniPath = $stageGlobalIni
    }
}

function Invoke-SCModStagingApply {
    param(
        [string]$LivePath,
        [string]$ScriptRoot,
        [hashtable]$SelectedOptionsByModule,
        [string]$StagingRoot,
        [string]$LauncherVersion
    )

    if ([string]::IsNullOrWhiteSpace($StagingRoot)) {
        $StagingRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("sc-mod-launcher-staging-" + [guid]::NewGuid().ToString('N'))
    }

    $staging = New-SCStagingLiveCopy -SourceLivePath $LivePath -StagingRoot $StagingRoot
    $reportDir = Join-Path $staging.StagingDirectory 'reports'
    $backupDir = Join-Path $staging.StagingDirectory 'backups'

    $result = Invoke-SCModPatch `
        -LivePath $staging.StagingLivePath `
        -ScriptRoot $ScriptRoot `
        -SelectedOptionsByModule $SelectedOptionsByModule `
        -ReportDirectory $reportDir `
        -BackupDirectory $backupDir `
        -LauncherVersion $LauncherVersion `
        -ReportPrefix 'sc-mod-launcher-staging'

    return [pscustomobject]@{
        Report = $result.Report
        ReportPath = $result.ReportPath
        SourceLivePath = $staging.SourceLivePath
        SourceGlobalIniPath = $staging.SourceGlobalIniPath
        StagingDirectory = $staging.StagingDirectory
        StagingLivePath = $staging.StagingLivePath
        StagingGlobalIniPath = $staging.StagingGlobalIniPath
    }
}
