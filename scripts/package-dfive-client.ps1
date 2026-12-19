<#
.SYNOPSIS
    Packages DFive Client (or DFive FXServer) Release runtime into dist/, creates a .zip archive,
    strips proprietary/unsafe plugins (svadhesive, adhesive, asi-five/scripthookv on Release),
    and generates signed manifest.json with version + SHA-256 hashes for Launcher_DFive integrity check & auto-update.
#>
[CmdletBinding()]
param(
    [ValidateSet('client', 'server')]
    [string]$Target = 'client',

    [string]$Version = '',

    [string]$SourceDir = '',

    [string]$OutputRoot = 'dist',

    [string]$DownloadBaseUrl = '',

    [switch]$AllowAsiPlugins
)

$ErrorActionPreference = 'Stop'

function Sign-ManifestPayload {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PayloadJson,
        [string]$PrivateKeyInput
    )

    if (-not $PrivateKeyInput) {
        Write-Warning "DFIVE_MANIFEST_PRIVATE_KEY is not set. Manifest will be generated WITHOUT a digital signature (dev/test mode)."
        return $null
    }

    $pemText = $PrivateKeyInput.Trim()
    if (Test-Path -LiteralPath $pemText -ErrorAction SilentlyContinue) {
        $pemText = Get-Content -LiteralPath $pemText -Raw
    } elseif ($pemText -notmatch '-----BEGIN ') {
        # Support base64-encoded PEM in CI secrets
        try {
            $decoded = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($pemText))
            if ($decoded -match '-----BEGIN ') {
                $pemText = $decoded
            }
        } catch {
            # Leave as-is for PEM parser to report clearly
        }
    }

    $payloadBytes = [System.Text.Encoding]::UTF8.GetBytes($PayloadJson)

    if ($pemText -match 'BEGIN (EC )?PRIVATE KEY' -and $pemText -notmatch 'RSA PRIVATE KEY') {
        try {
            $ecdsa = [System.Security.Cryptography.ECDsa]::Create()
            $ecdsa.ImportFromPem($pemText)
            $sigBytes = $ecdsa.SignData($payloadBytes, [System.Security.Cryptography.HashAlgorithmName]::SHA256)
            $ecdsa.Dispose()
            return [ordered]@{
                algorithm = 'ECDSA-SHA256'
                value     = [System.Convert]::ToBase64String($sigBytes)
            }
        } catch {
            # Fall through to RSA for generic PKCS#8 PRIVATE KEY
        }
    }

    $rsa = [System.Security.Cryptography.RSA]::Create()
    try {
        $rsa.ImportFromPem($pemText)
        $sigBytes = $rsa.SignData(
            $payloadBytes,
            [System.Security.Cryptography.HashAlgorithmName]::SHA256,
            [System.Security.Cryptography.RSASignaturePadding]::Pkcs1
        )
        return [ordered]@{
            algorithm = 'RSA-SHA256'
            value     = [System.Convert]::ToBase64String($sigBytes)
        }
    } finally {
        $rsa.Dispose()
    }
}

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

    if ($Target -eq 'client') {
        $binDir = Join-Path $StageDir 'bin'
        $cefDir = Join-Path $binDir 'cef'
        $citizenDir = Join-Path $StageDir 'citizen'
        New-Item -ItemType Directory -Force -Path $cefDir, $citizenDir | Out-Null

        # 1. Copy shared & client runtime data (citizen/ros, citizen/clr2, citizen/scripting, steam_api64.dll, components.json)
        foreach ($relData in @('data\shared', 'data\client')) {
            $dataPath = Join-Path $RepoRoot $relData
            if (Test-Path $dataPath) {
                Write-Host "Copying client runtime data from $relData..."
                Copy-Item -Path (Join-Path $dataPath '*') -Destination $StageDir -Recurse -Force
            }
        }

        # 2. Copy CEF runtime binaries & resources (matching cfxPackClient.psm1)
        $cefReleaseDir = Join-Path $RepoRoot 'vendor\cef\Release'
        $cefResourcesDir = Join-Path $RepoRoot 'vendor\cef\Resources'
        if (Test-Path $cefReleaseDir) {
            Write-Host "Copying CEF Release binaries into bin\..."
            Copy-Item -Path (Join-Path $cefReleaseDir '*.dll') -Destination $binDir -Force -ErrorAction SilentlyContinue
            Copy-Item -Path (Join-Path $cefReleaseDir '*.bin') -Destination $binDir -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path $cefResourcesDir) {
            Write-Host "Copying CEF Resources into bin\ and bin\cef\..."
            $icudtl = Join-Path $cefResourcesDir 'icudtl.dat'
            if (Test-Path $icudtl) { Copy-Item -Path $icudtl -Destination $binDir -Force }
            Copy-Item -Path (Join-Path $cefResourcesDir '*.pak') -Destination $cefDir -Force -ErrorAction SilentlyContinue
            $enUsPak = Join-Path $cefResourcesDir 'locales\en-US.pak'
            if (Test-Path $enUsPak) { Copy-Item -Path $enUsPak -Destination $cefDir -Force }
        }

        # 3. Copy matching VS 2022 VC143 CRT DLLs into bin\
        $vcRedistGlob = 'C:\Program Files\Microsoft Visual Studio\2022\*\VC\Redist\MSVC\*\x64\Microsoft.VC143.CRT'
        $vcRedistDir = Get-ChildItem -Path $vcRedistGlob -Directory -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
        if ($vcRedistDir) {
            Write-Host "Copying matching VS 2022 CRT DLLs into bin\..."
            Copy-Item -Path (Join-Path $vcRedistDir.FullName '*.dll') -Destination $binDir -Force
        }

        # 4. Build custom DFive Client In-Game UI archive (citizen/ui.zip) matching Launcher_DFive HoYoPlay/Riot style
        $customUiDir = Join-Path $RepoRoot 'dfive\client-ui'
        $rootUiDataDir = Join-Path $RepoRoot 'ext\ui-build\data'
        if (Test-Path (Join-Path $customUiDir 'app\index.html')) {
            Write-Host "Packaging custom DFive Client In-Game UI into citizen\ui.zip..."
            $uiTempStage = Join-Path $env:TEMP "dfive_ui_stage_$([System.Guid]::NewGuid().ToString('N'))"
            New-Item -ItemType Directory -Force -Path (Join-Path $uiTempStage 'app') | Out-Null
            $uiTempStageFull = (Get-Item -LiteralPath $uiTempStage).FullName.TrimEnd('\', '/')
            try {
                foreach ($rootAsset in @('root.html', 'jquery.js', 'mustache.js', 'jquery.mustache.js')) {
                    $srcAsset = Join-Path $rootUiDataDir $rootAsset
                    if (Test-Path $srcAsset) {
                        Copy-Item -Path $srcAsset -Destination $uiTempStageFull -Force
                    }
                }
                Copy-Item -Path (Join-Path $customUiDir 'app\*') -Destination (Join-Path $uiTempStageFull 'app') -Recurse -Force
                $targetUiZip = Join-Path $citizenDir 'ui.zip'
                if (Test-Path $targetUiZip) { Remove-Item -Force $targetUiZip }
                Add-Type -AssemblyName System.IO.Compression
                Add-Type -AssemblyName System.IO.Compression.FileSystem
                $zipArchive = [System.IO.Compression.ZipFile]::Open($targetUiZip, [System.IO.Compression.ZipArchiveMode]::Create)
                try {
                    Get-ChildItem -Path $uiTempStageFull -File -Recurse | ForEach-Object {
                        $entryName = $_.FullName.Substring($uiTempStageFull.Length + 1).Replace('\', '/')
                        [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                            $zipArchive,
                            $_.FullName,
                            $entryName,
                            [System.IO.Compression.CompressionLevel]::Optimal
                        ) | Out-Null
                    }
                } finally {
                    $zipArchive.Dispose()
                }

                # Verify citizen/ui.zip contains exact POSIX root entries expected by VFSZipFile::FindEntry
                $verifyZip = [System.IO.Compression.ZipFile]::OpenRead($targetUiZip)
                try {
                    $entryNames = @($verifyZip.Entries | ForEach-Object { $_.FullName })
                    foreach ($reqEntry in @('root.html', 'app/index.html')) {
                        if ($entryNames -notcontains $reqEntry) {
                            throw "citizen/ui.zip verification failed: missing '$reqEntry'. Found: $($entryNames -join ', ')"
                        }
                    }
                    Write-Host "Verified citizen/ui.zip entries: $($entryNames -join ', ')"
                } finally {
                    $verifyZip.Dispose()
                }
            } finally {
                if (Test-Path $uiTempStageFull) { Remove-Item -Recurse -Force $uiTempStageFull -ErrorAction SilentlyContinue }
            }
        } else {
            $uiZip = Join-Path $RepoRoot 'ext\ui-build\data.zip'
            $uiBigZip = Join-Path $RepoRoot 'ext\ui-build\data_big.zip'
            if (Test-Path $uiZip) { Copy-Item -Path $uiZip -Destination (Join-Path $citizenDir 'ui.zip') -Force }
            if (Test-Path $uiBigZip) { Copy-Item -Path $uiBigZip -Destination (Join-Path $citizenDir 'ui-big.zip') -Force }
        }

        # 5. Write citizen/version.txt & citizen/release.txt (required by legitimacy VersioningStub.cpp)
        $buildNum = if ($env:GITHUB_RUN_NUMBER) { $env:GITHUB_RUN_NUMBER } else { '1' }
        [System.IO.File]::WriteAllText((Join-Path $citizenDir 'version.txt'), "$buildNum`n", [System.Text.Encoding]::ASCII)
        [System.IO.File]::WriteAllText((Join-Path $citizenDir 'release.txt'), "$Version`n", [System.Text.Encoding]::ASCII)

        # Clean up .gitignore files copied from data/
        Get-ChildItem -Path $StageDir -Filter '.gitignore' -Recurse -Force -ErrorAction SilentlyContinue | Remove-Item -Force

        # 6. Harden components.json (strip proprietary adhesive & Release asi-five/scripthookv; register sticky & dfive:guard)
        $clientComponentsDest = Join-Path $StageDir 'components.json'
        if (Test-Path $clientComponentsDest) {
            $components = @((Get-Content -Path $clientComponentsDest -Raw | ConvertFrom-Json))
            $blockedComponents = @('adhesive')

            if (-not $AllowAsiPlugins) {
                Write-Host "Release hardening: stripping asi-five & scripthookv from client package (pass -AllowAsiPlugins for dev)."
                $blockedComponents += @('asi:five', 'asi-five', 'scripthookv')

                foreach ($blockedDll in @('asi-five.dll', 'scripthookv.dll')) {
                    Get-ChildItem -Path $StageDir -Filter $blockedDll -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
                        Write-Host "  Removed $($_.FullName)"
                        Remove-Item -Force $_.FullName
                    }
                }
            } else {
                Write-Warning "Dev mode (-AllowAsiPlugins): keeping asi-five / scripthookv in client package."
            }

            $filtered = @($components | Where-Object { $blockedComponents -notcontains $_ })

            # Register open-source 'sticky' fallback required by EarlyMode_Init -> LoadComponent("adhesive")
            $stickyDll = Get-ChildItem -Path $StageDir -Filter 'sticky.dll' -Recurse -Force -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($stickyDll -and ($filtered -notcontains 'sticky')) {
                $filtered += 'sticky'
                Write-Host "Registered open-source 'sticky' fallback in client components.json."
            }

            # Register dfive:guard automatically if compiled into this build
            $guardDll = Get-ChildItem -Path $StageDir -Filter 'dfive-guard.dll' -Recurse -Force -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($guardDll -and ($filtered -notcontains 'dfive:guard')) {
                $filtered += 'dfive:guard'
                Write-Host "Registered dfive:guard in client components.json."
            }

            $filteredJson = $filtered | ConvertTo-Json -Depth 3
            [System.IO.File]::WriteAllText($clientComponentsDest, $filteredJson, [System.Text.UTF8Encoding]::new($false))
        }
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

    $ManifestPayload = [ordered]@{
        product        = $PackageName
        version        = $Version
        commit         = $GitSha
        builtAt        = (Get-Date).ToUniversalTime().ToString('o')
        asiPluginsMode = if ($Target -eq 'client') { if ($AllowAsiPlugins) { 'dev-allowed' } else { 'release-blocked' } } else { 'n/a' }
        archive        = $ArchiveObj
        files          = $FileEntries
    }

    # Sign canonical compact JSON payload (without signature field) for Launcher_DFive verification
    $CanonicalPayloadJson = $ManifestPayload | ConvertTo-Json -Depth 5 -Compress
    $SignatureObj = Sign-ManifestPayload -PayloadJson $CanonicalPayloadJson -PrivateKeyInput $env:DFIVE_MANIFEST_PRIVATE_KEY

    $Manifest = [ordered]@{
        product        = $ManifestPayload.product
        version        = $ManifestPayload.version
        commit         = $ManifestPayload.commit
        builtAt        = $ManifestPayload.builtAt
        asiPluginsMode = $ManifestPayload.asiPluginsMode
        archive        = $ManifestPayload.archive
        files          = $ManifestPayload.files
        signature      = $SignatureObj
    }

    $ManifestJson = $Manifest | ConvertTo-Json -Depth 5
    $StageManifestPath = Join-Path $StageDir $ManifestFileName
    $RootManifestPath = Join-Path $DistRoot $ManifestFileName

    [System.IO.File]::WriteAllText($StageManifestPath, $ManifestJson, [System.Text.UTF8Encoding]::new($false))
    [System.IO.File]::WriteAllText($RootManifestPath, $ManifestJson, [System.Text.UTF8Encoding]::new($false))

    Write-Host "Done! Output:"
    Write-Host "  Runtime folder : $StageDir"
    Write-Host "  Archive (.zip) : $ZipPath ($([math]::Round($ZipInfo.Length / 1MB, 2)) MB)"
    Write-Host "  Manifest       : $RootManifestPath ($($FileEntries.Count) files, signed=$($null -ne $SignatureObj))"
}
finally {
    Pop-Location
}
