. (Join-Path (Split-Path -Parent $PSScriptRoot) 'scmdb\SC_Crafting_Catalog.ps1')
. (Join-Path $PSScriptRoot '..\..\shared\SC_Wikelo_Item_Hints.ps1')

function Get-SCQuestPatchPlan {
    param(
        [object]$Context,
        [string[]]$SelectedOptions
    )

    $selectedCategoryNames = @(Get-SCQuestSelectedCategoryNames -SelectedOptions $SelectedOptions)
    $selectedFamilyOptionIds = @(Get-SCQuestSelectedFamilyOptionIds -SelectedOptions $SelectedOptions)
    $familyIndex = Get-SCQuestCraftFamilyIndex
    $familyLookup = if ($selectedFamilyOptionIds.Count -gt 0) { New-SCQuestFamilyLookup -FamilyIndex $familyIndex } else { @{} }
    $selectedRecipeFamilyCount = if ($null -ne $familyIndex) {
        @($familyIndex.families | Where-Object { $selectedFamilyOptionIds -contains ([string]$_.optionId -replace '^craftFamily\|', 'questCraftFamily|') }).Count
    } else { $selectedFamilyOptionIds.Count }
    $allSelectableCategoriesSelected = Test-SCQuestAllSelectableCategoriesSelected -SelectedCategoryNames $selectedCategoryNames
    $enableHighValueScripHighlights = @($SelectedOptions) -contains 'highValueScripHighlights'
    $enableWikeloItemHints = @($SelectedOptions) -contains 'wikeloItemHints'
    $enableReputationHints = @($SelectedOptions) -contains 'reputationHints'
    $timings = [ordered]@{
        engineMs = 0
        preparationMs = 0
        rewardFilterMs = 0
        titleMarkersMs = 0
        highlightsMs = 0
        wikeloHintsMs = 0
        diffMs = 0
    }
    $metadata = @{
        source = 'SC Quest Recipe Engine'
        selectedOptionCount = @($SelectedOptions).Count
        selectedBlueprintCategories = @($selectedCategoryNames)
        selectedRecipeFamilies = $selectedRecipeFamilyCount
        highValueScripHighlightsEnabled = $enableHighValueScripHighlights
        wikeloItemHintsEnabled = $enableWikeloItemHints
        reputationHintsEnabled = $enableReputationHints
        blueprintMarkerPolicy = 'Title marker [CH] is synchronized from final linked contract descriptions; mixed shared titles use [CH?].'
        specialMarkerPolicy = 'Ace pilot [A] and scrip [S] markers are always kept when reported by SCMDB; high-value scrip title highlighting is optional.'
        inspectedKeys = $Context.KeyCount
        engine = $null
        engineExitCode = $null
        generatedDescriptionBlocks = 0
        keptDescriptionBlocks = 0
        filteredDescriptionBlocks = 0
        highValueScripHighlightConfigured = 0
        highValueScripHighlightFound = 0
        highValueScripHighlightChanged = 0
        wikeloItemHints = $null
        changedDescriptionLines = 0
        changedTitleLines = 0
        allSelectableCategoriesSelected = $allSelectableCategoriesSelected
        timings = $timings
    }

    if ($Context.KeyCount -lt 1000) {
        $metadata.engine = 'skipped-small-fixture'
        return [pscustomobject]@{
            ModuleId = 'quest'
            Operations = @()
            Warnings = @('Quest module skipped SCMDB recipe pass for a small test fixture.')
            Metadata = $metadata
        }
    }

    Write-Host 'Progress: quest engine start'
    $engineStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $engine = Invoke-SCQuestRecipeEngine -Context $Context -EnableReputationHints:$enableReputationHints
    $engineStopwatch.Stop()
    $timings['engineMs'] = $engineStopwatch.ElapsedMilliseconds
    Write-Host 'Progress: quest engine done'
    Write-Host "Timing: quest engine: $($timings['engineMs']) ms"
    $metadata.engine = $engine.EnginePath
    $metadata.engineExitCode = $engine.ExitCode

    if ($engine.ExitCode -ne 0) {
        return [pscustomobject]@{
            ModuleId = 'quest'
            Operations = @()
            Warnings = @("Quest module engine failed with exit code $($engine.ExitCode). $($engine.Error)")
            Metadata = $metadata
        }
    }

    Write-Host 'Progress: quest preparation start'
    $preparationStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $originalValues = ConvertTo-SCQuestLineValueMap -Lines $Context.Lines
    $patchedValues = ConvertTo-SCQuestLineValueMap -Lines $engine.PatchedLines
    $titleVisibility = @{}
    $titleVisibilityPairs = @{}
    $titleDescriptionMap = (ConvertTo-SCQuestTitleDescriptionMap -TitleDescriptionMap $engine.Report.titleDescriptionMap).Map
    $descriptionTitleMap = (ConvertTo-SCQuestDescriptionTitleMap -TitleDescriptionMap $engine.Report.titleDescriptionMap).Map
    foreach ($descriptionKey in @($descriptionTitleMap.Keys)) {
        foreach ($titleKey in @($descriptionTitleMap[$descriptionKey].Keys)) {
            Set-SCQuestTitleVisibilityPair -PairMap $titleVisibilityPairs -DescriptionKey $descriptionKey -TitleKey $titleKey -HasVisibleRewardBlock:$false
        }
    }

    $descriptionStats = @{
        generated = 0
        kept = 0
        filtered = 0
    }
    $preparationStopwatch.Stop()
    $timings['preparationMs'] = $preparationStopwatch.ElapsedMilliseconds
    Write-Host 'Progress: quest preparation done'
    Write-Host "Timing: quest preparation: $($timings['preparationMs']) ms"

    Write-Host 'Progress: quest filter start'
    Write-Host 'Progress: quest reward filter start'
    $rewardFilterStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    foreach ($key in @($patchedValues.Keys)) {
        $value = [string]$patchedValues[$key]
        if (-not (Test-SCQuestHasRewardBlock -Value $value)) {
            continue
        }

        $descriptionStats.generated++
        $filteredValue = Select-SCQuestRewardBlockCategories -Value $value -SelectedCategoryNames $selectedCategoryNames -SelectedFamilyOptionIds $selectedFamilyOptionIds -FamilyIndex $familyIndex -FamilyLookup $familyLookup
        $patchedValues[$key] = Remove-SCQuestVisibleScmdbBranding -Value $filteredValue

        $hasVisibleRewardBlock = Test-SCQuestHasRewardBlock -Value $filteredValue
        foreach ($titleKey in Get-SCQuestLinkedTitleKeys -DescriptionKey $key -DescriptionTitleMap $descriptionTitleMap) {
            Set-SCQuestTitleVisibilityPair -PairMap $titleVisibilityPairs -DescriptionKey $key -TitleKey $titleKey -HasVisibleRewardBlock $hasVisibleRewardBlock
        }

        if ($hasVisibleRewardBlock) {
            $descriptionStats.kept++
        }
        else {
            $descriptionStats.filtered++
        }
    }
    $rewardFilterStopwatch.Stop()
    $timings['rewardFilterMs'] = $rewardFilterStopwatch.ElapsedMilliseconds
    Write-Host 'Progress: quest reward filter done'
    Write-Host "Timing: quest reward filter: $($timings['rewardFilterMs']) ms"

    $titleVisibility = (ConvertTo-SCQuestTitleVisibilityMap -PairMap $titleVisibilityPairs).Map
    Write-Host 'Progress: quest title markers start'
    $titleMarkersStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $blueprintTitleMarkerStats = Update-SCQuestBlueprintTitleMarkerVisibility -Values $patchedValues -TitleDescriptionMap $titleDescriptionMap -TitleVisibility $titleVisibility
    $titleMarkersStopwatch.Stop()
    $timings['titleMarkersMs'] = $titleMarkersStopwatch.ElapsedMilliseconds
    Write-Host 'Progress: quest title markers done'
    Write-Host "Timing: quest title markers: $($timings['titleMarkersMs']) ms"

    Write-Host 'Progress: quest filter done'
    Write-Host 'Progress: quest extras start'
    $highlightConfig = Get-SCQuestHighValueScripHighlightConfig
    $highlightsStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $highlightStats = Set-SCQuestHighValueScripTitleHighlights -Values $patchedValues -Config $highlightConfig -Enable:$enableHighValueScripHighlights
    $highlightsStopwatch.Stop()
    $timings['highlightsMs'] = $highlightsStopwatch.ElapsedMilliseconds
    Write-Host "Timing: quest highlights: $($timings['highlightsMs']) ms"
    $wikeloHintsStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $wikeloHintStats = Set-SCQuestWikeloItemHints -Values $patchedValues -Enable:$enableWikeloItemHints
    $wikeloHintsStopwatch.Stop()
    $timings['wikeloHintsMs'] = $wikeloHintsStopwatch.ElapsedMilliseconds
    Write-Host "Timing: quest Wikelo hints: $($timings['wikeloHintsMs']) ms"
    Write-Host 'Progress: quest extras done'

    $eventHints = Set-SCQuestEventProgressHints -Values $patchedValues
    $metadata.eventProgressHints = $eventHints

    $operations = @()
    $changedDescriptionLines = 0
    $changedTitleLines = 0
    $changedWikeloHintLines = 0
    $insertedLocalizationLines = 0

    Write-Host 'Progress: quest diff start'
    $diffStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    foreach ($key in @($patchedValues.Keys | Sort-Object)) {
        if (-not $originalValues.ContainsKey($key)) {
            continue
        }

        $original = [string]$originalValues[$key]
        $newValue = [string]$patchedValues[$key]
        if ($newValue -eq $original) {
            continue
        }

        if ((Test-SCQuestHasRewardBlock -Value $original) -or (Test-SCQuestHasRewardBlock -Value $newValue)) {
            $changedDescriptionLines++
        }
        elseif ((Test-SCQuestHasWikeloItemHintBlock -Value $original) -or (Test-SCQuestHasWikeloItemHintBlock -Value $newValue)) {
            $changedWikeloHintLines++
        }
        elseif (Test-SCQuestLooksLikeTitleKey -Key $key) {
            $changedTitleLines++
        }

        $ownedMarkers = @('SCMDB_QUEST_REWARD_BLOCK', 'SCMDB_QUEST_TITLE_MARKERS')
        if ($original -match 'Очки события \(RSI Discovery Month\)' -or $newValue -match 'Очки события \(RSI Discovery Month\)') {
            $ownedMarkers += 'SCMDB_EVENT_PROGRESS'
        }
        if ((Test-SCQuestHasWikeloItemHintBlock -Value $original) -or (Test-SCQuestHasWikeloItemHintBlock -Value $newValue)) {
            $ownedMarkers += 'SCMDB_WIKELO_ITEM_HINT'
        }

        $operations += [pscustomobject]@{
            ModuleId = 'quest'
            OptionId = 'questRewards'
            Key = $key
            Operation = 'replaceValue'
            OriginalValue = $original
            NewValue = $newValue
            OwnedMarkers = $ownedMarkers
        }
    }
    $diffStopwatch.Stop()
    $timings['diffMs'] = $diffStopwatch.ElapsedMilliseconds
    Write-Host 'Progress: quest diff done'
    Write-Host "Timing: quest diff: $($timings['diffMs']) ms"

    $metadata.generatedDescriptionBlocks = $descriptionStats.generated
    $metadata.keptDescriptionBlocks = $descriptionStats.kept
    $metadata.filteredDescriptionBlocks = $descriptionStats.filtered
    $metadata.mappedTitleKeys = @($titleVisibility.Keys).Count
    $metadata.titleDescriptionLinks = @($descriptionTitleMap.Keys).Count
    $metadata.highValueScripHighlightConfigured = $highlightStats.Configured
    $metadata.highValueScripHighlightFound = $highlightStats.Found
    $metadata.highValueScripHighlightChanged = $highlightStats.Changed
    $metadata.highValueScripHighlightTag = $highlightConfig.Tag
    $metadata.wikeloItemHints = $wikeloHintStats
    $metadata.addedBlueprintTitleMarkers = $blueprintTitleMarkerStats.Added
    $metadata.removedBlueprintTitleMarkers = $blueprintTitleMarkerStats.Removed
    $metadata.keptBlueprintTitleMarkers = $blueprintTitleMarkerStats.Kept
    $metadata.mixedBlueprintTitleMarkers = $blueprintTitleMarkerStats.Mixed
    $metadata.changedDescriptionLines = $changedDescriptionLines
    $metadata.changedWikeloHintLines = $changedWikeloHintLines
    $metadata.changedTitleLines = $changedTitleLines
    $metadata.insertedLocalizationLines = $insertedLocalizationLines
    $metadata.engineReportPath = $engine.ReportPath
    $metadata.engineOutputSample = @($engine.OutputLines | Select-Object -First 20)

    return [pscustomobject]@{
        ModuleId = 'quest'
        Operations = @($operations)
        Warnings = @()
        Metadata = $metadata
    }
}

function Remove-SCQuestEventProgressBlock {
    param([AllowEmptyString()][string]$Value)

    # Remove the current prefix and migrate the earlier appended multi-line block.
    $heading = '<EM4>Очки события \(RSI Discovery Month\)</EM4>:'
    $clean = [regex]::Replace($Value, '^' + $heading + '.*?(?:\\n\\n|$)', '')
    return [regex]::Replace($clean, '(?:\\n\\n)?' + $heading + '.*?(?=\\n\\n|$)', '')
}

function New-SCQuestEventProgressMap {
    param([object]$Data)

    $map = @{}
    if ($null -eq $Data -or $null -eq $Data.eventScopes) { return $map }
    foreach ($contract in @($Data.contracts)) {
        if ($null -eq $contract) { continue }
        $key = [string]$contract.descriptionLocKey
        if ([string]::IsNullOrWhiteSpace($key)) { $key = [string]$contract.descriptionKey }
        $key = Get-SCQuestNormalizedIniKey -Key $key.TrimStart('@')
        if ([string]::IsNullOrWhiteSpace($key)) { continue }
        foreach ($tag in @($contract.completionTags)) {
            if ($null -eq $tag) { continue }
            $scopeProperty = $Data.eventScopes.PSObject.Properties[[string]$tag.tag]
            if ($null -eq $scopeProperty -or [string]$scopeProperty.Value.eventName -ne 'Iasi') { continue }
            $points = 0
            if (-not [int]::TryParse([string]$tag.count, [ref]$points) -or $points -le 0) { continue }
            if (-not $map.ContainsKey($key)) { $map[$key] = @{} }
            $rowKey = [string]$tag.tag
            if (-not $map[$key].ContainsKey($rowKey)) {
                $map[$key][$rowKey] = [pscustomobject]@{ Scope = $scopeProperty.Value; Points = @{} }
            }
            # Shared description variants remain a set; never add their awards.
            $map[$key][$rowKey].Points[$points] = $true
        }
    }
    return $map
}

function Format-SCQuestEventProgressBlock {
    param([hashtable]$Rows)

    $labels = @{ Transport = 'Транспорт'; Collection = 'Сбор'; Defense = 'Оборона' }
    $awards = New-Object System.Collections.Generic.List[string]
    $categoryRows = @($Rows.Values | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.Scope.category) })
    foreach ($entry in @($Rows.GetEnumerator() | Sort-Object Key)) {
        $row = $entry.Value
        $category = [string]$row.Scope.category
        if ([string]::IsNullOrWhiteSpace($category) -and $categoryRows.Count -eq 1) {
            $totalPoints = @($row.Points.Keys | Sort-Object { [int]$_ }) -join '/'
            $categoryPoints = @($categoryRows[0].Points.Keys | Sort-Object { [int]$_ }) -join '/'
            if ($totalPoints -eq $categoryPoints) { continue }
        }
        $label = if ([string]::IsNullOrWhiteSpace($category)) { 'Общий зачёт' } elseif ($labels.ContainsKey($category)) { $labels[$category] } else { $category }
        $amounts = @($row.Points.Keys | Sort-Object { [int]$_ })
        $points = if ($amounts.Count -eq 1) { [string]$amounts[0] } else { ($amounts -join '/') + ' (варианты контракта)' }
        $awards.Add($label + ': ' + $points)
    }
    return '<EM4>Очки события (RSI Discovery Month)</EM4>: ' + ($awards -join '; ')
}

function Set-SCQuestEventProgressHints {
    param([hashtable]$Values, [object]$Data)

    # Automatic within the quest module; saved option selections do not gate this.
    if ($PSBoundParameters.ContainsKey('Data')) {
        $map = New-SCQuestEventProgressMap -Data $Data
    }
    else {
        $scmdb = Get-SCQuestScmdbData
        $map = New-SCQuestEventProgressMap -Data $scmdb.Data
    }
    $changed = 0
    $shown = 0
    $presentKeys = @{}
    foreach ($key in @($Values.Keys)) {
        $before = [string]$Values[$key]
        $normalizedKey = Get-SCQuestNormalizedIniKey -Key $key
        $presentKeys[$normalizedKey] = $true
        $after = Remove-SCQuestEventProgressBlock -Value $before
        if ($map.ContainsKey($normalizedKey)) {
            $after = (Format-SCQuestEventProgressBlock -Rows $map[$normalizedKey]) + '\n\n' + $after
            $shown++
        }
        if ($after -ne $before) { $Values[$key] = $after; $changed++ }
    }
    return [pscustomobject]@{ enabled = $true; descriptions = $shown; changed = $changed; source = 'SCMDB completionTags/eventScopes'; missingDescriptionKeys = @($map.Keys | Where-Object { -not $presentKeys.ContainsKey($_) } | Sort-Object) }
}

function Invoke-SCQuestRecipeEngine {
    param(
        [object]$Context,
        [switch]$EnableReputationHints
    )

    $moduleRoot = $PSScriptRoot
    $engineRoot = Join-Path $moduleRoot 'engine'
    $engineScript = Join-Path $engineRoot 'SC_Quest_Recipe_Engine.ps1'

    if (-not (Test-Path -LiteralPath $engineScript -PathType Leaf)) {
        throw "SC quest recipe engine not found: $engineScript"
    }

    $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("sc-quest-module-" + [guid]::NewGuid().ToString('N'))
    $tempLive = Join-Path $tempRoot 'LIVE'
    $tempLoc = Join-Path $tempLive 'data\Localization\korean_(south_korea)'
    $tempGlobal = Join-Path $tempLoc 'global.ini'
    $tempReport = Join-Path $tempRoot 'quest-engine-report.json'

    New-Item -ItemType Directory -Force -Path $tempLoc | Out-Null
    # Event progress is rebuilt after the quest pass. Remove it here so it cannot hide older reputation and payout prefixes.
    $engineLines = foreach ($line in $Context.Lines) {
        if ($line.Contains('Очки события (RSI Discovery Month)')) {
            $separator = $line.IndexOf('=')
            if ($separator -gt 0) {
                $value = Remove-SCQuestEventProgressBlock -Value $line.Substring($separator + 1)
                $line.Substring(0, $separator + 1) + $value
                continue
            }
        }
        $line
    }
    [System.IO.File]::WriteAllLines($tempGlobal, @($engineLines), $Context.EncodingInfo.Encoding)

    $arguments = @{
        GlobalIniPath = $tempGlobal
        NoBackup = $true
        NoCraftIntel = $true
        ReportPath = $tempReport
        OverridesPath = Join-Path $engineRoot 'data\blueprint-overrides.ru.json'
        WikiCachePath = Join-Path $engineRoot 'cache\wiki-items-cache.json'
    }
    if (-not $EnableReputationHints) {
        $arguments.NoReputationIntel = $true
    }

    $engineOutput = @()
    $exitCode = 0
    try {
        $engineOutput = @(& $engineScript @arguments 2>&1 | ForEach-Object { [string]$_ })
    }
    catch {
        $exitCode = 1
        $engineOutput += [string]$_
    }

    $patchedLines = @()
    if (Test-Path -LiteralPath $tempGlobal -PathType Leaf) {
        $patchedLines = [System.IO.File]::ReadAllLines($tempGlobal, $Context.EncodingInfo.Encoding)
    }

    $report = $null
    if (Test-Path -LiteralPath $tempReport -PathType Leaf) {
        $report = Get-Content -LiteralPath $tempReport -Raw | ConvertFrom-Json
    }

    return [pscustomobject]@{
        EnginePath = $engineScript
        TempRoot = $tempRoot
        ReportPath = $tempReport
        ExitCode = $exitCode
        Output = ($engineOutput -join [Environment]::NewLine)
        OutputLines = @($engineOutput | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        Error = if ($exitCode -eq 0) { '' } else { ($engineOutput -join [Environment]::NewLine) }
        PatchedLines = @($patchedLines)
        Report = $report
    }
}

function ConvertTo-SCQuestLineValueMap {
    param([string[]]$Lines)

    $values = @{}
    foreach ($line in @($Lines)) {
        if ($line -match '^\s*([^=;\[][^=]*)=(.*)$') {
            $key = ([string]$Matches[1]).Trim()
            $values[$key] = [string]$Matches[2]
        }
    }

    return $values
}

function Get-SCQuestHighValueScripHighlightConfig {
    $path = Join-Path $PSScriptRoot 'data\high-value-scrip-contracts.json'
    $empty = [pscustomobject]@{
        Tag = 'EM2'
        Keys = @{}
    }

    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $empty
    }

    $json = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    $tag = if ($json.styleTag -match '^EM[1-5]$') { [string]$json.styleTag } else { 'EM2' }
    $keys = @{}
    foreach ($contract in @($json.contracts)) {
        if ($null -eq $contract -or [string]::IsNullOrWhiteSpace([string]$contract.titleKey)) {
            continue
        }

        $keys[(Get-SCQuestNormalizedIniKey -Key ([string]$contract.titleKey))] = $true
    }

    return [pscustomobject]@{
        Tag = $tag
        Keys = $keys
    }
}

function Set-SCQuestHighValueScripTitleHighlights {
    param(
        [hashtable]$Values,
        [object]$Config,
        [bool]$Enable = $true
    )

    $configured = @($Config.Keys.Keys).Count
    $found = 0
    $changed = 0

    foreach ($key in @($Values.Keys)) {
        if (-not (Test-SCQuestLooksLikeTitleKey -Key $key)) {
            continue
        }

        $normalizedKey = Get-SCQuestNormalizedIniKey -Key $key
        if (-not $Config.Keys.ContainsKey($normalizedKey)) {
            continue
        }

        $found++
        $current = [string]$Values[$key]
        $updated = Set-SCQuestTitleHighlight -Value $current -Enabled $Enable -Tag $Config.Tag
        if ($updated -ne $current) {
            $Values[$key] = $updated
            $changed++
        }
    }

    return [pscustomobject]@{
        Configured = $configured
        Found = $found
        Changed = $changed
    }
}

function Set-SCQuestTitleHighlight {
    param(
        [AllowEmptyString()][string]$Value,
        [bool]$Enabled,
        [string]$Tag = 'EM2'
    )

    if ($Tag -notmatch '^EM[1-5]$') {
        $Tag = 'EM2'
    }

    $prefix = ''
    $title = [string]$Value
    $markerPattern = '^\s*((?:<EM[1-5]>\[[^\]]+\]</EM[1-5]>|\[[^\]]+\])\s*)'
    while ($title -match $markerPattern) {
        $prefix += $Matches[1]
        $title = $title.Substring($Matches[0].Length)
    }

    $title = Remove-SCQuestTitleHighlight -Value $title -Tag $Tag
    $suffix = ''
    $suffixMatch = [regex]::Match(
        $title,
        '\s*(?:<EM[1-5]>)?(?:\[\d+(?:\.\d+)?K?(?:\s*-\s*\d+(?:\.\d+)?K?|\+|(?:/\d+(?:\.\d+)?K?)+)?\]|\[[^\]]*:\d+(?:\.\d+)?K?(?:/[^\]]+)*\]|\[РЕП\])(?:</EM[1-5]>)?\s*$')
    if ($suffixMatch.Success) {
        $suffix = $suffixMatch.Value
        $title = $title.Substring(0, $suffixMatch.Index)
    }

    $title = Remove-SCQuestTitleHighlight -Value $title -Tag $Tag
    if ([string]::IsNullOrWhiteSpace($title)) {
        return ($prefix + $suffix).TrimEnd()
    }

    if ($Enabled) {
        return $prefix + "<$Tag>$title</$Tag>" + $suffix
    }

    return $prefix + $title + $suffix
}

function Remove-SCQuestTitleHighlight {
    param(
        [AllowEmptyString()][string]$Value,
        [string]$Tag = 'EM2'
    )

    $clean = [string]$Value
    $pattern = '^\s*<EM[1-5]>(.*?)</EM[1-5]>\s*$'
    do {
        $before = $clean
        $clean = [regex]::Replace($clean, $pattern, '$1')
        $clean = [regex]::Replace($clean, '^\s*<EM[1-5]>', '')
        $clean = [regex]::Replace($clean, '</EM[1-5]>\s*$', '')
    }
    while ($clean -ne $before)

    return $clean
}

function Remove-SCQuestVisibleScmdbBranding {
    param([AllowEmptyString()][string]$Value)

    return [regex]::Replace(
        [string]$Value,
        '<EM(?<tag>[1-5])>(?<title>Доступные чертежи|Возможные чертежи) \(SCMDB\)</EM\k<tag>>',
        '<EM${tag}>${title}</EM${tag}>')
}

function Test-SCQuestHasWikeloItemHintBlock {
    param([AllowEmptyString()][string]$Value)

    return $script:SCWikeloSection.IsMatch([string]$Value)
}

function Remove-SCQuestWikeloItemHintBlock {
    param([AllowEmptyString()][string]$Value)

    return (Remove-SCWikeloItemHintBlock -Value $Value)
}

function Set-SCQuestWikeloItemHintBlock {
    param([AllowEmptyString()][string]$Value, [string]$Block)

    return (Set-SCWikeloItemHintBlock -Value $Value -Block $Block)
}

function ConvertTo-SCQuestArray {
    param($Value)

    if ($null -eq $Value) {
        return @()
    }

    if ($Value -is [System.Array]) {
        return $Value
    }

    return @($Value)
}

function Get-SCQuestPropertyValue {
    param(
        [Parameter(Mandatory = $true)]$Object,
        [Parameter(Mandatory = $true)][string]$Name
    )

    if ($null -eq $Object) {
        return $null
    }

    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return $null
    }

    return $property.Value
}

function Invoke-SCQuestScmdbJson {
    param([Parameter(Mandatory = $true)][string]$Uri)

    try {
        return (Invoke-RestMethod -Uri $Uri -UseBasicParsing -TimeoutSec 20)
    }
    catch {
        if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
            $json = & curl.exe -L --silent --show-error --fail --max-time 40 `
                -A 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0 Safari/537.36' `
                -H 'Accept: application/json,text/plain,*/*' `
                -e 'https://scmdb.net/' `
                $Uri
            if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($json)) {
                return ($json | ConvertFrom-Json)
            }
        }

        throw
    }
}

function Get-SCQuestScmdbData {
    $cacheDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'scmdb\cache'
    if (-not (Test-Path -LiteralPath $cacheDir -PathType Container)) {
        throw 'SCMDB cache is missing. Refresh cache before applying.'
    }

    $cacheFile = Get-SCActiveScmdbCacheFile -CacheDirectory $cacheDir
    if ($null -eq $cacheFile) {
        throw 'SCMDB cache is missing. Refresh cache before applying.'
    }

    $payload = Get-Content -LiteralPath $cacheFile.FullName -Encoding UTF8 -Raw | ConvertFrom-Json
    if ([string]::IsNullOrWhiteSpace([string]$payload.version) -or $null -eq $payload.data) {
        throw "SCMDB cache is invalid: $($cacheFile.FullName)"
    }

    return [pscustomobject]@{
        Version = [string]$payload.version
        Data = $payload.data
    }
}

function Get-SCQuestCleanWikeloShipName {
    param([AllowEmptyString()][string]$Name)

    $ship = (([string]$Name) -replace '\s+', ' ').Trim()
    $ship = [regex]::Replace($ship, '\s+Wikelo\s+(?:War|Work|Sneak|Savior|Speedy)?\s*Special\s*$', '', 'IgnoreCase').Trim()
    $ship = [regex]::Replace($ship, '\s+Wikelo\s+Special\s*$', '', 'IgnoreCase').Trim()
    $ship = [regex]::Replace($ship, '\s+Wikelo\s*$', '', 'IgnoreCase').Trim()

    return $ship
}

function Get-SCQuestWikeloOrderAmountLabel {
    param($Order, [int]$UnitsPerItem = 1)

    # SCMDB uses separate fields for discrete items and cargo volume. Zero means no bound.
    $culture = [Globalization.CultureInfo]::InvariantCulture
    foreach ($unit in 'Amount', 'SCU') {
        $bounds = foreach ($prefix in 'min', 'max') {
            $raw = Get-SCQuestPropertyValue -Object $Order -Name ($prefix + $unit)
            $value = [decimal]0
            if (-not [decimal]::TryParse([string]$raw, [Globalization.NumberStyles]::AllowDecimalPoint, $culture, [ref]$value) -or $value -le 0) { continue }
            if ($unit -eq 'Amount') { $value *= $UnitsPerItem }
            $value.ToString('0.############################', $culture)
        }
        if ($bounds) {
            $label = ($bounds | Select-Object -Unique) -join '-'
            if ($unit -eq 'SCU') { return "$label SCU" }
            return $label
        }
    }
    return ''
}

function Get-SCQuestWikeloCraftInputs {
    param([string]$CacheKey)

    $catalog = Read-SCCraftingCatalog -CacheKey $CacheKey
    $inputs = @{}
    foreach ($recipe in $catalog.blueprintData.blueprints) {
        if ($recipe.gear -ne 'missionitems' -or -not $recipe.productName) { continue }

        # Only discrete inventory items get a ship list. Bulk resources can still be alternatives.
        $inputs[$recipe.productName] = @(
            foreach ($slot in $recipe.tiers[0].slots) {
                foreach ($option in $slot.options) {
                    if ($option.type -ne 'item') { continue }
                    $choice = ''
                    if ($slot.options.Count -gt 1) {
                        $choices = foreach ($part in $slot.options) {
                            $name = if ($part.type -eq 'item') { $part.itemName } else { $part.resourceName }
                            Format-SCCraftingIngredient -Name $name -Quantity $part.quantity -Kind $part.type
                        }
                        $choice = $choices -join ' или '
                    }
                    [pscustomobject]@{
                        Name = [string]$option.itemName
                        Units = [int]$option.quantity
                        Product = [string]$recipe.productName
                        Choice = $choice
                    }
                }
            }
        )
    }
    return $inputs
}

function Add-SCQuestWikeloShipOrder {
    param([hashtable]$Resources, [string]$Name, [string]$Ship, $Order, $Ingredient)

    if (-not $Resources.ContainsKey($Name)) {
        $Resources[$Name] = [pscustomobject]@{ Name = $Name; Ships = @{}; Crafts = @{}; ResourceIds = @{} }
    }
    $entry = $Resources[$Name]
    if ($null -eq $Ingredient) {
        $entry.ResourceIds[[string]$Order.resource] = $true
        $ships = $entry.Ships
        $amount = Get-SCQuestWikeloOrderAmountLabel -Order $Order
    }
    else {
        $product = $Ingredient.Product
        if (-not $entry.Crafts.ContainsKey($product)) {
            $entry.Crafts[$product] = [pscustomobject]@{ Product = $product; Choice = $Ingredient.Choice; Ships = @{} }
        }
        $ships = $entry.Crafts[$product].Ships
        $amount = Get-SCQuestWikeloOrderAmountLabel -Order $Order -UnitsPerItem $Ingredient.Units
    }

    if (-not $ships.ContainsKey($Ship)) {
        $ships[$Ship] = $amount
    }
    elseif ($amount -and $ships[$Ship] -ne $amount) {
        $amounts = @($ships[$Ship] -split '/' | Where-Object { $_ }) + $amount
        $ships[$Ship] = ($amounts | Sort-Object -Unique) -join '/'
    }
}

function Get-SCQuestWikeloVehicleNames {
    param($Contract, [hashtable]$Values)

    foreach ($reward in $Contract.itemRewards) {
        if ($reward.itemType -eq 'vehicle' -and $reward.name) {
            $reward.name
        }
        elseif ($reward.type -eq 'weighted_choice') {
            # Some guaranteed vehicles (e.g. Wolf War) are bundled with equipment.
            foreach ($group in $reward.groups) {
                if ($group.probability -ne 1) { continue }
                foreach ($item in $group.items) {
                    if ($item.itemType -eq 'vehicle' -and $item.name) { $item.name }
                }
            }
        }
        elseif (-not $reward.name -and $Contract.debugName -eq 'TheCollector_Vehicle_Ground_Ursa_Medical' -and
                $reward.entityClass -eq '6b621d46-86d6-4f5a-835f-b98242c51876') {
            # SCMDB 13486822 omits both name and itemType for this reward.
            $Values['TheCollector_ShipMod_URSA_Medivac_VehicleName']
        }
    }
}

function New-SCQuestWikeloResourceShipMap {
    param([hashtable]$Values = @{})

    $scmdb = Get-SCQuestScmdbData
    $data = $scmdb.Data
    $contracts = @(ConvertTo-SCQuestArray $data.contracts)
    $contracts += @(ConvertTo-SCQuestArray (Get-SCQuestPropertyValue -Object $data -Name 'legacyContracts'))
    $inputs = Get-SCQuestWikeloCraftInputs -CacheKey $scmdb.Version

    # Count variants before excluding Favor-only trades so Wolf Sneak stays identifiable.
    $variants = @{}
    $trades = foreach ($contract in $contracts) {
        if (-not $contract.haulingOrders) { continue }
        # Some ATLS debug names spell TheCollector with three Ls. Prefer the issuer.
        if ($contract.contractorNameKey -or $contract.contractorName) {
            if ($contract.contractorNameKey -ne '@TheCollector_From' -and $contract.contractorName -ne 'Wikelo') { continue }
        }
        elseif ($contract.debugName -notmatch '^TheCollector_') { continue }

        foreach ($name in Get-SCQuestWikeloVehicleNames -Contract $contract -Values $Values) {
            $ship = Get-SCQuestCleanWikeloShipName -Name $name
            if (-not $ship) { continue }
            if (-not $variants.ContainsKey($ship)) { $variants[$ship] = @{} }
            $variants[$ship][$name] = $true
            [pscustomobject]@{ Ship = $ship; Reward = $name; Orders = $contract.haulingOrders }
        }
    }

    $resources = @{}
    foreach ($trade in $trades) {
        $ship = $trade.Ship
        if ($variants[$ship].Count -gt 1 -and $trade.Reward -match '\sWikelo\s+(\w+)\s+Special\s*$') {
            $ship += " ($($Matches[1]))"
        }
        foreach ($order in $trade.Orders) {
            if ([string]::IsNullOrWhiteSpace($order.resource)) { continue }
            $pool = Get-SCQuestPropertyValue -Object $data.resourcePools -Name $order.resource
            $name = if ($pool.name) { [string]$pool.name } else { [string]$order.resource }
            if ($name -eq 'Wikelo Favor') { continue }

            Add-SCQuestWikeloShipOrder -Resources $resources -Name $name -Ship $ship -Order $order
            foreach ($ingredient in $inputs[$name]) {
                Add-SCQuestWikeloShipOrder -Resources $resources -Name $ingredient.Name -Ship $ship -Order $order -Ingredient $ingredient
            }
        }
    }

    return [pscustomobject]@{
        Version = $scmdb.Version
        Resources = $resources
    }
}

function Get-SCQuestWikeloDescriptionCandidates {
    param([Parameter(Mandatory = $true)][string]$NameKey)

    $candidates = New-Object System.Collections.Generic.List[string]
    function Add-Candidate([string]$Key) {
        if (-not [string]::IsNullOrWhiteSpace($Key)) {
            $candidates.Add($Key)
        }
    }

    function Add-ReplacedCandidate([string]$Pattern, [string]$Replacement) {
        $candidate = $NameKey -replace $Pattern, $Replacement
        if ($candidate -ne $NameKey) {
            Add-Candidate $candidate
        }
    }

    Add-ReplacedCandidate '_Name' '_Desc'
    Add-ReplacedCandidate '_name' '_desc'
    Add-ReplacedCandidate 'item_Name' 'item_Desc'
    Add-ReplacedCandidate 'item_name' 'item_desc'
    Add-ReplacedCandidate 'item_NameCarryable' 'item_DescCarryable'
    Add-ReplacedCandidate 'item_Name_Carryable' 'item_Desc_Carryable'
    Add-ReplacedCandidate 'vehicle_Name' 'vehicle_Desc'
    Add-Candidate ($NameKey + '_desc')
    Add-Candidate ($NameKey + '_des')

    if ($NameKey -match '^items_commodities_(.+)$') {
        Add-Candidate ($NameKey + '_desc')
        Add-Candidate ($NameKey + '_des')
        if ($NameKey -match 'valakkarfang_.*irradiated') {
            Add-Candidate 'items_commodities_valakkarfang_irradiated_desc'
        }
        elseif ($NameKey -match 'valakkarfang') {
            Add-Candidate 'items_commodities_valakkarfang_desc'
        }

        if ($NameKey -match 'valakkarpearl_.*irradiated') {
            Add-Candidate 'items_commodities_valakkarpearl_irradiated_desc'
        }
    }

    return @($candidates.ToArray() | Sort-Object -Unique)
}

function Get-SCQuestWikeloDescriptionIndex {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Resources,
        [Parameter(Mandatory = $true)][hashtable]$Values
    )

    $keys = @{}
    foreach ($entry in $Values.GetEnumerator()) {
        $value = (([string]$entry.Value) -replace 'Â ', ' ' -replace [string][char]0x00A0, ' ').Trim()
        if (-not $Resources.ContainsKey($value)) { continue }

        foreach ($candidate in Get-SCQuestWikeloDescriptionCandidates -NameKey ([string]$entry.Key)) {
            if ($Values.ContainsKey($candidate)) {
                if (-not $keys.ContainsKey($value)) { $keys[$value] = @{} }
                $keys[$value][$candidate] = $true
            }
        }
    }

    return $keys
}

function Format-SCQuestWikeloShipLines {
    param([hashtable]$Ships)

    foreach ($name in @($Ships.Keys | Sort-Object)) {
        $amount = $Ships[$name]
        if ($amount) { "- $amount на $name" }
        else { "- $name" }
    }
}

function Format-SCQuestWikeloItemHintBlock {
    param([object[]]$Entries)

    $sections = New-Object System.Collections.Generic.List[string]
    $ordered = @($Entries | Sort-Object Name)
    $supplies = @($ordered | Where-Object { $_.Ships.Count -gt 0 })
    $direct = @(
        foreach ($entry in $supplies) {
            # These variants share one description even if only one variant has orders.
            # Keep the inventory label and use single line breaks inside the Wikelo block.
            if ($entry.Name -match '^Irradiated Valakkar (?:Pearl|Fang) \(([^()]+)\)$') {
                "<EM4>[$($Matches[1])]</EM4>"
            }
            # Carinite (Raw) has a name but no separate description in 13486822.
            # Explicitly label the requested item without assigning orders to Raw.
            elseif ($supplies.Count -gt 1 -or $entry.Name -eq 'Carinite') {
                "<EM4>[$($entry.Name)]</EM4>"
            }
            Format-SCQuestWikeloShipLines -Ships $entry.Ships
        }
    )
    if ($direct.Count -gt 0) {
        $sections.Add(('<EM4>Заказы Wikelo</EM4>' + '\n' + ($direct -join '\n')))
    }

    foreach ($entry in $ordered) {
        foreach ($craft in @($entry.Crafts.Values | Sort-Object Product)) {
            $lines = @(
                "<EM4>Wikelo · Крафт $($craft.Product)</EM4>"
                if ($craft.Choice) { "На один крафт: $($craft.Choice)" }
                Format-SCQuestWikeloShipLines -Ships $craft.Ships
            )
            $sections.Add(($lines -join '\n'))
        }
    }

    return ($sections.ToArray() -join '\n\n')
}

function Set-SCQuestWikeloItemHints {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Values,
        [bool]$Enable = $true
    )

    $cleaned = 0
    foreach ($key in @($Values.Keys)) {
        $current = [string]$Values[$key]
        $clean = Remove-SCQuestWikeloItemHintBlock -Value $current
        if ($clean -ne $current) {
            $Values[$key] = $clean
            $cleaned++
        }
    }

    $stats = [ordered]@{
        enabled = [bool]$Enable
        scmdbVersion = ''
        resourceCount = 0
        mappedResources = 0
        unmappedResources = 0
        targetDescriptionKeys = 0
        changedItemDescriptions = 0
        cleanedExistingBlocks = $cleaned
        unmappedResourceSample = @()
    }

    if (-not $Enable) {
        return [pscustomobject]$stats
    }

    $wikelo = New-SCQuestWikeloResourceShipMap -Values $Values
    $stats.scmdbVersion = [string]$wikelo.Version
    $stats.resourceCount = @($wikelo.Resources.Keys).Count

    $targets = @{}
    $unmapped = New-Object System.Collections.Generic.List[string]
    $descriptionIndex = Get-SCQuestWikeloDescriptionIndex -Resources $wikelo.Resources -Values $Values
    foreach ($resourceName in @($wikelo.Resources.Keys | Sort-Object)) {
        if (-not $descriptionIndex.ContainsKey($resourceName)) {
            $unmapped.Add([string]$resourceName)
            continue
        }

        $stats.mappedResources++
        foreach ($descriptionKey in $descriptionIndex[$resourceName].Keys) {
            if (-not $targets.ContainsKey($descriptionKey)) {
                $targets[$descriptionKey] = New-Object System.Collections.Generic.List[object]
            }
            $targets[$descriptionKey].Add($wikelo.Resources[$resourceName])
        }
    }

    foreach ($target in $targets.GetEnumerator()) {
        $key = [string]$target.Key
        $block = Format-SCQuestWikeloItemHintBlock -Entries $target.Value.ToArray()
        if ([string]::IsNullOrWhiteSpace($block)) {
            continue
        }

        $current = [string]$Values[$key]
        $updated = Set-SCQuestWikeloItemHintBlock -Value $current -Block $block
        if ($updated -ne [string]$Values[$key]) {
            $Values[$key] = $updated
            $stats.changedItemDescriptions++
        }
    }

    $stats.unmappedResources = $unmapped.Count
    $stats.targetDescriptionKeys = $targets.Keys.Count
    $stats.unmappedResourceSample = @($unmapped | Select-Object -First 20)

    return [pscustomobject]$stats
}

function Get-SCQuestSelectedCategoryNames {
    param([string[]]$SelectedOptions)

    $map = @{
        shipComponents = 'Корабельные компоненты'
        shipWeapons = 'Корабельные орудия'
        miningLasers = 'Добывающие лазеры'
        armorAndClothing = 'Броня/одежда'
        fpsWeapons = 'Оружие'
    }

    $names = @()
    foreach ($option in @('shipComponents', 'shipWeapons', 'miningLasers', 'armorAndClothing', 'fpsWeapons')) {
        if ($SelectedOptions -contains $option) {
            $names += $map[$option]
        }
    }

    foreach ($optionId in @(Get-SCQuestSelectedFamilyOptionIds -SelectedOptions $SelectedOptions)) {
        $parts = ([string]$optionId).Split('|')
        if ($parts.Count -ge 2 -and -not [string]::IsNullOrWhiteSpace($parts[1])) {
            $names += [string]$parts[1]
        }
    }

    return @($names | Sort-Object -Unique)
}

function Get-SCQuestSelectedFamilyOptionIds {
    param([string[]]$SelectedOptions)

    $optionIds = @(
        @($SelectedOptions) |
            ForEach-Object { [string]$_ } |
            Where-Object {
                $_.StartsWith('questCraftFamily|', [System.StringComparison]::OrdinalIgnoreCase) -and
                $_ -notmatch '^questCraftFamily\|(?:Снаряжение/расходники|Материалы/особое)\|'
            }
    )

    $expanded = New-Object System.Collections.Generic.List[string]
    $migrationMap = New-SCQuestCraftFamilyOptionMigrationMap -FamilyIndex (Get-SCQuestCraftFamilyIndex)
    foreach ($optionId in @($optionIds)) {
        $value = ConvertTo-SCCraftingFamilyOptionId -OptionId ([string]$optionId)
        $expanded.Add($value)
        if ($value -in @(
            'questCraftFamily|Корабельные компоненты|Охладители|exact:NightFall',
            'questCraftFamily|Корабельные компоненты|Охладители|exact:SnowBlind'
        )) {
            $expanded.Add('questCraftFamily|Корабельные компоненты|Охладители|component:SnowBlind-NightFall')
        }
        if ($value -eq 'questCraftFamily|Броня/одежда|Тяжёлая броня|armor:BUL-H4') {
            $expanded.Add('questCraftFamily|Броня/одежда|Сверхтяжёлая броня|armor:BUL-H4')
        }
        if ($value -eq 'questCraftFamily|Броня/одежда|Андерсьюты/костюмы|armor:BUL-H4') {
            $expanded.Add('questCraftFamily|Броня/одежда|Сверхтяжёлая броня|armor:BUL-H4')
        }
        if ($value -eq 'questCraftFamily|Оружие|Пулемёты|variant:Vendetta HMG') {
            $expanded.Add('questCraftFamily|Оружие|Тяжёлые пулемёты|variant:Vendetta HMG')
        }
        if ($value.StartsWith('questCraftFamily|Добывающие лазеры|Добывающие лазеры|', [System.StringComparison]::OrdinalIgnoreCase)) {
            $expanded.Add(($value -replace '^questCraftFamily\|Добывающие лазеры\|', 'questCraftFamily|Горное оборудование|'))
        }
        if ($migrationMap.ContainsKey($value)) {
            foreach ($targetOptionId in @($migrationMap[$value].ToArray())) {
                $expanded.Add([string]$targetOptionId)
            }
        }
    }

    return @($expanded.ToArray() | Sort-Object -Unique)
}

function Get-SCQuestCraftFamilyIndex {
    $cacheDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'mining\cache'
    if (-not (Test-Path -LiteralPath $cacheDir -PathType Container)) {
        return $null
    }

    $cacheFile = $null
    try {
        $scmdb = Get-SCQuestScmdbData
        $safeCacheKey = [regex]::Replace([string]$scmdb.Version, '[^A-Za-z0-9._-]', '_')
        $expectedPath = Join-Path $cacheDir ("craft-family-index-{0}.json" -f $safeCacheKey)
        if (Test-Path -LiteralPath $expectedPath -PathType Leaf) {
            $cacheFile = Get-Item -LiteralPath $expectedPath
        }
    }
    catch {
        $cacheFile = $null
    }

    if ($null -eq $cacheFile) {
        $cacheFile = Get-ChildItem -LiteralPath $cacheDir -Filter 'craft-family-index-*.json' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '(?i)-(live|ptu)\.' } |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
    }

    if ($null -eq $cacheFile) {
        return $null
    }

    try {
        return (Get-Content -LiteralPath $cacheFile.FullName -Encoding UTF8 -Raw | ConvertFrom-Json)
    }
    catch {
        return $null
    }
}

function Get-SCQuestLegacyCraftFamilyKeysForName {
    param(
        [AllowEmptyString()][string]$Name,
        [AllowEmptyString()][string]$Category
    )

    $label = ([string]$Name).Trim()
    $keys = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($label)) {
        $keys.Add("exact:$label")
    }

    if ($Category -eq 'Корабельные компоненты') {
        if ($label -match '^FR-(66|76|86)$') { $keys.Add('component:FR-series') }
        if ($label -match '^FullSpec(?:-(Go|Max))?$') { $keys.Add('component:FullSpec') }
        if ($label -match '^(SnowBlind|NightFall)$') { $keys.Add('component:SnowBlind-NightFall') }
        if ($label -match '^QuadraCell(?:\s+(MT|MX))?$') { $keys.Add('component:QuadraCell') }
        if ($label -match '^(LumaCore|LuxCore)$') { $keys.Add('component:LumaCore-LuxCore') }
        if ($label -match '^([567])(CA|MA|SA)\s+''[^'']+''$') { $keys.Add("component:$($Matches[1])-series") }
        if ($label -match '^JS-\d+$') { $keys.Add('component:JS-series') }
        if ($label -match '^V801-\d+$') { $keys.Add('component:V801-series') }
        if ($label -match '^(.+?)(?:\s+(EX|SL|XL|Pro))$') { $keys.Add("component:$($Matches[1].Trim())") }
        if ($label -match '^(.+?)-(Go|Max|Lite)$') { $keys.Add("component:$($Matches[1].Trim())") }
    }

    return @($keys.ToArray() | Sort-Object -Unique)
}

function New-SCQuestCraftFamilyOptionMigrationMap {
    param([object]$FamilyIndex)

    $map = @{}
    if ($null -eq $FamilyIndex -or $null -eq $FamilyIndex.families) {
        return $map
    }

    foreach ($entry in @($FamilyIndex.families)) {
        $sourceOptionId = [string]$entry.optionId
        if ([string]::IsNullOrWhiteSpace($sourceOptionId)) {
            continue
        }

        $targetOptionId = 'questCraftFamily|' + (Get-SCQuestFamilyOptionSuffix -OptionId $sourceOptionId)
        foreach ($name in @($entry.names)) {
            foreach ($legacyKey in @(Get-SCQuestLegacyCraftFamilyKeysForName -Name ([string]$name) -Category ([string]$entry.category))) {
                $legacyOptionId = 'questCraftFamily|{0}|{1}|{2}' -f [string]$entry.category, [string]$entry.subcategory, [string]$legacyKey
                if (-not $map.ContainsKey($legacyOptionId)) {
                    $map[$legacyOptionId] = New-Object System.Collections.Generic.List[string]
                }
                if (-not $map[$legacyOptionId].Contains($targetOptionId)) {
                    $map[$legacyOptionId].Add($targetOptionId)
                }
            }
        }
    }

    return $map
}

function Get-SCQuestFamilyOptionSuffix {
    param([AllowEmptyString()][string]$OptionId)

    $value = [string]$OptionId
    $separator = $value.IndexOf('|')
    if ($separator -lt 0) {
        return $value
    }

    return $value.Substring($separator + 1)
}

function Normalize-SCQuestRecipeName {
    param([AllowEmptyString()][string]$Name)

    return ((Normalize-SCCraftingProductName -Name $Name) -replace '\s+', ' ').Trim()
}

function New-SCQuestFamilyLookup {
    param([object]$FamilyIndex)

    $lookup = @{}
    if ($null -eq $FamilyIndex -or $null -eq $FamilyIndex.families) {
        return $lookup
    }

    foreach ($entry in @($FamilyIndex.families)) {
        $sourceOptionId = [string]$entry.optionId
        if ([string]::IsNullOrWhiteSpace($sourceOptionId)) {
            continue
        }

        $questOptionId = 'questCraftFamily|' + (Get-SCQuestFamilyOptionSuffix -OptionId $sourceOptionId)
        foreach ($name in @($entry.names)) {
            $normalized = Normalize-SCQuestRecipeName -Name ([string]$name)
            if (-not [string]::IsNullOrWhiteSpace($normalized)) {
                $lookup[$normalized] = $questOptionId
            }
        }

        $label = Normalize-SCQuestRecipeName -Name ([string]$entry.label)
        if (-not [string]::IsNullOrWhiteSpace($label) -and -not $lookup.ContainsKey($label)) {
            $lookup[$label] = $questOptionId
        }
    }

    return $lookup
}

function Get-SCQuestRecipeNameFromRewardLine {
    param([AllowEmptyString()][string]$Line)

    $lineText = [string]$Line
    if ($lineText -notmatch '^\s*-\s*(.+)$') {
        return $null
    }

    $name = [string]$Matches[1]
    $dashIndex = $name.IndexOf(' — ')
    if ($dashIndex -ge 0) {
        $name = $name.Substring(0, $dashIndex)
    }

    return (Normalize-SCQuestRecipeName -Name $name)
}

function Get-SCQuestKnownCategoryNames {
    return @(
        'Корабельные компоненты',
        'Корабельные орудия',
        'Добывающие лазеры',
        'Горное оборудование',
        'Броня/одежда',
        'Оружие',
        'Оружейные насадки',
        'Снаряжение/расходники',
        'Материалы/особое',
        'Не распознано'
    )
}

function Get-SCQuestSelectableCategoryNames {
    return @(
        'Корабельные компоненты',
        'Корабельные орудия',
        'Горное оборудование',
        'Броня/одежда',
        'Оружие',
        'Оружейные насадки'
    )
}

function Test-SCQuestAllSelectableCategoriesSelected {
    param([string[]]$SelectedCategoryNames)

    $selected = @{}
    foreach ($name in @($SelectedCategoryNames)) {
        $selected[$name] = $true
    }

    foreach ($name in Get-SCQuestSelectableCategoryNames) {
        if (-not $selected.ContainsKey($name)) {
            return $false
        }
    }

    return $true
}

function Test-SCQuestHasRewardBlock {
    param([AllowEmptyString()][string]$Value)

    return ($Value -match '\\n\\n<EM\d>(Доступные чертежи|Возможные чертежи)(?: \(SCMDB\))?</EM\d>')
}

function Select-SCQuestRewardBlockCategories {
    param(
        [Parameter(Mandatory = $true)][string]$Value,
        [string[]]$SelectedCategoryNames,
        [string[]]$SelectedFamilyOptionIds,
        [object]$FamilyIndex,
        [hashtable]$FamilyLookup
    )

    $match = [regex]::Match(
        $Value,
        '(?s)^(?<prefix>.*?)(?<block>\\n\\n<EM\d>(?:Доступные чертежи|Возможные чертежи)(?: \(SCMDB\))?</EM\d>.*)$'
    )

    if (-not $match.Success) {
        return $Value
    }

    $selected = @{}
    foreach ($name in @($SelectedCategoryNames)) {
        # Keep the heading recognizable so old generated blocks can be removed.
        if ($name -notin @('Снаряжение/расходники', 'Материалы/особое')) { $selected[$name] = $true }
    }

    $selectedFamilies = @{}
    foreach ($optionId in @($SelectedFamilyOptionIds)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$optionId)) {
            $selectedFamilies[[string]$optionId] = $true
        }
    }
    $useFamilyFilter = ($selectedFamilies.Count -gt 0)
    if ($null -eq $FamilyLookup) {
        $FamilyLookup = if ($useFamilyFilter) { New-SCQuestFamilyLookup -FamilyIndex $FamilyIndex } else { @{} }
    }

    $known = @{}
    foreach ($name in Get-SCQuestKnownCategoryNames) {
        $known[$name] = $true
    }

    $prefix = [string]$match.Groups['prefix'].Value
    $block = [string]$match.Groups['block'].Value
    $blockBody = [regex]::Replace($block, '^\\n\\n', '')
    $lines = @($blockBody -split '\\n')
    if ($lines.Count -eq 0) {
        return $Value
    }

    $header = $lines[0]
    $kept = New-Object System.Collections.Generic.List[string]
    $includeCurrentCategory = $false
    $keptItemCount = 0
    $currentCategory = $null
    $categoryItemCounts = [ordered]@{}
    $categoryBuffer = New-Object System.Collections.Generic.List[string]
    $pendingCategoryLines = New-Object System.Collections.Generic.List[string]
    $categoryBulletCount = 0

    function Flush-SCQuestCategoryBuffer {
        if ($categoryBuffer -and $categoryBulletCount -gt 0) {
            if ($kept.Count -gt 0) {
                $kept.Add('')
            }
            foreach ($bufferLine in $categoryBuffer) {
                $kept.Add([string]$bufferLine)
            }
        }
    }

    for ($index = 1; $index -lt $lines.Count; $index++) {
        $line = [string]$lines[$index]
        if ([string]::IsNullOrWhiteSpace($line)) {
            continue
        }

        $headingMatch = [regex]::Match($line, '^<EM\d>(.+?)</EM\d>$')
        if ($headingMatch.Success -and $known.ContainsKey([string]$headingMatch.Groups[1].Value)) {
            Flush-SCQuestCategoryBuffer
            $category = [string]$headingMatch.Groups[1].Value
            $includeCurrentCategory = $selected.ContainsKey($category)
            $currentCategory = if ($includeCurrentCategory) { $category } else { $null }
            $categoryBuffer = New-Object System.Collections.Generic.List[string]
            $pendingCategoryLines = New-Object System.Collections.Generic.List[string]
            $categoryBulletCount = 0
            if ($includeCurrentCategory) {
                if (-not $categoryItemCounts.Contains($category)) {
                    $categoryItemCounts[$category] = 0
                }
                $categoryBuffer.Add($line)
            }
            continue
        }

        if ($includeCurrentCategory) {
            if ($line -match '^- ') {
                $recipeName = Get-SCQuestRecipeNameFromRewardLine -Line $line
                if ($useFamilyFilter) {
                    if ([string]::IsNullOrWhiteSpace($recipeName) -or -not $familyLookup.ContainsKey($recipeName)) {
                        continue
                    }

                    $familyOptionId = [string]$familyLookup[$recipeName]
                    if (-not $selectedFamilies.ContainsKey($familyOptionId)) {
                        continue
                    }
                }

                foreach ($pendingLine in $pendingCategoryLines) {
                    $categoryBuffer.Add([string]$pendingLine)
                }
                $pendingCategoryLines.Clear()
                $categoryBuffer.Add($line)
                $categoryBulletCount++
                $keptItemCount++
                if ($currentCategory) {
                    $categoryItemCounts[$currentCategory] = [int]$categoryItemCounts[$currentCategory] + 1
                }
            }
            else {
                if ($line -match '^<EM\d>.+?</EM\d>$') {
                    $pendingCategoryLines.Clear()
                }
                $pendingCategoryLines.Add($line)
            }
        }
    }

    Flush-SCQuestCategoryBuffer

    if ($keptItemCount -eq 0) {
        return $prefix.TrimEnd()
    }

    $summary = Format-SCQuestRewardSummaryLine -CategoryItemCounts $categoryItemCounts
    $body = if ([string]::IsNullOrWhiteSpace($summary)) {
        $header + '\n\n' + (($kept.ToArray()) -join '\n').TrimEnd()
    }
    else {
        $header + '\n' + $summary + '\n\n' + (($kept.ToArray()) -join '\n').TrimEnd()
    }

    return $prefix.TrimEnd() + '\n\n' + $body
}

function Get-SCQuestPossibleTitleKeys {
    param([string]$DescriptionKey)

    $keys = New-Object System.Collections.Generic.List[string]
    foreach ($pattern in @('_Desc_', '_desc_', '_DESC_')) {
        if ($DescriptionKey.Contains($pattern)) {
            $keys.Add($DescriptionKey.Replace($pattern, $pattern.Replace('Desc', 'Title').Replace('desc', 'title').Replace('DESC', 'TITLE')))
            $keys.Add($DescriptionKey.Replace($pattern, $pattern.Replace('Desc', 'name').Replace('desc', 'name').Replace('DESC', 'name')))
        }
    }

    if ($DescriptionKey -match '(?i)_Desc$') {
        $keys.Add(([regex]::Replace($DescriptionKey, '_Desc$', '_Title', 'IgnoreCase')))
        $keys.Add(([regex]::Replace($DescriptionKey, '_Desc$', '_name', 'IgnoreCase')))
    }
    if ($DescriptionKey -match '(?i)Description') {
        $keys.Add(([regex]::Replace($DescriptionKey, 'Description', 'Title', 'IgnoreCase')))
        $keys.Add(([regex]::Replace($DescriptionKey, 'Description', 'name', 'IgnoreCase')))
    }

    return @($keys.ToArray() | Sort-Object -Unique)
}

function Get-SCQuestNormalizedIniKey {
    param([string]$Key)

    return (([string]$Key).Trim() -replace ',.*$', '')
}

function Get-SCQuestTitleVisibilityPairKey {
    param(
        [string]$DescriptionKey,
        [string]$TitleKey
    )

    $normalizedDescriptionKey = Get-SCQuestNormalizedIniKey -Key $DescriptionKey
    $normalizedTitleKey = Get-SCQuestNormalizedIniKey -Key $TitleKey
    if ([string]::IsNullOrWhiteSpace($normalizedDescriptionKey) -or [string]::IsNullOrWhiteSpace($normalizedTitleKey)) {
        return ''
    }

    return "$normalizedTitleKey`n$normalizedDescriptionKey"
}

function Set-SCQuestTitleVisibilityPair {
    param(
        [hashtable]$PairMap,
        [string]$DescriptionKey,
        [string]$TitleKey,
        [bool]$HasVisibleRewardBlock
    )

    $normalizedDescriptionKey = Get-SCQuestNormalizedIniKey -Key $DescriptionKey
    $normalizedTitleKey = Get-SCQuestNormalizedIniKey -Key $TitleKey
    $pairKey = Get-SCQuestTitleVisibilityPairKey -DescriptionKey $normalizedDescriptionKey -TitleKey $normalizedTitleKey
    if ([string]::IsNullOrWhiteSpace($pairKey)) {
        return
    }

    if (-not $PairMap.ContainsKey($pairKey)) {
        $PairMap[$pairKey] = @{
            DescriptionKey = $normalizedDescriptionKey
            TitleKey = $normalizedTitleKey
            Visible = $false
        }
    }

    if ($HasVisibleRewardBlock) {
        $PairMap[$pairKey].Visible = $true
    }
}

function ConvertTo-SCQuestTitleVisibilityMap {
    param([hashtable]$PairMap)

    $visibilityMap = @{}
    foreach ($pair in @($PairMap.Values)) {
        Add-SCQuestTitleVisibility -VisibilityMap $visibilityMap -TitleKey ([string]$pair.TitleKey) -HasVisibleRewardBlock ([bool]$pair.Visible)
    }

    return [pscustomobject]@{ Map = $visibilityMap }
}

function Add-SCQuestTitleVisibility {
    param(
        [hashtable]$VisibilityMap,
        [string]$TitleKey,
        [bool]$HasVisibleRewardBlock
    )

    $normalizedTitleKey = Get-SCQuestNormalizedIniKey -Key $TitleKey
    if ([string]::IsNullOrWhiteSpace($normalizedTitleKey)) {
        return
    }

    if (-not $VisibilityMap.ContainsKey($normalizedTitleKey)) {
        $VisibilityMap[$normalizedTitleKey] = @{
            Total = 0
            Visible = 0
        }
    }

    $VisibilityMap[$normalizedTitleKey].Total++
    if ($HasVisibleRewardBlock) {
        $VisibilityMap[$normalizedTitleKey].Visible++
    }
}

function ConvertTo-SCQuestDescriptionTitleMap {
    param($TitleDescriptionMap)

    $descriptionTitleMap = @{}
    if ($null -eq $TitleDescriptionMap) {
        return [pscustomobject]@{ Map = $descriptionTitleMap }
    }

    foreach ($property in @($TitleDescriptionMap.PSObject.Properties)) {
        $titleKey = Get-SCQuestNormalizedIniKey -Key ([string]$property.Name)
        foreach ($descriptionKey in @($property.Value)) {
            $normalizedDescriptionKey = Get-SCQuestNormalizedIniKey -Key ([string]$descriptionKey)
            if ([string]::IsNullOrWhiteSpace($normalizedDescriptionKey)) {
                continue
            }

            if (-not $descriptionTitleMap.ContainsKey($normalizedDescriptionKey)) {
                $descriptionTitleMap[$normalizedDescriptionKey] = @{}
            }
            $descriptionTitleMap[$normalizedDescriptionKey][$titleKey] = $true
        }
    }

    return [pscustomobject]@{ Map = $descriptionTitleMap }
}

function ConvertTo-SCQuestTitleDescriptionMap {
    param($TitleDescriptionMap)

    $resultMap = @{}
    if ($null -eq $TitleDescriptionMap) {
        return [pscustomobject]@{ Map = $resultMap }
    }

    foreach ($property in @($TitleDescriptionMap.PSObject.Properties)) {
        $titleKey = Get-SCQuestNormalizedIniKey -Key ([string]$property.Name)
        if ([string]::IsNullOrWhiteSpace($titleKey)) {
            continue
        }

        if (-not $resultMap.ContainsKey($titleKey)) {
            $resultMap[$titleKey] = @{}
        }

        foreach ($descriptionKey in @($property.Value)) {
            $normalizedDescriptionKey = Get-SCQuestNormalizedIniKey -Key ([string]$descriptionKey)
            if (-not [string]::IsNullOrWhiteSpace($normalizedDescriptionKey)) {
                $resultMap[$titleKey][$normalizedDescriptionKey] = $true
            }
        }
    }

    return [pscustomobject]@{ Map = $resultMap }
}

function Get-SCQuestLinkedTitleKeys {
    param(
        [string]$DescriptionKey,
        [hashtable]$DescriptionTitleMap
    )

    $keys = @{}
    $normalizedDescriptionKey = Get-SCQuestNormalizedIniKey -Key $DescriptionKey
    if ($DescriptionTitleMap.ContainsKey($normalizedDescriptionKey)) {
        foreach ($titleKey in $DescriptionTitleMap[$normalizedDescriptionKey].Keys) {
            $keys[$titleKey] = $true
        }
    }

    foreach ($titleKey in Get-SCQuestPossibleTitleKeys -DescriptionKey $DescriptionKey) {
        $keys[(Get-SCQuestNormalizedIniKey -Key $titleKey)] = $true
    }

    foreach ($titleKey in Get-SCQuestPossibleTitleKeys -DescriptionKey $normalizedDescriptionKey) {
        $keys[(Get-SCQuestNormalizedIniKey -Key $titleKey)] = $true
    }

    return @($keys.Keys | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
}

function Get-SCQuestLinkedDescriptionKeys {
    param(
        [string]$TitleKey,
        [hashtable]$TitleDescriptionMap
    )

    $normalizedTitleKey = Get-SCQuestNormalizedIniKey -Key $TitleKey
    if (-not [string]::IsNullOrWhiteSpace($normalizedTitleKey) -and $TitleDescriptionMap.ContainsKey($normalizedTitleKey)) {
        return @($TitleDescriptionMap[$normalizedTitleKey].Keys | Sort-Object -Unique)
    }

    return @()
}

function Get-SCQuestPossibleDescriptionBaseKeys {
    param([string]$TitleKey)

    $normalizedTitleKey = Get-SCQuestNormalizedIniKey -Key $TitleKey
    $baseKeys = New-Object System.Collections.Generic.List[string]
    foreach ($pattern in @('_Title_', '_title_', '_TITLE_')) {
        if ($normalizedTitleKey.Contains($pattern)) {
            $baseKeys.Add($normalizedTitleKey.Replace($pattern, $pattern.Replace('Title', 'Desc').Replace('title', 'desc').Replace('TITLE', 'DESC')))
            $baseKeys.Add($normalizedTitleKey.Replace($pattern, $pattern.Replace('Title', 'desc').Replace('title', 'desc').Replace('TITLE', 'desc')))
        }
    }

    if ($normalizedTitleKey -match '(?i)_title(?:_\d+)?$') {
        $baseKeys.Add(([regex]::Replace($normalizedTitleKey, '_title(?:_\d+)?$', '_desc', 'IgnoreCase')))
    }
    if ($normalizedTitleKey -match '(?i)_name(?:_\d+)?$') {
        $baseKeys.Add(([regex]::Replace($normalizedTitleKey, '_name(?:_\d+)?$', '_desc', 'IgnoreCase')))
    }

    return @($baseKeys.ToArray() | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
}

function Get-SCQuestLinkedDescriptionKeysForTitle {
    param(
        [string]$TitleKey,
        [hashtable]$TitleDescriptionMap,
        [string[]]$SortedDescriptionKeys
    )

    $keys = @{}
    foreach ($descriptionKey in Get-SCQuestLinkedDescriptionKeys -TitleKey $TitleKey -TitleDescriptionMap $TitleDescriptionMap) {
        $keys[(Get-SCQuestNormalizedIniKey -Key $descriptionKey)] = $true
    }

    $baseKeys = @(Get-SCQuestPossibleDescriptionBaseKeys -TitleKey $TitleKey)
    if ($baseKeys.Count -gt 0) {
        foreach ($baseKey in $baseKeys) {
            foreach ($descriptionKey in Get-SCQuestDescriptionKeysByBase -BaseKey $baseKey -SortedDescriptionKeys $SortedDescriptionKeys) {
                $keys[$descriptionKey] = $true
            }
        }
    }

    return @($keys.Keys | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
}

function Get-SCQuestDescriptionKeysByBase {
    param(
        [string]$BaseKey,
        [string[]]$SortedDescriptionKeys
    )

    if ([string]::IsNullOrWhiteSpace($BaseKey) -or @($SortedDescriptionKeys).Count -eq 0) {
        return @()
    }

    $matches = New-Object System.Collections.Generic.List[string]
    $index = [System.Array]::BinarySearch(
        [string[]]$SortedDescriptionKeys,
        $BaseKey,
        [System.StringComparer]::OrdinalIgnoreCase
    )
    if ($index -lt 0) {
        $index = -$index - 1
    }

    for ($i = $index; $i -lt $SortedDescriptionKeys.Count; $i++) {
        $key = [string]$SortedDescriptionKeys[$i]
        if (-not $key.StartsWith($BaseKey, [System.StringComparison]::OrdinalIgnoreCase)) {
            break
        }

        $suffix = $key.Substring($BaseKey.Length)
        if ($suffix -eq '' -or $suffix.StartsWith('_', [System.StringComparison]::Ordinal)) {
            $matches.Add($key)
        }
    }

    return @($matches.ToArray())
}

function ConvertTo-SCQuestDescriptionKeyIndex {
    param([hashtable]$Values)

    $keys = @{}
    foreach ($key in @($Values.Keys)) {
        $normalizedKey = Get-SCQuestNormalizedIniKey -Key $key
        if ([string]::IsNullOrWhiteSpace($normalizedKey) -or -not ($normalizedKey -match '(?i)(^|_)(desc|description)(_|$)')) {
            continue
        }

        $keys[$normalizedKey] = $true
    }

    [string[]]$sortedKeys = @($keys.Keys)
    [System.Array]::Sort($sortedKeys, [System.StringComparer]::OrdinalIgnoreCase)

    return [pscustomobject]@{ Keys = $sortedKeys }
}

function ConvertTo-SCQuestNormalizedValueKeyMap {
    param([hashtable]$Values)

    $map = @{}
    foreach ($key in @($Values.Keys)) {
        $normalizedKey = Get-SCQuestNormalizedIniKey -Key $key
        if ([string]::IsNullOrWhiteSpace($normalizedKey)) {
            continue
        }

        if (-not $map.ContainsKey($normalizedKey)) {
            $map[$normalizedKey] = @{}
        }
        $map[$normalizedKey][[string]$key] = $true
    }

    return [pscustomobject]@{ Map = $map }
}

function Test-SCQuestAnyLinkedDescriptionHasRewardBlock {
    param(
        [string[]]$DescriptionKeys,
        [hashtable]$Values,
        [hashtable]$NormalizedValueKeys
    )

    foreach ($descriptionKey in @($DescriptionKeys)) {
        $normalizedDescriptionKey = Get-SCQuestNormalizedIniKey -Key $descriptionKey
        if ([string]::IsNullOrWhiteSpace($normalizedDescriptionKey) -or -not $NormalizedValueKeys.ContainsKey($normalizedDescriptionKey)) {
            continue
        }

        foreach ($rawKey in @($NormalizedValueKeys[$normalizedDescriptionKey].Keys)) {
            if ($Values.ContainsKey($rawKey) -and (Test-SCQuestHasRewardBlock -Value ([string]$Values[$rawKey]))) {
                return $true
            }
        }
    }

    return $false
}

function Test-SCQuestAllLinkedDescriptionsHaveRewardBlock {
    param(
        [string[]]$DescriptionKeys,
        [hashtable]$Values,
        [hashtable]$NormalizedValueKeys
    )

    $matched = 0
    foreach ($descriptionKey in @($DescriptionKeys)) {
        $normalizedDescriptionKey = Get-SCQuestNormalizedIniKey -Key $descriptionKey
        if ([string]::IsNullOrWhiteSpace($normalizedDescriptionKey) -or -not $NormalizedValueKeys.ContainsKey($normalizedDescriptionKey)) {
            continue
        }

        foreach ($rawKey in @($NormalizedValueKeys[$normalizedDescriptionKey].Keys)) {
            if (-not $Values.ContainsKey($rawKey)) {
                continue
            }

            $matched++
            if (-not (Test-SCQuestHasRewardBlock -Value ([string]$Values[$rawKey]))) {
                return $false
            }
        }
    }

    return ($matched -gt 0)
}

function Get-SCQuestLinkedDescriptionRewardBlockStats {
    param(
        [string[]]$DescriptionKeys,
        [hashtable]$Values,
        [hashtable]$NormalizedValueKeys
    )

    $matched = 0
    $visible = 0
    foreach ($descriptionKey in @($DescriptionKeys)) {
        $normalizedDescriptionKey = Get-SCQuestNormalizedIniKey -Key $descriptionKey
        if ([string]::IsNullOrWhiteSpace($normalizedDescriptionKey) -or -not $NormalizedValueKeys.ContainsKey($normalizedDescriptionKey)) {
            continue
        }

        foreach ($rawKey in @($NormalizedValueKeys[$normalizedDescriptionKey].Keys)) {
            if (-not $Values.ContainsKey($rawKey)) {
                continue
            }

            $matched++
            if (Test-SCQuestHasRewardBlock -Value ([string]$Values[$rawKey])) {
                $visible++
            }
        }
    }

    return [pscustomobject]@{
        Matched = $matched
        Visible = $visible
        AnyVisible = ($visible -gt 0)
        AllVisible = ($matched -gt 0 -and $visible -eq $matched)
    }
}

function Test-SCQuestHasBlueprintTitleMarker {
    param([AllowEmptyString()][string]$Value)

    return ([string]$Value -match '(?:^|\s)(?:<EM\d>)?\[Ч\](?:</EM\d>)?(?:\s|$)')
}

function Test-SCQuestHasMixedBlueprintTitleMarker {
    param([AllowEmptyString()][string]$Value)

    return ([string]$Value -match '(?:^|\s)(?:<EM\d>)?\[Ч\?\](?:</EM\d>)?(?:\s|$)')
}

function Test-SCQuestHasAnyBlueprintTitleMarker {
    param([AllowEmptyString()][string]$Value)

    return ((Test-SCQuestHasBlueprintTitleMarker -Value $Value) -or (Test-SCQuestHasMixedBlueprintTitleMarker -Value $Value))
}

function Get-SCQuestBlueprintTitleCandidateKeys {
    param(
        [hashtable]$Values,
        [hashtable]$TitleDescriptionMap,
        [hashtable]$TitleVisibility
    )

    $keys = @{}
    foreach ($key in @($TitleDescriptionMap.Keys)) {
        $normalizedKey = Get-SCQuestNormalizedIniKey -Key $key
        if (-not [string]::IsNullOrWhiteSpace($normalizedKey)) {
            $keys[$normalizedKey] = $true
        }
    }

    foreach ($key in @($TitleVisibility.Keys)) {
        $normalizedKey = Get-SCQuestNormalizedIniKey -Key $key
        if (-not [string]::IsNullOrWhiteSpace($normalizedKey)) {
            $keys[$normalizedKey] = $true
        }
    }

    foreach ($key in @($Values.Keys)) {
        $value = [string]$Values[$key]
        if ((Test-SCQuestLooksLikeTitleKey -Key $key) -and (Test-SCQuestHasAnyBlueprintTitleMarker -Value $value)) {
            $normalizedKey = Get-SCQuestNormalizedIniKey -Key $key
            if (-not [string]::IsNullOrWhiteSpace($normalizedKey)) {
                $keys[$normalizedKey] = $true
            }
        }
    }

    return @($keys.Keys | Sort-Object -Unique)
}

function Update-SCQuestBlueprintTitleMarkerVisibility {
    param(
        [hashtable]$Values,
        [hashtable]$TitleDescriptionMap,
        [hashtable]$TitleVisibility
    )

    $normalizedValueKeys = (ConvertTo-SCQuestNormalizedValueKeyMap -Values $Values).Map
    $descriptionKeyIndex = (ConvertTo-SCQuestDescriptionKeyIndex -Values $Values).Keys
    $candidateTitleKeys = @(Get-SCQuestBlueprintTitleCandidateKeys -Values $Values -TitleDescriptionMap $TitleDescriptionMap -TitleVisibility $TitleVisibility)
    $stats = @{
        Added = 0
        Removed = 0
        Kept = 0
        Mixed = 0
    }

    foreach ($normalizedKey in $candidateTitleKeys) {
        if (-not $normalizedValueKeys.ContainsKey($normalizedKey)) {
            continue
        }

        foreach ($key in @($normalizedValueKeys[$normalizedKey].Keys)) {
            if (-not $Values.ContainsKey($key) -or -not (Test-SCQuestLooksLikeTitleKey -Key $key)) {
                continue
            }

            $value = [string]$Values[$key]
            $markerState = 'none'
            $hasExactBlueprintMarker = Test-SCQuestHasBlueprintTitleMarker -Value $value
            $hasMixedBlueprintMarker = Test-SCQuestHasMixedBlueprintTitleMarker -Value $value
            $hasAnyBlueprintMarker = $hasExactBlueprintMarker -or $hasMixedBlueprintMarker
            if ($TitleVisibility.ContainsKey($normalizedKey)) {
                if ([int]$TitleVisibility[$normalizedKey].Total -gt 0 -and [int]$TitleVisibility[$normalizedKey].Visible -eq [int]$TitleVisibility[$normalizedKey].Total) {
                    $markerState = 'exact'
                }
            }

            $linkedDescriptionKeys = @(Get-SCQuestLinkedDescriptionKeysForTitle -TitleKey $key -TitleDescriptionMap $TitleDescriptionMap -SortedDescriptionKeys $descriptionKeyIndex)
            if ($linkedDescriptionKeys.Count -gt 0) {
                $rewardStats = Get-SCQuestLinkedDescriptionRewardBlockStats -DescriptionKeys $linkedDescriptionKeys -Values $Values -NormalizedValueKeys $normalizedValueKeys
                if ([bool]$rewardStats.AllVisible) {
                    $markerState = 'exact'
                }
                elseif ([bool]$rewardStats.AnyVisible) {
                    $markerState = 'mixed'
                }
                else {
                    $markerState = 'none'
                }
            }

            if ($markerState -eq 'exact' -and (-not $hasExactBlueprintMarker -or $hasMixedBlueprintMarker)) {
                $Values[$key] = Add-SCQuestBlueprintTitleMarker -Value $value
                $stats.Added++
            }
            elseif ($markerState -eq 'mixed' -and (-not $hasMixedBlueprintMarker -or $hasExactBlueprintMarker)) {
                $Values[$key] = Add-SCQuestMixedBlueprintTitleMarker -Value $value
                $stats.Mixed++
            }
            elseif ($markerState -eq 'none' -and $hasAnyBlueprintMarker) {
                $Values[$key] = Remove-SCQuestBlueprintTitleMarker -Value $value
                $stats.Removed++
            }
            elseif ($markerState -eq 'exact' -and $hasExactBlueprintMarker) {
                $stats.Kept++
            }
            elseif ($markerState -eq 'mixed' -and $hasMixedBlueprintMarker) {
                $stats.Mixed++
            }
        }
    }

    return [pscustomobject]$stats
}

function Test-SCQuestLooksLikeTitleKey {
    param([string]$Key)

    return ($Key -match '(?i)(^|_)(title|name)(_|,|$)')
}

function Format-SCQuestRewardSummaryLine {
    param([System.Collections.Specialized.OrderedDictionary]$CategoryItemCounts)

    if ($null -eq $CategoryItemCounts -or $CategoryItemCounts.Count -eq 0) {
        return ''
    }

    $total = 0
    $parts = @()
    foreach ($key in $CategoryItemCounts.Keys) {
        $count = [int]$CategoryItemCounts[$key]
        if ($count -le 0) {
            continue
        }

        $total += $count
        $parts += ("${key}: $count")
    }

    if ($total -le 0) {
        return ''
    }

    return 'Всего: ' + $total + ' | ' + ($parts -join ' | ')
}

function Remove-SCQuestBlueprintTitleMarker {
    param(
        [Parameter(Mandatory = $true)][string]$Value
    )

    $updated = $Value
    do {
        $before = $updated
        $updated = [regex]::Replace($updated, '^\s*<EM\d>\[Ч\??\]</EM\d>\s*', '')
        $updated = [regex]::Replace($updated, '^\s*\[Ч\??\]\s*', '')
        $updated = [regex]::Replace($updated, '^((?:(?:<EM\d>)?\[(?!Ч\??\])[^]]+\](?:</EM\d>)?\s*)*)(?:<EM\d>)?\[Ч\??\](?:</EM\d>)?\s*', '$1')
    }
    while ($updated -ne $before)

    return $updated
}

function Add-SCQuestBlueprintTitleMarker {
    param(
        [AllowEmptyString()][string]$Value
    )

    return Add-SCQuestBlueprintTitleMarkerCore -Value $Value -Marker '[Ч]'
}

function Add-SCQuestMixedBlueprintTitleMarker {
    param(
        [AllowEmptyString()][string]$Value
    )

    return Add-SCQuestBlueprintTitleMarkerCore -Value $Value -Marker '[Ч?]'
}

function Add-SCQuestBlueprintTitleMarkerCore {
    param(
        [AllowEmptyString()][string]$Value,
        [Parameter(Mandatory = $true)][string]$Marker
    )

    $cleanValue = Remove-SCQuestBlueprintTitleMarker -Value ([string]$Value)

    $match = [regex]::Match(
        [string]$cleanValue,
        '^(?<prefix>\s*(?:(?:<EM[1-5]>)?\[(?!Ч\??\])[^]]+\](?:</EM[1-5]>)?\s*)*)(?<rest>.*)$',
        [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if (-not $match.Success) {
        return ($Marker + ' ' + [string]$cleanValue).TrimEnd()
    }

    $prefix = $match.Groups['prefix'].Value
    $rest = $match.Groups['rest'].Value
    if ([string]::IsNullOrWhiteSpace($rest)) {
        return ($prefix + $Marker).TrimEnd()
    }

    return $prefix + $Marker + ' ' + $rest
}
