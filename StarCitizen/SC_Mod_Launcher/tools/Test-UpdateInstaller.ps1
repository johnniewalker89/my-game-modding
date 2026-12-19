param(
    [Parameter(Mandatory = $true)][string]$PackagePath,
    [string]$ReleaseCacheBuild = '5.0.0-live.13468618',
    [string]$ReleaseRuScTag = '5.0.0-v145',
    [string]$StarterFileName = 'global.ini.20261219-5.0.0-v145-2.1.17.starter-clean.bak',
    [string]$ExpectedVersion = '2.1.17',
    [int]$ExpectedBlueprintCount = 1721
)

$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$Installer = Join-Path $ScriptDir 'Install-ScModLauncherUpdate.ps1'
$requestedGameVersion = $ReleaseCacheBuild -replace '-live\.', '-LIVE.' -replace '-ptu\.', '-PTU.'

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )

    if (-not $Condition) {
        throw "ASSERT FAILED: $Message"
    }
}

$package = [System.IO.Path]::GetFullPath($PackagePath)
Assert-True (Test-Path -LiteralPath $package -PathType Leaf) "Package should exist: $package"

$hash = (Get-FileHash -LiteralPath $package -Algorithm SHA256).Hash
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("sc-update-installer-test-" + [guid]::NewGuid().ToString('N'))
$target = Join-Path $tempRoot 'SC_Mod_Launcher'

try {
    New-Item -ItemType Directory -Force -Path $target | Out-Null
    $seedExtract = Join-Path $tempRoot 'seed-package'
    New-Item -ItemType Directory -Force -Path $seedExtract | Out-Null
    Expand-Archive -LiteralPath $package -DestinationPath $seedExtract -Force
    $seedRoot = if (Test-Path -LiteralPath (Join-Path $seedExtract 'SC_Mod_Launcher\update-manifest.json') -PathType Leaf) {
        Join-Path $seedExtract 'SC_Mod_Launcher'
    }
    else {
        $seedExtract
    }
    Get-ChildItem -LiteralPath $seedRoot -Force | Copy-Item -Destination $target -Recurse -Force

    $directories = @(
        'backups',
        'config',
        'modules\mining\cache',
        'modules\quest\engine\cache',
        'updates\backups\launcher-before-update-old',
        'updates\downloads',
        'dist',
        'src\SCModLauncher\bin',
        'modules\removed_module\cache'
    )
    foreach ($relative in $directories) {
        New-Item -ItemType Directory -Force -Path (Join-Path $target $relative) | Out-Null
    }

    Set-Content -LiteralPath (Join-Path $target 'backups\global.ini.keep.bak') -Value 'backup' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'config\launcher-state.json') -Value '{"width":1190,"height":760,"livePath":"C:\\Games\\StarCitizen\\LIVE"}' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'modules\mining\cache\wiki.keep.json') -Value 'mining-cache' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'modules\quest\engine\cache\wiki-items-cache.json') -Value 'quest-cache' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'modules\quest\engine\cache\wiki-items-cache.old.json') -Value 'old-quest-cache' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'updates\backups\launcher-before-update-old\keep.txt') -Value 'update-backup' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'updates\downloads\old.zip') -Value 'download' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'dist\old.zip') -Value 'dist' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'src\SCModLauncher\bin\old.dll') -Value 'bin' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'tools\Build-ReleaseZip.ps1') -Value 'dev-build-tool' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'tools\Test-Scaffold.ps1') -Value 'dev-test-tool' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'app\SCModLauncher.pdb') -Value 'debug-symbols' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'SC_Mod_Launcher.bat') -Value 'old launcher bat' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'SC_Mod_Launcher_WPF.bat') -Value 'old launcher' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $target 'modules\removed_module\cache\old.json') -Value 'old-cache' -Encoding UTF8

    & $Installer -PackagePath $package -TargetRoot $target -ExpectedSha256 $hash

    Assert-True (Test-Path -LiteralPath (Join-Path $target 'app\SCModLauncher.exe') -PathType Leaf) 'Updated app should exist.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'SC_Mod_Launcher.exe') -PathType Leaf) 'Root launcher should exist.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'tools\Install-ScModLauncherUpdate.ps1') -PathType Leaf) 'Update helper should exist.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'update-manifest.json') -PathType Leaf) 'Installed manifest should exist.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'LICENSE') -PathType Leaf) 'GPL license should be installed.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'LICENSE-SCOPE.md') -PathType Leaf) 'License scope notice should be installed.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'BRANDING.md') -PathType Leaf) 'Branding notice should be installed.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'THIRD_PARTY_NOTICES.md') -PathType Leaf) 'Third-party notice should be installed.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'SOURCE.md') -PathType Leaf) 'Corresponding source notice should be installed.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'backups\global.ini.keep.bak') -PathType Leaf) 'User backups should be preserved.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'config\launcher-state.json') -PathType Leaf) 'Launcher local state should be preserved.'
    $starter = Join-Path $target "backups\$StarterFileName"
    Assert-True (Test-Path -LiteralPath $starter -PathType Leaf) 'Starter clean backup should be installed.'
    Assert-True (Test-Path -LiteralPath ($starter + '.meta.json') -PathType Leaf) 'Starter clean backup metadata should be installed.'
    $starterMeta = Get-Content -LiteralPath ($starter + '.meta.json') -Encoding UTF8 -Raw | ConvertFrom-Json
    Assert-True ((Get-FileHash -LiteralPath $starter -Algorithm SHA256).Hash -eq $starterMeta.sha256 -and $starterMeta.localization.globalIniSha256 -eq $starterMeta.sha256 -and $starterMeta.kind -eq 'clean' -and $starterMeta.localization.tagName -eq $ReleaseRuScTag -and $starterMeta.baseline.launcherVersion -eq $ExpectedVersion) 'Starter backup is verified against the expected RuSC and launcher baseline.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'modules\mining\cache\wiki.keep.json') -PathType Leaf)) 'Old mining cache should be replaced by release cache.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target "modules\scmdb\cache\crafting-catalog-$ReleaseCacheBuild.json") -PathType Leaf) 'Seed mining blueprints cache should be installed.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target "modules\mining\cache\craft-family-index-$ReleaseCacheBuild.json") -PathType Leaf) 'Seed mining recipe family cache should be installed.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target "modules\mining\cache\mining-data-$ReleaseCacheBuild.json") -PathType Leaf) 'Seed mining data cache should be installed.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target "modules\mining\cache\refinery-yields-$ReleaseCacheBuild.json") -PathType Leaf) 'Seed refinery cache should be installed.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target "modules\mining\cache\raw-ore-buy-prices-$ReleaseCacheBuild.json") -PathType Leaf) 'Seed raw ore buy cache should be installed.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target "modules\mining\cache\wiki-item-passports-$ReleaseCacheBuild.json") -PathType Leaf) 'Seed item passport cache should be installed.'
    $passport = Get-Content -LiteralPath (Join-Path $target "modules\mining\cache\wiki-item-passports-$ReleaseCacheBuild.json") -Encoding UTF8 -Raw | ConvertFrom-Json
    Assert-True ($passport.cacheKey -eq $ReleaseCacheBuild -and $passport.requestedGameVersion -eq $requestedGameVersion -and @($passport.records).Count -gt 0 -and ($passport.versionMatch -in @('exact','compatible','offline-fallback'))) 'Package installs complete Wiki passports with explicit requested/actual build metadata.'
    if ($passport.versionMatch -eq 'offline-fallback') {
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$passport.fallbackFromCacheKey) -and -not [string]::IsNullOrWhiteSpace([string]$passport.createdAt)) 'Wiki fallback retains its original source identity and age.'
    }
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'modules\quest\engine\cache\wiki-items-cache.old.json') -PathType Leaf)) 'Old quest cache leftovers should be removed.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'modules\quest\engine\cache\wiki-items-cache.json') -PathType Leaf)) 'Obsolete Wiki enrichment cache is replaced by the shared SCMDB catalog.'
    $active = Get-Content -LiteralPath (Join-Path $target 'modules\scmdb\cache\active-build.json') -Encoding UTF8 -Raw | ConvertFrom-Json
    Assert-True ($active.cacheKey -eq $ReleaseCacheBuild) 'Installed active build should point to the release cache.'
    $crafting = Get-Content -LiteralPath (Join-Path $target "modules\scmdb\cache\crafting-catalog-$ReleaseCacheBuild.json") -Encoding UTF8 -Raw | ConvertFrom-Json
    Assert-True ($crafting.cacheKey -eq $ReleaseCacheBuild -and $crafting.source -eq 'SCMDB' -and @($crafting.blueprintData.blueprints).Count -eq $ExpectedBlueprintCount) 'Installed crafting catalog has the expected source, build and complete recipes.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'updates\backups\launcher-before-update-old\keep.txt') -PathType Leaf) 'Update backups should be preserved.'
    Assert-True ((Get-ChildItem -LiteralPath (Join-Path $target 'updates\backups') -Directory | Measure-Object).Count -ge 2) 'Installer should create a before-update backup.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'SC_Mod_Launcher.bat'))) 'Old root launcher bat should be removed.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'SC_Mod_Launcher_WPF.bat'))) 'Old launcher bat should be removed.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'dist'))) 'Old dist folder should be removed.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'src\SCModLauncher\bin'))) 'Old build bin folder should be removed.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'updates\downloads'))) 'Downloaded update packages should be cleaned after install.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'modules\removed_module'))) 'Removed module leftovers should be deleted.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'tools\Build-ReleaseZip.ps1'))) 'Dev build tool should not remain in player install.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'tools\Test-Scaffold.ps1'))) 'Dev test tool should not remain in player install.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $target 'app\SCModLauncher.pdb'))) 'Debug symbols should not remain in player install.'

    Write-Host 'SC_Mod_Launcher update installer test passed.'
}
finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force
    }
}
