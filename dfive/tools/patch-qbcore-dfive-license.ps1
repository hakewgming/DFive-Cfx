<#
.SYNOPSIS
    1-click VPS patcher for DFive + QBCore:
    1) Installs/updates resources\[dfive]\dfive_bridge (v1.1.0 with GetPlayerLicense export).
    2) Patches qb-core\server\functions.lua (QBCore.Functions.GetIdentifier -> dfive_bridge fallback).
    3) Replaces direct GetPlayerIdentifierByType(..., 'license'/'license2') in qb-core & qb-multicharacter.
    4) Ensures 'ensure dfive_bridge' appears before 'ensure qb-core' in server.cfg.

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

# 1. Update resources/[dfive]/dfive_bridge directly on VPS so GetPlayerLicense export is guaranteed present
Write-Host "[1/5] Cap nhat resource dfive_bridge (v1.1.0 + export GetPlayerLicense)..." -ForegroundColor Cyan
$bridgeDir = Join-Path $resourcesDir '[dfive]\dfive_bridge'
New-Item -ItemType Directory -Force -Path $bridgeDir | Out-Null

$bridgeManifest = @'
fx_version 'cerulean'
games { 'gta5', 'rdr3' }

author 'DFive Admin'
description 'Internal DFive Admin HTTP Bridge & DFive Account Identity Provider'
version '1.1.0'

server_only 'yes'
server_script 'server.lua'

server_exports {
    'GetPlayerLicense',
    'GetPlayerAccount'
}
'@

$bridgeServerLua = @'
local allowedIps = {}
local playerAccounts = {}
local lastVerifiedByIp = {}
local requireLauncherAuth = true

local function getToken()
    return GetConvar('dfive_bridge_token', '')
end

local function isDevMode()
    return GetConvarInt('dfive_ac_dev_mode', 0) == 1
end

local function isAuthorized(req)
    local expected = getToken()
    if expected == '' then return false end
    local headers = req.headers or {}
    local provided = headers['x-dfive-token'] or headers['X-DFive-Token'] or ''
    return provided == expected
end

local function normalizeIp(raw)
    if not raw or raw == '' then return '' end
    local ip = tostring(raw):gsub('^::ffff:', '')
    ip = ip:gsub(':%d+$', '')
    return ip
end

local function sanitizeIdPart(raw, maxLen)
    local s = tostring(raw or ''):lower():gsub('[^a-z0-9_]', '')
    if s == '' then return '' end
    if maxLen and #s > maxLen then
        s = s:sub(1, maxLen)
    end
    return s
end

local function hashHex(str)
    local hash = 2166136261
    local s = tostring(str or 'unknown')
    for i = 1, #s do
        hash = (hash ~ s:byte(i)) & 0xffffffff
        hash = (hash * 16777619) & 0xffffffff
    end
    return string.format('%08x', hash)
end

local function hashLongHex34(seed)
    local salt = GetConvar('dfive_license_salt', 'dfive_dual_fate_rp_v1')
    local parts = {}
    for r = 1, 5 do
        parts[r] = hashHex(salt .. ':r' .. tostring(r) .. ':' .. tostring(seed) .. ':dfive')
    end
    return table.concat(parts):sub(1, 34)
end

local function buildDFiveLicense(accountId, username)
    local idPart = ''
    if accountId ~= nil and tostring(accountId) ~= '' and tostring(accountId) ~= '0' then
        idPart = 'uid:' .. sanitizeIdPart(accountId, 36)
    elseif username ~= nil and tostring(username) ~= '' then
        idPart = 'usr:' .. sanitizeIdPart(username, 36)
    end
    if idPart == '' then return nil end
    return 'license:dfive_' .. hashLongHex34(idPart)
end

local function resolveDevFallbackLicense(src)
    local ids = GetPlayerIdentifiers(src) or {}
    local steamId, discordId
    for _, id in ipairs(ids) do
        if type(id) == 'string' then
            if id:sub(1, 6) == 'steam:' then
                steamId = id:sub(7)
            elseif id:sub(1, 8) == 'discord:' then
                discordId = id:sub(9)
            end
        end
    end
    if steamId and steamId ~= '' then
        return 'license:dfive_' .. hashLongHex34('dev_steam:' .. sanitizeIdPart(steamId, 36))
    end
    if discordId and discordId ~= '' then
        return 'license:dfive_' .. hashLongHex34('dev_discord:' .. sanitizeIdPart(discordId, 36))
    end
    local endpoint = normalizeIp(GetPlayerEndpoint(src))
    local pName = GetPlayerName(src) or ''
    local seed = (pName ~= '' and (pName .. '@' .. endpoint)) or endpoint
    return 'license:dfive_' .. hashLongHex34('dev_ep:' .. seed)
end

local function listResources()
    local count = GetNumResources()
    local items = {}
    for i = 0, count - 1 do
        local name = GetResourceByFindIndex(i)
        if name and name ~= 'dfive_bridge' and name ~= '_cfx_internal' and name ~= 'monitor' then
            items[#items + 1] = {
                name = name,
                state = GetResourceState(name) or 'unknown'
            }
        end
    end
    table.sort(items, function(a, b) return a.name < b.name end)
    return items
end

local function getPlayerAccount(src)
    if src == nil then return nil end
    local key = tostring(src)
    local rec = playerAccounts[key]
    if rec and rec.license then
        return rec
    end

    local endpoint = normalizeIp(GetPlayerEndpoint(src))
    local now = os.time()
    local ticket = endpoint ~= '' and allowedIps[endpoint] or nil
    if ticket and ticket.expires and now <= ticket.expires then
        local lic = buildDFiveLicense(ticket.account_id, ticket.username)
        if lic then
            rec = {
                account_id = ticket.account_id,
                username = ticket.username,
                license = lic,
                endpoint = endpoint,
                is_dev_fallback = false
            }
            playerAccounts[key] = rec
            lastVerifiedByIp[endpoint] = {
                account_id = ticket.account_id,
                username = ticket.username,
                license = lic,
                expires = now + 43200
            }
            return rec
        end
    end

    local cached = endpoint ~= '' and lastVerifiedByIp[endpoint] or nil
    if cached and cached.expires and now <= cached.expires and cached.license then
        rec = {
            account_id = cached.account_id,
            username = cached.username,
            license = cached.license,
            endpoint = endpoint,
            is_dev_fallback = false
        }
        playerAccounts[key] = rec
        return rec
    end

    -- Strict Production Rule: when requireLauncherAuth is ON, NEVER mint fallback licenses (even with sv_lan 1)
    -- unless Admin explicitly enables dfive_ac_dev_mode 1.
    if isDevMode() or (not requireLauncherAuth) then
        local fallbackLic = resolveDevFallbackLicense(src)
        print(string.format('^3[DFive Auth] Fallback license for src=%s (%s): %s^0', key, tostring(GetPlayerName(src) or 'unknown'), fallbackLic))
        rec = {
            account_id = 0,
            username = tostring(GetPlayerName(src) or 'dev'),
            license = fallbackLic,
            endpoint = endpoint,
            is_dev_fallback = true
        }
        playerAccounts[key] = rec
        return rec
    end

    return nil
end

local function getPlayerLicense(src)
    local rec = getPlayerAccount(src)
    if rec and rec.license then
        return rec.license
    end
    return nil
end

exports('GetPlayerLicense', getPlayerLicense)
exports('GetPlayerAccount', getPlayerAccount)

AddEventHandler('playerConnecting', function(playerName, _setKickReason, deferrals)
    local src = source
    local key = tostring(src)
    local endpoint = normalizeIp(GetPlayerEndpoint(src))
    local ticket = endpoint ~= '' and allowedIps[endpoint] or nil
    local now = os.time()
    local hasValidTicket = ticket and ticket.expires and now <= ticket.expires
    local cached = endpoint ~= '' and lastVerifiedByIp[endpoint] or nil
    local hasCachedSession = cached and cached.expires and now <= cached.expires and cached.license

    -- Bind synchronously BEFORE any Wait() so qb-core playerConnecting never reads nil!
    if hasValidTicket then
        local lic = buildDFiveLicense(ticket.account_id, ticket.username)
        if lic then
            playerAccounts[key] = {
                account_id = ticket.account_id,
                username = ticket.username,
                license = lic,
                endpoint = endpoint,
                is_dev_fallback = false
            }
            lastVerifiedByIp[endpoint] = {
                account_id = ticket.account_id,
                username = ticket.username,
                license = lic,
                expires = now + 43200
            }
        end
    elseif hasCachedSession then
        playerAccounts[key] = {
            account_id = cached.account_id,
            username = cached.username,
            license = cached.license,
            endpoint = endpoint,
            is_dev_fallback = false
        }
    end

    if not requireLauncherAuth then
        if not playerAccounts[key] then
            local fallbackLic = resolveDevFallbackLicense(src)
            print(string.format('^3[DFive Auth] No ticket (auth optional) for %s (%s), using license %s^0', tostring(playerName), endpoint, fallbackLic))
            playerAccounts[key] = {
                account_id = 0,
                username = tostring(playerName or 'player'),
                license = fallbackLic,
                endpoint = endpoint,
                is_dev_fallback = true
            }
        end
        return
    end

    deferrals.defer()
    Wait(50)
    deferrals.update('Đang xác thực phiên đăng nhập DFive Launcher...')

    if playerAccounts[key] and playerAccounts[key].license then
        local rec = playerAccounts[key]
        print(string.format('^2[DFive Auth] Cho phep ^7%s ^2(%s - TK: %s - %s) vao server tu DFive Launcher!^0', tostring(playerName), endpoint, tostring(rec.username), rec.license))
        deferrals.done()
    elseif isDevMode() then
        local fallbackLic = resolveDevFallbackLicense(src)
        playerAccounts[key] = {
            account_id = 0,
            username = tostring(playerName or 'dev'),
            license = fallbackLic,
            endpoint = endpoint,
            is_dev_fallback = true
        }
        print(string.format('^3[DFive Auth][DEV] Bypass ticket for ^7%s ^3(%s) -> %s^0', tostring(playerName), endpoint, fallbackLic))
        deferrals.done()
    else
        print(string.format('^1[DFive Auth] Tu choi ^7%s ^1(%s): chua dang nhap qua DFive Launcher!^0', tostring(playerName), endpoint))
        deferrals.done('⛔ Bạn phải đăng nhập tài khoản và bấm CHƠI NGAY trên ứng dụng DFive Launcher chính thức để vào server!')
    end
end)

AddEventHandler('playerJoining', function(oldId)
    local newSrc = tostring(source)
    local oldKey = tostring(oldId)
    if playerAccounts[oldKey] then
        playerAccounts[newSrc] = playerAccounts[oldKey]
        if oldKey ~= newSrc then
            playerAccounts[oldKey] = nil
        end
    else
        getPlayerAccount(source)
    end
end)

AddEventHandler('playerDropped', function()
    playerAccounts[tostring(source)] = nil
end)

SetHttpHandler(function(req, res)
    if not isAuthorized(req) then
        res.writeHead(403, { ['Content-Type'] = 'application/json' })
        res.send(json.encode({ ok = false, message = 'Forbidden' }))
        return
    end

    if req.path == '/resources' and req.method == 'GET' then
        res.writeHead(200, { ['Content-Type'] = 'application/json' })
        res.send(json.encode({ ok = true, resources = listResources(), requireLauncherAuth = requireLauncherAuth }))
        return
    end

    if req.path == '/allow-ip' and req.method == 'POST' then
        req.setDataHandler(function(body)
            local okParse, payload = pcall(json.decode, body or '{}')
            if okParse and type(payload) == 'table' and type(payload.ip) == 'string' then
                local ip = normalizeIp(payload.ip)
                local ttl = tonumber(payload.ttl) or 300
                local accountId = payload.account_id or payload.accountId or payload.uid
                local username = tostring(payload.username or 'Player')
                allowedIps[ip] = {
                    account_id = accountId,
                    username = username,
                    expires = os.time() + ttl
                }
                print(string.format('^5[DFive Auth] Da cap ve vao server cho %s (account_id=%s, ip=%s) trong %ds^0', username, tostring(accountId or 'n/a'), ip, ttl))
            end
            res.writeHead(200, { ['Content-Type'] = 'application/json' })
            res.send(json.encode({ ok = true }))
        end)
        return
    end

    if req.path == '/revoke-ip' and req.method == 'POST' then
        req.setDataHandler(function(body)
            local okParse, payload = pcall(json.decode, body or '{}')
            if okParse and type(payload) == 'table' and type(payload.ip) == 'string' then
                local ip = normalizeIp(payload.ip)
                allowedIps[ip] = nil
                for _, pid in ipairs(GetPlayers()) do
                    if normalizeIp(GetPlayerEndpoint(pid)) == ip then
                        DropPlayer(pid, 'Tài khoản DFive của bạn đã bị khóa bởi quản trị viên.')
                    end
                end
            end
            res.writeHead(200, { ['Content-Type'] = 'application/json' })
            res.send(json.encode({ ok = true }))
        end)
        return
    end

    if req.path == '/auth-config' and req.method == 'POST' then
        req.setDataHandler(function(body)
            local okParse, payload = pcall(json.decode, body or '{}')
            if okParse and type(payload) == 'table' and type(payload.requireLauncherAuth) == 'boolean' then
                requireLauncherAuth = payload.requireLauncherAuth
                print(string.format('^3[DFive Auth] Bat buoc dang nhap qua DFive Launcher: %s^0', tostring(requireLauncherAuth)))
            end
            res.writeHead(200, { ['Content-Type'] = 'application/json' })
            res.send(json.encode({ ok = true, requireLauncherAuth = requireLauncherAuth }))
        end)
        return
    end

    if req.path == '/exec' and req.method == 'POST' then
        req.setDataHandler(function(body)
            local okParse, payload = pcall(json.decode, body or '{}')
            local cmd = (okParse and type(payload) == 'table' and type(payload.command) == 'string') and payload.command or ''
            cmd = cmd:match('^%s*(.-)%s*$') or ''
            if cmd == '' then
                res.writeHead(400, { ['Content-Type'] = 'application/json' })
                res.send(json.encode({ ok = false, message = 'Empty command' }))
                return
            end
            ExecuteCommand(cmd)
            res.writeHead(200, { ['Content-Type'] = 'application/json' })
            res.send(json.encode({ ok = true, command = cmd, resources = listResources() }))
        end)
        return
    end

    res.writeHead(404, { ['Content-Type'] = 'application/json' })
    res.send(json.encode({ ok = false, message = 'Not found' }))
end)
'@

[System.IO.File]::WriteAllText((Join-Path $bridgeDir 'fxmanifest.lua'), $bridgeManifest, [System.Text.UTF8Encoding]::new($false))
[System.IO.File]::WriteAllText((Join-Path $bridgeDir 'server.lua'), $bridgeServerLua, [System.Text.UTF8Encoding]::new($false))
Write-Host "  [OK] Da ghi moi $bridgeDir\fxmanifest.lua & server.lua" -ForegroundColor Green

# 2. Locate qb-core
$qbCoreDir = Get-ChildItem -Path $resourcesDir -Directory -Recurse -Filter 'qb-core' -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $qbCoreDir) {
    throw "Khong tim thay resource 'qb-core' trong $resourcesDir"
}
Write-Host "[2/5] Tim thay qb-core: $($qbCoreDir.FullName)" -ForegroundColor Cyan

# 3. Patch qb-core/server/functions.lua -> QBCore.Functions.GetIdentifier
$functionsPath = Join-Path $qbCoreDir.FullName 'server\functions.lua'
if (-not (Test-Path -LiteralPath $functionsPath)) {
    throw "Khong tim thay $functionsPath"
}

$funcContent = Get-Content -LiteralPath $functionsPath -Raw -Encoding UTF8
if ($funcContent -notmatch "exports\['dfive_bridge'\]:GetPlayerLicense") {
    Copy-Item -LiteralPath $functionsPath -Destination "$functionsPath.bak" -Force

    $pattern = '(?ms)function\s+QBCore\.Functions\.GetIdentifier\s*\([^)]*\).*?^\s*end\r?$'
    $replacement = @'
function QBCore.Functions.GetIdentifier(source, idtype)
    if GetConvarInt('sv_fxdkMode', 0) == 1 then return 'license:fxdk' end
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
            print(string.format('^3[QBCore][DFive] dfive_bridge GetPlayerLicense returned nil/err for src=%s (ok=%s, val=%s)^0', tostring(source), tostring(ok), tostring(dfiveLic)))
        else
            print(string.format('^1[QBCore][DFive] dfive_bridge state=%s (chua started truoc qb-core!)^0', tostring(GetResourceState('dfive_bridge'))))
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
        Write-Warning "Khong match tu dong duoc function QBCore.Functions.GetIdentifier trong $functionsPath - hay kiem tra thu cong!"
    }
} else {
    Write-Host "  [SKIP] server\functions.lua da co tich hop dfive_bridge." -ForegroundColor Yellow
}

# 4. Replace direct GetPlayerIdentifierByType(src, 'license'/'license2') in qb-core & qb-multicharacter
Write-Host "[3/5] Quet va chuyen GetPlayerIdentifierByType(..., 'license') -> QBCore.Functions.GetIdentifier(...)..." -ForegroundColor Cyan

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
        Write-Host "  [OK] $($file.Name) khong goi truc tiep GetPlayerIdentifierByType." -ForegroundColor Gray
    }
}

# 5. Check server.cfg load order (ensure dfive_bridge before ensure qb-core)
Write-Host "[4/5] Kiem tra thu tu ensure trong server.cfg..." -ForegroundColor Cyan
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
        Write-Warning "Khong thay dong 'ensure qb-core' trong $serverCfg - hay tu dam bao 'ensure dfive_bridge' nam truoc 'ensure qb-core'."
    }
} else {
    Write-Warning "Khong tim thay $serverCfg"
}

Write-Host "[5/5] Hoan tat! Hay RESTART FXServer va bam CHOI NGAY tu DFive Launcher (khong bam Thu ket noi lai khi ve het han)." -ForegroundColor Green
