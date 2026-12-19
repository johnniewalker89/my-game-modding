param(
    [string]$Version = '2.1.17',
    [ValidateSet('Full', 'CurrentRelease')]
    [string]$ValidationProfile = 'CurrentRelease',
    [ValidatePattern('^\d+\.\d+\.\d+-(live|ptu)\.\d+$')]
    [string]$ReleaseCacheBuild = '5.0.0-live.13468618',
    [string]$ReleaseRuScTag = '5.0.0-v145',
    [string]$StarterFileName = 'global.ini.20261219-5.0.0-v145-2.1.17.starter-clean.bak',
    [int]$ExpectedBlueprintCount = 1721,
    [string]$WarmupGamePath,
    [switch]$RequireFreshWiki = $true
)

$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectDir = Split-Path -Parent $ScriptDir
$DistDir = Join-Path $ProjectDir 'dist'
$ZipPath = Join-Path $DistDir "SC_Mod_Launcher_$Version.zip"
$StageRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("sc-mod-launcher-release-" + [guid]::NewGuid().ToString('N'))
$PackageRoot = Join-Path $StageRoot 'SC_Mod_Launcher'
$SeedSnapshotRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("sc-mod-launcher-release-seeds-" + [guid]::NewGuid().ToString('N'))
if (-not $WarmupGamePath) {
    $WarmupGamePath = Join-Path $StageRoot 'warmup-fixture'
    New-Item -ItemType Directory -Path $WarmupGamePath -Force | Out-Null
    $patch = ($ReleaseCacheBuild -split '-')[0]
    [System.IO.File]::WriteAllText((Join-Path $WarmupGamePath 'build_manifest.id'), '{"Data":{"Branch":"sc-alpha-' + $patch + '"}}')
}

$packageItems = @(
    'SC_Mod_Launcher.ps1',
    'SC_Mod_Launcher.exe',
    'LICENSE',
    'LICENSE-SCOPE.md',
    'BRANDING.md',
    'THIRD_PARTY_NOTICES.md',
    'SOURCE.md',
    'README.md',
    'RELEASES.md',
    'docs',
    'shared',
    'modules',
    'tools\Install-ScModLauncherUpdate.ps1',
    'ui',
    'app'
)

$releaseSeedItems = @(
    "backups\$StarterFileName",
    "backups\$StarterFileName.meta.json",
    "modules\scmdb\cache\scmdb-$ReleaseCacheBuild.json",
    "modules\scmdb\cache\scmdb-$ReleaseCacheBuild.json.meta.json",
    "modules\scmdb\cache\crafting-catalog-$ReleaseCacheBuild.json",
    'modules\scmdb\cache\active-build.json',
    "modules\mining\cache\craft-family-index-$ReleaseCacheBuild.json",
    "modules\mining\cache\mining-data-$ReleaseCacheBuild.json",
    "modules\mining\cache\refinery-yields-$ReleaseCacheBuild.json",
    "modules\mining\cache\raw-ore-buy-prices-$ReleaseCacheBuild.json",
    "modules\mining\cache\wiki-item-passports-$ReleaseCacheBuild.json"
)

$managedPaths = @('.')
$preservePaths = @(
    'backups',
    'backups/**',
    'config',
    'config/**',
    'updates/backups',
    'updates/backups/**'
)

function Copy-PackageItem {
    param(
        [Parameter(Mandatory = $true)][string]$RelativePath
    )

    $source = Join-Path $ProjectDir $RelativePath
    $destination = Join-Path $PackageRoot $RelativePath

    if (-not (Test-Path -LiteralPath $source)) {
        throw "Package item not found: $RelativePath"
    }

    if (Test-Path -LiteralPath $source -PathType Container) {
        New-Item -ItemType Directory -Force -Path $destination | Out-Null
        $robocopyArgs = @(
            $source,
            $destination,
            '/MIR',
            '/XD',
            'backups',
            'cache',
            'reports',
            'dist',
            'updates',
            'bin',
            'obj',
            'asset-backups',
            'hologram-work',
            '/XF',
            '*.pdb',
            '/NJH',
            '/NJS',
            '/NP'
        )
        robocopy @robocopyArgs | Out-Host
        if ($LASTEXITCODE -gt 7) {
            throw "robocopy failed while staging $RelativePath with exit code $LASTEXITCODE"
        }
        return
    }

    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
    Copy-Item -LiteralPath $source -Destination $destination -Force
}

function Copy-ReleaseSeedItem {
    param(
        [Parameter(Mandatory = $true)][string]$RelativePath
    )

    $source = Join-Path $ProjectDir $RelativePath
    $destination = Join-Path $PackageRoot $RelativePath

    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
        throw "Release seed item not found: $RelativePath"
    }

    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
    Copy-Item -LiteralPath $source -Destination $destination -Force
}

function Save-ReleaseSeedSnapshot {
    foreach ($item in $releaseSeedItems) {
        $source = Join-Path $ProjectDir $item
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
            throw "Release seed item not found: $item"
        }

        $destination = Join-Path $SeedSnapshotRoot $item
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
        Copy-Item -LiteralPath $source -Destination $destination -Force
    }
}

function Restore-ReleaseSeedSnapshot {
    foreach ($item in $releaseSeedItems) {
        $source = Join-Path $SeedSnapshotRoot $item
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
            throw "Release seed snapshot missing: $item"
        }

        $destination = Join-Path $ProjectDir $item
        Copy-Item -LiteralPath $source -Destination $destination -Force
    }
}

function ConvertTo-PackageRelativePath {
    param([Parameter(Mandatory = $true)][string]$Path)

    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $root = [System.IO.Path]::GetFullPath($PackageRoot).TrimEnd('\') + '\'
    if (-not $fullPath.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Path is outside package stage: $fullPath"
    }

    return $fullPath.Substring($root.Length).Replace('\', '/')
}

function Assert-ReleasePackageContents {
    $seedPaths = @($releaseSeedItems | ForEach-Object { $_.Replace('\', '/') })
    foreach ($file in @(Get-ChildItem -LiteralPath $PackageRoot -File -Recurse)) {
        $relative = ConvertTo-PackageRelativePath -Path $file.FullName
        if ($relative -match '(^|/)(reports|dist|config|updates|src|bin|obj|asset-backups|hologram-work)(/|$)' -or $relative -like '*.pdb') {
            throw "Development or user file entered the release: $relative"
        }
        if ($relative -match '(^|/)(cache|backups)/' -and $relative -notin $seedPaths) {
            throw "Unlisted backup or cache entered the release: $relative"
        }
    }
    $activeFile = Join-Path $PackageRoot 'modules\scmdb\cache\active-build.json'
    $active = Get-Content -LiteralPath $activeFile -Encoding UTF8 -Raw | ConvertFrom-Json
    if ($active.cacheKey -ne $ReleaseCacheBuild) { throw 'Packaged active build does not match the warmed build.' }
    $starter = Join-Path $PackageRoot $releaseSeedItems[0]
    $metadata = Get-Content -LiteralPath ($starter + '.meta.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($metadata.kind -ne 'clean' -or $metadata.localization.tagName -ne $ReleaseRuScTag -or
        $metadata.baseline.launcherVersion -ne $Version -or
        $metadata.localization.globalIniSha256 -ne $metadata.sha256 -or
        (Get-FileHash -LiteralPath $starter -Algorithm SHA256).Hash -ne $metadata.sha256) {
        throw 'Release starter is not the verified clean RuSC backup for this launcher version.'
    }
}

function Update-ReleaseCacheSeeds {
    $refreshStartedUtc = [DateTime]::UtcNow
    $windowsPowerShell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $warmupTarget = if ($WarmupGamePath) { $WarmupGamePath } else { $ProjectDir }
    $warmupOutput = @(& $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $ProjectDir 'SC_Mod_Launcher.ps1') -LivePath $warmupTarget -WarmCache 2>&1 | ForEach-Object { [string]$_ })
    $warmupExitCode = $LASTEXITCODE
    $warmupOutput | Out-Host
    $fallbackLines = @($warmupOutput | Where-Object { $_ -match '(?i)\bFALLBACK\b' })
    $unexpectedFallback = @($fallbackLines | Where-Object { $_ -notmatch '^(Source Wiki item passports: FALLBACK;|Cache mining item passports: FALLBACK;)' })
    if ($warmupExitCode -ne 0 -or $unexpectedFallback.Count -gt 0 -or ($RequireFreshWiki -and $fallbackLines.Count -gt 0)) {
        throw 'Release requires a fresh successful cache warmup from every required source.'
    }
    $passportItems = @($releaseSeedItems | Where-Object { $_ -like 'modules\mining\cache\wiki-item-passports-*.json' })
    if ($passportItems.Count -ne 1) { throw 'Release must contain exactly one Wiki passport seed.' }
    $passport = Get-Content -LiteralPath (Join-Path $ProjectDir $passportItems[0]) -Encoding UTF8 -Raw | ConvertFrom-Json
    $requestedVersion = $ReleaseCacheBuild -replace '-live\.', '-LIVE.' -replace '-ptu\.', '-PTU.'
    if ($passport.schemaVersion -ne 3 -or $passport.cacheKey -ne $ReleaseCacheBuild -or $passport.requestedGameVersion -ne $requestedVersion -or
        $passport.source -ne 'Star Citizen Wiki' -or -not ($passport.records -is [System.Array]) -or @($passport.records).Count -lt 1) {
        throw 'Release Wiki cache identity or records are invalid.'
    }
    if ($fallbackLines.Count -gt 0) {
        if (@($fallbackLines | Where-Object { $_ -match '^Source Wiki item passports: FALLBACK;' }).Count -ne 1 -or
            @($fallbackLines | Where-Object { $_ -match '^Cache mining item passports: FALLBACK;' }).Count -ne 1 -or
            $passport.versionMatch -ne 'offline-fallback' -or
            [string]::IsNullOrWhiteSpace([string]$passport.fallbackFromCacheKey) -or
            [string]$passport.gameVersion -notmatch '^\d+\.\d+\.\d+-LIVE\.\d+$' -or
            [string]::IsNullOrWhiteSpace([string]$passport.createdAt) -or
            [DateTimeOffset]::Parse([string]$passport.fallbackCopiedAt).UtcDateTime -lt $refreshStartedUtc.AddSeconds(-2)) {
            throw 'Release Wiki fallback metadata does not prove a newly copied verified source cache.'
        }
        Write-Host "Release Wiki fallback accepted: $($passport.gameVersion) for $requestedVersion; source timestamp: $($passport.createdAt)"
    }
    elseif ($passport.versionMatch -notin @('exact', 'compatible') -or
        [string]$passport.gameVersion -notmatch '^(\d+\.\d+\.\d+)-(LIVE|PTU)\.\d+$' -or
        [version]($passport.gameVersion -split '-')[0] -gt [version]($ReleaseCacheBuild -split '-')[0] -or
        ($passport.versionMatch -eq 'exact' -and $passport.gameVersion -ne $requestedVersion)) {
        throw 'Release Wiki cache declares an unreported fallback or incompatible build.'
    }
    foreach ($item in @($releaseSeedItems | Where-Object { $_ -like 'modules\*\cache\*' })) {
        $seed = Get-Item -LiteralPath (Join-Path $ProjectDir $item) -ErrorAction Stop
        if ($seed.Length -eq 0 -or $seed.LastWriteTimeUtc -lt $refreshStartedUtc.AddSeconds(-2)) {
            throw "Release cache was not refreshed in this run: $item"
        }
    }
}

try {
    & (Join-Path $ScriptDir 'Test-ReleaseCacheFreshness.ps1') | Out-Host
    Update-ReleaseCacheSeeds
    Save-ReleaseSeedSnapshot
    & (Join-Path $ScriptDir 'Test-LoreToggle.ps1') | Out-Host
    # CurrentRelease reuses the saved historical regressions and verifies the
    # changed release contract, fresh data, actual UI and extracted installer.
    if ($ValidationProfile -eq 'Full') {
    & (Join-Path $ScriptDir 'Test-Sc4103.ps1') | Out-Host
    & (Join-Path $ScriptDir 'Test-GameMenuVersion.ps1') | Out-Host
    & (Join-Path $ScriptDir 'Test-CraftingCatalog.ps1') | Out-Host
    & (Join-Path $ScriptDir 'Test-UnnamedCraftRecipes.ps1') | Out-Host
    & (Join-Path $ScriptDir 'Test-CatalogPresentation.ps1') | Out-Host
    & (Join-Path $ScriptDir 'Test-Scaffold.ps1') | Out-Host
    & (Join-Path $ScriptDir 'Test-Sc4102.ps1') | Out-Host
    & (Join-Path $ScriptDir 'Test-PlanetRingSections.ps1') -WorkRoot (Join-Path $StageRoot 'ring-regression') | Out-Host
    & (Join-Path $ScriptDir 'Test-UpdateTransport.ps1') | Out-Host
    }
    & (Join-Path $ScriptDir 'Build-WpfLauncher.ps1') | Out-Host
    & (Join-Path $ScriptDir 'Test-WpfLauncher.ps1') | Out-Host
    Restore-ReleaseSeedSnapshot

    if (Test-Path -LiteralPath $StageRoot) {
        Remove-Item -LiteralPath $StageRoot -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $StageRoot | Out-Null

    foreach ($item in $packageItems) {
        Copy-PackageItem -RelativePath $item
    }

    foreach ($item in $releaseSeedItems) {
        Copy-ReleaseSeedItem -RelativePath $item
    }

    Assert-ReleasePackageContents

    $files = @(
        Get-ChildItem -LiteralPath $PackageRoot -File -Recurse |
            Sort-Object FullName |
            ForEach-Object {
                [pscustomobject]@{
                    path = ConvertTo-PackageRelativePath -Path $_.FullName
                    size = $_.Length
                    sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
                }
            }
    )

    $manifest = [ordered]@{
        schemaVersion = 1
        product = 'SC_Mod_Launcher'
        version = $Version
        createdAtUtc = (Get-Date).ToUniversalTime().ToString('o')
        managedPaths = $managedPaths
        preservePaths = $preservePaths
        files = $files
    }

    $manifestPath = Join-Path $PackageRoot 'update-manifest.json'
    $manifestJson = $manifest | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($manifestPath, $manifestJson, [System.Text.UTF8Encoding]::new($false))

    if (-not (Test-Path -LiteralPath $DistDir -PathType Container)) {
        New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
    }

    if (Test-Path -LiteralPath $ZipPath -PathType Leaf) {
        Remove-Item -LiteralPath $ZipPath -Force
    }

    $stageItems = Get-ChildItem -LiteralPath $StageRoot -Force
    Compress-Archive -LiteralPath $stageItems.FullName -DestinationPath $ZipPath -Force
    $hash = (Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256).Hash

    & (Join-Path $ScriptDir 'Test-UpdateInstaller.ps1') -PackagePath $ZipPath -ReleaseCacheBuild $ReleaseCacheBuild `
        -ReleaseRuScTag $ReleaseRuScTag -StarterFileName $StarterFileName -ExpectedVersion $Version -ExpectedBlueprintCount $ExpectedBlueprintCount | Out-Host

    Write-Host "Built: $ZipPath"
    Write-Host "Version: $Version"
    Write-Host "Files: $(@($files).Count)"
    Write-Host "SHA-256: $hash"
}
finally {
    if (Test-Path -LiteralPath $StageRoot) {
        Remove-Item -LiteralPath $StageRoot -Recurse -Force
    }
    if (Test-Path -LiteralPath $SeedSnapshotRoot) {
        Remove-Item -LiteralPath $SeedSnapshotRoot -Recurse -Force
    }
}
