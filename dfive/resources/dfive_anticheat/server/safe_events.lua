-- ============================================================================
-- Safe Events, Session-Scoped Event Tokenization & Honeypot Traps
-- Inspired by ReaperAC & FiveGuard: rotates per-player event nonces, enforces
-- server-side distance/job/alive/cooldown/amount validation, and traps menu scanners.
-- ============================================================================

DFiveAC = DFiveAC or {}
local SafeEvents = {}
DFiveAC.SafeEvents = SafeEvents

local playerNonces = {}   -- [src] = { current = hex, previous = hex, rotatedAt = ms }
local cooldowns = {}      -- [src][eventName] = lastMs

local function EnsureNonce(src)
    local now = GetGameTimer()
    local entry = playerNonces[src]
    if not entry then
        entry = {
            current = DFiveAC.Crypto.RandomHex(16),
            previous = nil,
            rotatedAt = now
        }
        playerNonces[src] = entry
        TriggerClientEvent('dfive_ac:syncToken', src, entry.current)
    elseif (now - entry.rotatedAt) >= (DFiveAC.Config.SafeEvents.TokenRotateIntervalMs or 300000) then
        entry.previous = entry.current
        entry.current = DFiveAC.Crypto.RandomHex(16)
        entry.rotatedAt = now
        TriggerClientEvent('dfive_ac:syncToken', src, entry.current)
    end
    return entry
end

function SafeEvents.SyncPlayerToken(src)
    EnsureNonce(src)
end

-- Register a protected server event that requires a valid session token + server-side policy checks.
-- opts = {
--   maxDistance = number (optional, requires targetCoords or fixedCoords),
--   fixedCoords = vector3 (optional),
--   allowedJobs = { police = true, ambulance = true } (optional),
--   requireAdmin = boolean (optional),
--   requireAlive = boolean (optional),
--   cooldownMs = number (optional),
--   maxAmount = number (optional, validates numeric arg at amountArgIndex),
--   amountArgIndex = number (default 1)
-- }
function SafeEvents.Register(eventName, opts, handler)
    opts = opts or {}
    RegisterNetEvent(eventName, function(clientToken, ...)
        local src = source
        local args = { ... }

        -- 1. Validate session-scoped rotating token
        local entry = playerNonces[src]
        local tokenValid = entry and (
            DFiveAC.Crypto.ConstantTimeEquals(clientToken, entry.current) or
            (entry.previous and DFiveAC.Crypto.ConstantTimeEquals(clientToken, entry.previous))
        )

        if not tokenValid then
            DFiveAC.AdminApi.ReportIncident(src, {
                category = 'SAFE_EVENT_INVALID_TOKEN',
                severity = 'CRITICAL',
                action = 'KICKED',
                reason = ('Gọi sự kiện nhạy cảm "%s" không có token phiên hợp lệ (nghi vấn Lua executor).'):format(eventName),
                evidence = { event = eventName, args_count = #args }
            })
            return
        end

        -- 2. Cooldown check
        local cd = opts.cooldownMs or DFiveAC.Config.SafeEvents.DefaultCooldownMs or 750
        cooldowns[src] = cooldowns[src] or {}
        local now = GetGameTimer()
        if cooldowns[src][eventName] and (now - cooldowns[src][eventName]) < cd then
            DFiveAC.AdminApi.ReportIncident(src, {
                category = 'SAFE_EVENT_RATE_LIMIT',
                severity = 'MEDIUM',
                action = 'FLAGGED',
                reason = ('Spam sự kiện "%s" vượt cooldown (%dms).'):format(eventName, cd),
                evidence = { event = eventName, delta_ms = now - cooldowns[src][eventName] }
            })
            return
        end
        cooldowns[src][eventName] = now

        -- 3. Admin / Job permission check
        if opts.requireAdmin and not DFiveAC.Bridge:HasAdminPermission(src) then
            DFiveAC.AdminApi.ReportIncident(src, {
                category = 'SAFE_EVENT_UNAUTHORIZED_ADMIN',
                severity = 'CRITICAL',
                action = 'BANNED',
                reason = ('Kích hoạt sự kiện quản trị "%s" trái phép.'):format(eventName),
                evidence = { event = eventName }
            })
            return
        end

        if opts.allowedJobs then
            local jobName = DFiveAC.Bridge:GetJob(src)
            if not opts.allowedJobs[jobName] and not DFiveAC.Bridge:HasAdminPermission(src) then
                DFiveAC.AdminApi.ReportIncident(src, {
                    category = 'SAFE_EVENT_JOB_MISMATCH',
                    severity = 'HIGH',
                    action = 'FLAGGED',
                    reason = ('Gọi sự kiện "%s" với nghề không hợp lệ (%s).'):format(eventName, tostring(jobName)),
                    evidence = { event = eventName, job = jobName }
                })
                return
            end
        end

        -- 4. Alive/dead state check
        if opts.requireAlive and DFiveAC.Bridge:IsDead(src) then
            DFiveAC.AdminApi.ReportIncident(src, {
                category = 'SAFE_EVENT_DEAD_TRIGGER',
                severity = 'MEDIUM',
                action = 'FLAGGED',
                reason = ('Gọi sự kiện "%s" khi nhân vật đang tử vong/bất tỉnh.'):format(eventName),
                evidence = { event = eventName }
            })
            return
        end

        -- 5. Server-side distance check
        if opts.maxDistance and opts.fixedCoords then
            local ped = GetPlayerPed(src)
            if ped and ped ~= 0 then
                local dist = #(GetEntityCoords(ped) - opts.fixedCoords)
                if dist > opts.maxDistance then
                    DFiveAC.AdminApi.ReportIncident(src, {
                        category = 'SAFE_EVENT_DISTANCE',
                        severity = 'HIGH',
                        action = 'FLAGGED',
                        reason = ('Gọi sự kiện "%s" ngoài khoảng cách cho phép (%.1fm > %.1fm).'):format(eventName, dist, opts.maxDistance),
                        evidence = { event = eventName, distance = dist, max_distance = opts.maxDistance }
                    })
                    return
                end
            end
        end

        -- 6. Numeric amount sanity check (never trust unbounded money/item counts from client)
        if opts.maxAmount then
            local idx = opts.amountArgIndex or 1
            local amt = tonumber(args[idx])
            if not amt or amt <= 0 or amt > opts.maxAmount then
                DFiveAC.AdminApi.ReportIncident(src, {
                    category = 'SAFE_EVENT_ECONOMY_ABUSE',
                    severity = 'HIGH',
                    action = 'FLAGGED',
                    reason = ('Tham số số lượng bất thường ở "%s": %s (giới hạn %s).'):format(eventName, tostring(args[idx]), tostring(opts.maxAmount)),
                    evidence = { event = eventName, amount = args[idx], max_amount = opts.maxAmount }
                })
                return
            end
        end

        handler(src, table.unpack(args))
    end)
end

exports('RegisterSafeEvent', function(eventName, opts, handler)
    SafeEvents.Register(eventName, opts, handler)
end)

-- Register Honeypot Traps (100% certain menu-scanner/trigger cheat → instant kick/ban)
local function InitHoneypots()
    for _, trapEvent in ipairs(DFiveAC.Config.SafeEvents.HoneypotEvents or {}) do
        RegisterNetEvent(trapEvent, function(...)
            local src = source
            local payload = { ... }
            DFiveAC.AdminApi.ReportIncident(src, {
                category = 'HONEYPOT_EVENT_TRIGGERED',
                severity = 'CRITICAL',
                action = DFiveAC.Config.SafeEvents.HoneypotAutoKick and 'BANNED' or 'FLAGGED',
                reason = ('Kích hoạt bẫy sự kiện giả (Honeypot): %s'):format(trapEvent),
                evidence = { event = trapEvent, payload = payload }
            })
        end)
    end
end

InitHoneypots()

-- Rotate tokens periodically for all online players
CreateThread(function()
    while true do
        Wait(60000)
        for _, sid in ipairs(GetPlayers()) do
            local src = tonumber(sid)
            if src then EnsureNonce(src) end
        end
    end
end)

AddEventHandler('playerDropped', function()
    local src = source
    playerNonces[src] = nil
    cooldowns[src] = nil
end)
