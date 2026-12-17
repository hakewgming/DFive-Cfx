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

    Write-Host "Staging $($AllFiles.Count) files for $PackageName ($Version)..."

    $FileEntries = New-Object System.Collections.Generic.List[object]

    foreach ($file in $AllFiles) {
        $relPath = $file.FullName.Substring($SourceFull.Length + 1)
        $destPath = Join-Path $StageDir $relPath
        $destParent = Split-Path -Parent $destPath
        if (-not (Test-Path $destParent)) {
            New-Item -ItemType Directory -Force -Path $destParent | Out-Null
        }
        Copy-Item -Path $file.FullName -Destination $destPath -Force

        $hash = (Get-FileHash -Path $destPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $relUnix = $relPath -replace '\\', '/'
        $FileEntries.Add([ordered]@{
            path   = $relUnix
            size   = $file.Length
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
