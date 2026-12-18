<#
.SYNOPSIS
    Packages DFive Client (or DFive FXServer) Release runtime into dist/, creates a .zip archive,
    and generates manifest.json with version + SHA-256 hashes for Launcher_DFive integrity check & auto-update.
#>
[CmdletBinding()]
param(
    [ValidateSet('client', 'server')]
    [string]$Target = 'client',

    [string]$Version = '',

    [string]$SourceDir = '',

    [string]$OutputRoot = 'dist',

    [string]$DownloadBaseUrl = ''
)

$ErrorActionPreference = 'Stop'

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Push-Location $RepoRoot

try {
    $GitSha = (git rev-parse --short HEAD 2>$null)
    if (-not $GitSha) { $GitSha = 'unknown' }

    if (-not $Version) {
        $DateTag = (Get-Date).ToUniversalTime().ToString('yyyy.MM.dd')
        $Version = "$DateTag-$GitSha"
    }

    if ($Target -eq 'client') {
        if (-not $SourceDir) { $SourceDir = Join-Path $RepoRoot 'code\bin\five\release' }
        $PackageName = 'DFiveClient'
        $ManifestFileName = 'manifest.json'
    } else {
        if (-not $SourceDir) { $SourceDir = Join-Path $RepoRoot 'code\bin\server\windows\release' }
        $PackageName = 'DFiveFXServer'
        $ManifestFileName = 'server-manifest.json'
    }

    if (-not (Test-Path $SourceDir)) {
        throw "Build output directory not found: $SourceDir"
    }

    $DistRoot = if ([System.IO.Path]::IsPathRooted($OutputRoot)) { $OutputRoot } else { Join-Path $RepoRoot $OutputRoot }
    $StageDir = Join-Path $DistRoot $PackageName
    $ZipName = "$PackageName.zip"
    $ZipPath = Join-Path $DistRoot $ZipName

    if (Test-Path $StageDir) { Remove-Item -Recurse -Force $StageDir }
    if (Test-Path $ZipPath) { Remove-Item -Force $ZipPath }
    New-Item -ItemType Directory -Force -Path $StageDir | Out-Null

    # Exclude linker/debug artifacts not required at runtime
    $ExcludedExtensions = @('.pdb', '.ilk', '.exp', '.lib', '.iobj', '.ipdb', '.obj', '.log')
    $ExcludedDirs = @('cache', 'logs', 'crashes')

    $SourceFull = (Resolve-Path $SourceDir).Path.TrimEnd('\', '/')
    $AllFiles = Get-ChildItem -Path $SourceFull -File -Recurse | Where-Object {
        $ext = $_.Extension.ToLowerInvariant()
        if ($ExcludedExtensions -contains $ext) { return $false }

        $rel = $_.FullName.Substring($SourceFull.Length + 1)
        $firstSegment = ($rel -split '[\\/]')[0].ToLowerInvariant()
        if ($ExcludedDirs -contains $firstSegment) { return $false }

        return $true
    }

    if (-not $AllFiles -or $AllFiles.Count -eq 0) {
        throw "No runtime files found in $SourceFull"
    }

    Write-Host "Staging $($AllFiles.Count) build files for $PackageName ($Version)..."

    foreach ($file in $AllFiles) {
        if ($Target -eq 'server' -and $file.Name -ieq 'CitiTest.exe') { continue }
        $relPath = $file.FullName.Substring($SourceFull.Length + 1)
        $destPath = Join-Path $StageDir $relPath
        $destParent = Split-Path -Parent $destPath
        if (-not (Test-Path $destParent)) {
            New-Item -ItemType Directory -Force -Path $destParent | Out-Null
        }
        Copy-Item -Path $file.FullName -Destination $destPath -Force
    }

    if ($Target -eq 'server') {
        $ServerDataDirs = @(
            'data\shared',
            'data\server',
            'data\server_windows',
            'data\server_windows_release'
        )
        foreach ($relData in $ServerDataDirs) {
            $dataPath = Join-Path $RepoRoot $relData
            if (Test-Path $dataPath) {
                Write-Host "Copying server runtime data from $relData..."
                Copy-Item -Path (Join-Path $dataPath '*') -Destination $StageDir -Recurse -Force
            }
        }

        # Copy matching VS 2022 VC143 CRT DLLs (avoid stale data\redist\crt which causes MSVC 14.40+ mutex crash)
        $vcRedistGlob = 'C:\Program Files\Microsoft Visual Studio\2022\*\VC\Redist\MSVC\*\x64\Microsoft.VC143.CRT'
        $vcRedistDir = Get-ChildItem -Path $vcRedistGlob -Directory -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
        if ($vcRedistDir) {
            Write-Host "Copying matching VS 2022 CRT DLLs from $($vcRedistDir.FullName)..."
            Copy-Item -Path (Join-Path $vcRedistDir.FullName '*.dll') -Destination $StageDir -Force
        }

        # Remove files not needed or incompatible on downlevel Windows
        Get-ChildItem -Path $StageDir -Filter '.gitignore' -Recurse -Force -ErrorAction SilentlyContinue | Remove-Item -Force
        $dbghelp = Join-Path $StageDir 'dbghelp.dll'
        if (Test-Path $dbghelp) { Remove-Item -Force $dbghelp }

        # Strip proprietary svadhesive component from components.json for open-source build
        $componentsJsonPath = Join-Path $StageDir 'components.json'
        if (Test-Path $componentsJsonPath) {
            $components = Get-Content -Path $componentsJsonPath -Raw | ConvertFrom-Json
            $filtered = @($components | Where-Object { $_ -ne 'svadhesive' })
            $filteredJson = $filtered | ConvertTo-Json -Depth 3
            [System.IO.File]::WriteAllText($componentsJsonPath, $filteredJson, [System.Text.UTF8Encoding]::new($false))
        }
    }

    $StageFull = (Resolve-Path $StageDir).Path.TrimEnd('\', '/')
    $StagedFiles = Get-ChildItem -Path $StageFull -File -Recurse | Sort-Object FullName
    $FileEntries = New-Object System.Collections.Generic.List[object]

    foreach ($staged in $StagedFiles) {
        $relPath = $staged.FullName.Substring($StageFull.Length + 1)
        $hash = (Get-FileHash -Path $staged.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        $relUnix = $relPath -replace '\\', '/'
        $FileEntries.Add([ordered]@{
            path   = $relUnix
            size   = $staged.Length
            sha256 = $hash
        })
    }

    Write-Host "Creating archive $ZipPath..."
    Compress-Archive -Path (Join-Path $StageDir '*') -DestinationPath $ZipPath -CompressionLevel Optimal -Force

    $ZipInfo = Get-Item $ZipPath
    $ZipHash = (Get-FileHash -Path $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()

    $ArchiveObj = [ordered]@{
        name   = $ZipName
        size   = $ZipInfo.Length
        sha256 = $ZipHash
    }
    if ($DownloadBaseUrl) {
        $ArchiveObj['url'] = "$($DownloadBaseUrl.TrimEnd('/'))/$ZipName"
    }

    $Manifest = [ordered]@{
        product = $PackageName
        version = $Version
        commit  = $GitSha
        builtAt = (Get-Date).ToUniversalTime().ToString('o')
        archive = $ArchiveObj
        files   = $FileEntries
    }

    $ManifestJson = $Manifest | ConvertTo-Json -Depth 5
    $StageManifestPath = Join-Path $StageDir $ManifestFileName
    $RootManifestPath = Join-Path $DistRoot $ManifestFileName

    [System.IO.File]::WriteAllText($StageManifestPath, $ManifestJson, [System.Text.UTF8Encoding]::new($false))
    [System.IO.File]::WriteAllText($RootManifestPath, $ManifestJson, [System.Text.UTF8Encoding]::new($false))

    Write-Host "Done! Output:"
    Write-Host "  Runtime folder : $StageDir"
    Write-Host "  Archive (.zip) : $ZipPath ($([math]::Round($ZipInfo.Length / 1MB, 2)) MB)"
    Write-Host "  Manifest       : $RootManifestPath ($($FileEntries.Count) files)"
}
finally {
    Pop-Location
}
