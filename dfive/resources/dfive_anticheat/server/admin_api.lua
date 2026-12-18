-- ============================================================================
-- Internal Loopback Admin API Client (127.0.0.1:40120 ONLY — never public)
-- Includes append-only local JSONL fallback if DFive Admin API is offline.
-- ============================================================================

DFiveAC = DFiveAC or {}
local AdminApi = {}
DFiveAC.AdminApi = AdminApi

DFiveAC.Sessions = DFiveAC.Sessions or {}
DFiveAC.OffenseCounts = DFiveAC.OffenseCounts or {}

local function CollectIdentifiers(src)
    local ids = {
        license = nil,
        discord = nil,
        steam = nil,
        fivem = nil,
        hwid_hash = nil
    }
    if not src or src <= 0 then return ids end

    for i = 0, GetNumPlayerIdentifiers(src) - 1 do
        local id = GetPlayerIdentifier(src, i)
        if id then
            if id:sub(1, 8) == 'license:' then ids.license = id
            elseif id:sub(1, 8) == 'discord:' then ids.discord = id:sub(9)
            elseif id:sub(1, 6) == 'steam:' then ids.steam = id
            elseif id:sub(1, 6) == 'fivem:' then ids.fivem = id
            end
        end
    end

    -- Derive privacy-preserving HWID hash from player hardware tokens
    local tokens = {}
    local numTokens = GetNumPlayerTokens(src) or 0
    for i = 0, numTokens - 1 do
        local t = GetPlayerToken(src, i)
        if t then tokens[#tokens + 1] = t end
    end
    if #tokens > 0 then
        table.sort(tokens)
        ids.hwid_hash = DFiveAC.Crypto.Sha256Hex(table.concat(tokens, '|')):sub(1, 32)
    end

    return ids
end

AdminApi.CollectIdentifiers = CollectIdentifiers

local function AppendFallbackLog(record)
    local resName = GetCurrentResourceName()
    local dateStr = os.date('!%Y-%m-%d', os.time() + (DFiveAC.Config.TimezoneOffsetHours * 3600))
    local relPath = (DFiveAC.Config.AdminApi.FallbackLogDir or 'logs') .. '/ac_fallback_' .. dateStr .. '.jsonl'
    local existing = LoadResourceFile(resName, relPath) or ''
    local line = json.encode(record) .. '\n'
    SaveResourceFile(resName, relPath, existing .. line, -1)
end

local function InternalRequest(method, path, bodyTable, cb)
    local cfg = DFiveAC.Config.AdminApi
    if not cfg.Enabled then
        if cb then cb(0, nil) end
        return
    end

    local url = (cfg.BaseUrl or 'http://127.0.0.1:40120'):gsub('/+$', '') .. path
    local headers = {
        ['Content-Type'] = 'application/json',
        ['X-DFive-Internal-Key'] = cfg.InternalKey or ''
    }
    local payload = bodyTable and json.encode(bodyTable) or ''

    PerformHttpRequest(url, function(statusCode, responseText)
        local parsed = nil
        if responseText and #responseText > 0 then
            local ok, res = pcall(json.decode, responseText)
            if ok then parsed = res end
        end
        if cb then cb(statusCode, parsed) end
    end, method, payload, headers)
end

function AdminApi.CheckBan(accountId, hwidHash, cb)
    local q = ('/api/internal/ac/bans?account_id=%s&hwid_hash=%s'):format(
        tostring(accountId or ''),
        tostring(hwidHash or '')
    )
    InternalRequest('GET', q, nil, function(status, data)
        if status == 200 and type(data) == 'table' then
            cb(true, data)
        else
            cb(false, nil)
        end
    end)
end

-- Unified incident reporter: writes to Admin API (or fallback JSONL), triggers Discord, and applies tiered action
function AdminApi.ReportIncident(src, opts)
    opts = opts or {}
    local session = DFiveAC.Sessions[src] or {}
    local ids = CollectIdentifiers(src)
    local ped = (src and src > 0) and GetPlayerPed(src) or 0
    local coords = (ped and ped ~= 0) and GetEntityCoords(ped) or vector3(0.0, 0.0, 0.0)
    local ping = (src and src > 0) and GetPlayerPing(src) or 0

    local offenseKey = tostring(session.account_id or ids.license or src)
    DFiveAC.OffenseCounts[offenseKey] = (DFiveAC.OffenseCounts[offenseKey] or 0) + 1

    local requestedAction = opts.action or 'FLAGGED' -- 'FLAGGED' | 'KICKED' | 'BANNED'
    local effectiveAction = requestedAction
    if DFiveAC.Config.LogOnlyMode then
        effectiveAction = 'FLAGGED'
    end

    local banId = opts.ban_id
    if effectiveAction == 'BANNED' and not banId then
        banId = 'DFB-' .. string.upper(DFiveAC.Crypto.RandomHex(4))
    end

    local record = {
        server_id = src,
        character_name = (src and src > 0) and DFiveAC.Bridge:GetCharacterName(src) or (opts.character_name or 'Unknown'),
        account_id = session.account_id or opts.account_id or 0,
        username = session.username or opts.username or GetPlayerName(src) or 'Unknown',
        category = opts.category or 'GENERAL',
        severity = opts.severity or 'MEDIUM', -- LOW | MEDIUM | HIGH | CRITICAL
        action_taken = effectiveAction,
        ban_id = banId,
        duration = opts.duration or (effectiveAction == 'BANNED' and 'Permanent' or nil),
        reason = opts.reason or 'Suspicious activity detected',
        evidence = opts.evidence or {},
        coords = { x = math.floor(coords.x * 100) / 100, y = math.floor(coords.y * 100) / 100, z = math.floor(coords.z * 100) / 100 },
        ping = ping,
        identifiers = ids,
        hwid_hash = ids.hwid_hash or session.hwid_hash,
        hwid_evasion = session.hwid_evasion == true or opts.hwid_evasion == true,
        offense_count = DFiveAC.OffenseCounts[offenseKey],
        queue_flag = (effectiveAction == 'FLAGGED'),
        timestamp_utc = os.time()
    }

    -- 1. Push to loopback DFive Admin API (fallback to immutable local JSONL if offline)
    InternalRequest('POST', '/api/internal/ac/log', record, function(status)
        if status < 200 or status >= 300 then
            AppendFallbackLog(record)
        end
    end)

    -- 2. Send Dual Discord Webhooks (Staff Detailed + Public Ban-Wall for bans/kicks)
    if DFiveAC.Discord then
        DFiveAC.Discord.NotifyIncident(record)
    end

    -- 3. Execute enforcement (if not LogOnlyMode)
    if not DFiveAC.Config.LogOnlyMode and src and src > 0 then
        if effectiveAction == 'KICKED' then
            DropPlayer(src, ('[DFive Anti-Cheat] Kết nối bị ngắt: %s'):format(record.reason))
        elseif effectiveAction == 'BANNED' then
            -- Persist account ban via internal Admin API (never hard-ban HWID on first offense)
            InternalRequest('POST', '/api/internal/ac/action', {
                action = 'ban',
                account_id = record.account_id,
                username = record.username,
                ban_id = banId,
                reason = record.reason,
                banned_by = 'DFiveAC',
                hwid_flag = record.hwid_evasion
            })
            DropPlayer(src, ('[DFive Anti-Cheat] Tài khoản đã bị khóa (%s): %s'):format(banId, record.reason))
        end
    end
end

-- Poll pending remote admin actions (Kick / Ban / Unban) initiated from Web DFive Admin (localhost:40120)
CreateThread(function()
    while true do
        Wait(DFiveAC.Config.AdminApi.ActionPollIntervalMs or 4000)
        if DFiveAC.Config.AdminApi.Enabled then
            InternalRequest('GET', '/api/internal/ac/action?pending=1', nil, function(status, data)
                if status == 200 and type(data) == 'table' and type(data.actions) == 'table' then
                    for _, act in ipairs(data.actions) do
                        local targetSrc = tonumber(act.server_id)
                        if not targetSrc and act.account_id then
                            for sid, sess in pairs(DFiveAC.Sessions) do
                                if tostring(sess.account_id) == tostring(act.account_id) then
                                    targetSrc = sid
                                    break
                                end
                            end
                        end

                        if targetSrc and GetPlayerName(targetSrc) then
                            if act.action == 'kick' then
                                DropPlayer(targetSrc, ('[DFive Admin] %s'):format(act.reason or 'Kicked by administrator'))
                            elseif act.action == 'ban' then
                                DropPlayer(targetSrc, ('[DFive Admin] Tài khoản bị khóa (%s): %s'):format(act.ban_id or 'ADMIN', act.reason or 'Banned'))
                            end
                        end
                    end
                end
            end)
        end
    end
end)
