<#
.SYNOPSIS
    Patches QBCore & qb-multicharacter on a Windows FXServer VPS so QBCore uses
    exports['dfive_bridge']:GetPlayerLicense(src) ("license:dfive_<account_id>")
    whenever Rockstar/Cfx native license identifiers are absent (sv_lan 1 / custom DFive-Cfx).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\patch-qbcore-dfive-license.ps1 -ServerDataDir "C:\FXServer\txData\QBCore"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ServerDataDir
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $ServerDataDir)) {
    throw "ServerDataDir khong ton tai: $ServerDataDir"
}

$resourcesDir = Join-Path $ServerDataDir 'resources'
if (-not (Test-Path -LiteralPath $resourcesDir)) {
    throw "Khong tim thay thu muc resources tai: $resourcesDir"
}

# 1. Locate qb-core
$qbCoreDir = Get-ChildItem -Path $resourcesDir -Directory -Recurse -Filter 'qb-core' -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $qbCoreDir) {
    throw "Khong tim thay resource 'qb-core' trong $resourcesDir"
}
Write-Host "[1/4] Tim thay qb-core: $($qbCoreDir.FullName)" -ForegroundColor Cyan

# 2. Patch qb-core/server/functions.lua -> QBCore.Functions.GetIdentifier
$functionsPath = Join-Path $qbCoreDir.FullName 'server\functions.lua'
if (-not (Test-Path -LiteralPath $functionsPath)) {
    throw "Khong tim thay $functionsPath"
}

$funcContent = Get-Content -LiteralPath $functionsPath -Raw -Encoding UTF8
if ($funcContent -notmatch "exports\['dfive_bridge'\]:GetPlayerLicense") {
    Copy-Item -LiteralPath $functionsPath -Destination "$functionsPath.bak" -Force

    $pattern = '(?ms)function\s+QBCore\.Functions\.GetIdentifier\s*\(\s*source\s*,\s*idtype\s*\).*?^end'
    $replacement = @'
function QBCore.Functions.GetIdentifier(source, idtype)
    local targetType = idtype or 'license'
    local identifiers = GetPlayerIdentifiers(source)
    for _, identifier in pairs(identifiers) do
        if string.find(identifier, targetType) then
            return identifier
        end
    end
    if targetType == 'license' or targetType == 'license2' then
        if GetResourceState('dfive_bridge') == 'started' then
            local ok, dfiveLic = pcall(function()
                return exports['dfive_bridge']:GetPlayerLicense(source)
            end)
            if ok and type(dfiveLic) == 'string' and dfiveLic ~= '' then
                return dfiveLic
            end
        end
    end
    return nil
end
'@

    if ($funcContent -match $pattern) {
        $newFuncContent = [regex]::Replace($funcContent, $pattern, [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $replacement }, 1)
        [System.IO.File]::WriteAllText($functionsPath, $newFuncContent, [System.Text.UTF8Encoding]::new($false))
        Write-Host "  [OK] Da patch QBCore.Functions.GetIdentifier trong server\functions.lua (backup: .bak)" -ForegroundColor Green
    } else {
        Write-Warning "Khong match tu dong duoc function QBCore.Functions.GetIdentifier trong $functionsPath - hay patch thu cong."
    }
} else {
    Write-Host "  [SKIP] server\functions.lua da co tich hop dfive_bridge." -ForegroundColor Yellow
}

# 3. Replace direct GetPlayerIdentifierByType(src, 'license'/'license2') in qb-core & qb-multicharacter
Write-Host "[2/4] Quet va chuyen GetPlayerIdentifierByType(..., 'license') -> QBCore.Functions.GetIdentifier(...)..." -ForegroundColor Cyan

$scanFiles = @()
foreach ($rel in @('server\events.lua', 'server\player.lua')) {
    $p = Join-Path $qbCoreDir.FullName $rel
    if (Test-Path -LiteralPath $p) { $scanFiles += (Get-Item -LiteralPath $p) }
}

$multiDir = Get-ChildItem -Path $resourcesDir -Directory -Recurse -Filter 'qb-multicharacter' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($multiDir) {
    Write-Host "  Tim thay qb-multicharacter: $($multiDir.FullName)" -ForegroundColor Cyan
    $scanFiles += Get-ChildItem -Path (Join-Path $multiDir.FullName 'server') -Filter '*.lua' -File -ErrorAction SilentlyContinue
}

$idByTypeRegex = 'GetPlayerIdentifierByType\s*\(\s*([^,]+?)\s*,\s*([''"])(license2?)\2\s*\)'
foreach ($file in $scanFiles) {
    $raw = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
    if ($raw -match $idByTypeRegex) {
        Copy-Item -LiteralPath $file.FullName -Destination "$($file.FullName).bak" -Force
        $updated = [regex]::Replace($raw, $idByTypeRegex, 'QBCore.Functions.GetIdentifier($1, $2$3$2)')
        [System.IO.File]::WriteAllText($file.FullName, $updated, [System.Text.UTF8Encoding]::new($false))
        Write-Host "  [OK] Da chuyen GetPlayerIdentifierByType trong $($file.FullName)" -ForegroundColor Green
    } else {
        Write-Host "  [OK] Khong can sua $($file.Name) (da dung QBCore.Functions.GetIdentifier hoac khong goi truc tiep)." -ForegroundColor Gray
    }
}

# 4. Check server.cfg load order (ensure dfive_bridge before ensure qb-core)
Write-Host "[3/4] Kiem tra thu tu ensure trong server.cfg..." -ForegroundColor Cyan
$serverCfg = Join-Path $ServerDataDir 'server.cfg'
if (Test-Path -LiteralPath $serverCfg) {
    $lines = Get-Content -LiteralPath $serverCfg -Encoding UTF8
    $bridgeIdx = -1
    $qbIdx = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $t = $lines[$i].Trim()
        if ($t -match '^(ensure|start)\s+dfive_bridge\b') { if ($bridgeIdx -lt 0) { $bridgeIdx = $i } }
        if ($t -match '^(ensure|start)\s+qb-core\b') { if ($qbIdx -lt 0) { $qbIdx = $i } }
    }
    if ($bridgeIdx -ge 0 -and ($qbIdx -lt 0 -or $bridgeIdx -lt $qbIdx)) {
        Write-Host "  [OK] ensure dfive_bridge (dong $($bridgeIdx+1)) nam truoc ensure qb-core (dong $($qbIdx+1))." -ForegroundColor Green
    } elseif ($qbIdx -ge 0) {
        Copy-Item -LiteralPath $serverCfg -Destination "$serverCfg.bak" -Force
        $newLines = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($i -eq $qbIdx) {
                $newLines.Add('ensure dfive_bridge')
            }
            if ($i -ne $bridgeIdx) {
                $newLines.Add($lines[$i])
            }
        }
        [System.IO.File]::WriteAllLines($serverCfg, $newLines, [System.Text.UTF8Encoding]::new($false))
        Write-Host "  [OK] Da chen 'ensure dfive_bridge' ngay truoc 'ensure qb-core' trong server.cfg (backup: .bak)." -ForegroundColor Green
    } else {
        Write-Warning "Khong thay dong 'ensure qb-core' trong $serverCfg — hay tu dam bao 'ensure dfive_bridge' nam truoc 'ensure qb-core'."
    }
} else {
    Write-Warning "Khong tim thay $serverCfg"
}

Write-Host "[4/4] Hoan tat! Hay restart FXServer de ap dung." -ForegroundColor Green
