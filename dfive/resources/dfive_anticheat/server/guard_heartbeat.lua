-- ============================================================================
-- C++ dfive-guard Heartbeat Challenge-Response Coordinator
-- Sends random nonce periodically -> client invokes dfive_guard_challenge ->
-- returns HMAC-SHA256 signed response with module digest & anomaly flags.
-- ============================================================================

DFiveAC = DFiveAC or {}
local GuardHB = {}
DFiveAC.GuardHeartbeat = GuardHB

local pendingChallenges = {} -- [src] = { nonce, sentAt, missed }

RegisterNetEvent('dfive_ac:guardHeartbeatReply', function(responseStr)
    local src = source
    local st = pendingChallenges[src]
    if not st or not st.nonce then return end
    if type(responseStr) ~= 'string' then return end

    -- Expected format from DFiveGuard.cpp:
    -- "dfive-guard-v1|<nonce>|<digest>|<anomalies>|<pid>|<scans>|<hmac_hex>"
    local parts = {}
    for p in responseStr:gmatch('[^|]+') do
        parts[#parts + 1] = p
    end

    if #parts ~= 7 or parts[1] ~= 'dfive-guard-v1' then
        DFiveAC.AdminApi.ReportIncident(src, {
            category = 'GUARD_HEARTBEAT_MALFORMED',
            severity = 'HIGH',
            action = DFiveAC.Config.DevMode and 'FLAGGED' or 'KICKED',
            reason = 'Phản hồi heartbeat dfive-guard sai định dạng (nghi vấn client giả mạo).',
            evidence = { raw_len = #responseStr }
        })
        return
    end

    local nonce, digest, anomalies, pid, scans, providedSig = parts[2], parts[3], parts[4], parts[5], parts[6], parts[7]
    if nonce ~= st.nonce then return end

    local payload = table.concat({ parts[1], nonce, digest, anomalies, pid, scans }, '|')
    local expectedSig = DFiveAC.Crypto.HmacSha256Hex(DFiveAC.Config.GuardHeartbeat.HmacKey, payload)

    if not DFiveAC.Crypto.ConstantTimeEquals(expectedSig, providedSig:lower()) then
        DFiveAC.AdminApi.ReportIncident(src, {
            category = 'GUARD_HEARTBEAT_BAD_SIGNATURE',
            severity = 'CRITICAL',
            action = DFiveAC.Config.DevMode and 'FLAGGED' or 'KICKED',
            reason = 'Sai chữ ký HMAC của dfive-guard (client bị can thiệp hoặc không dùng DFive Client).',
            evidence = { digest = digest, anomalies = anomalies, pid = pid }
        })
        return
    end

    st.nonce = nil
    st.missed = 0

    -- Check if C++ scanner detected injected DLLs, blocked ASI plugins, or anti-dump inline hooks
    if anomalies and anomalies ~= 'none' then
        local action = (DFiveAC.Config.GuardHeartbeat.KickOnTamper and not DFiveAC.Config.DevMode) and 'KICKED' or 'FLAGGED'
        DFiveAC.AdminApi.ReportIncident(src, {
            category = 'GUARD_MODULE_OR_HOOK_TAMPER',
            severity = 'CRITICAL',
            action = action,
            reason = ('dfive-guard phát hiện bất thường tiến trình/DLL/hook: %s'):format(anomalies),
            evidence = { anomalies = anomalies, module_digest = digest, pid = pid, scans = scans }
        })
    end
end)

CreateThread(function()
    while true do
        local cfg = DFiveAC.Config.GuardHeartbeat
        Wait(cfg.IntervalMs or 30000)

        if cfg.Enabled then
            local now = GetGameTimer()
            for _, sid in ipairs(GetPlayers()) do
                local src = tonumber(sid)
                if src and not DFiveAC.Bridge:HasAdminPermission(src) then
                    local st = pendingChallenges[src]
                    if not st then
                        st = { nonce = nil, sentAt = 0, missed = 0 }
                        pendingChallenges[src] = st
                    end

                    -- Check if previous challenge timed out
                    if st.nonce and (now - st.sentAt) >= (cfg.TimeoutMs or 15000) then
                        st.missed = st.missed + 1
                        if st.missed >= (cfg.MaxMissedHeartbeats or 2) then
                            DFiveAC.AdminApi.ReportIncident(src, {
                                category = 'GUARD_HEARTBEAT_TIMEOUT',
                                severity = 'HIGH',
                                action = DFiveAC.Config.DevMode and 'FLAGGED' or 'KICKED',
                                reason = ('Mất tín hiệu heartbeat từ dfive-guard (%d lần liên tiếp).'):format(st.missed),
                                evidence = { missed = st.missed }
                            })
                        end
                    end

                    -- Issue fresh challenge nonce
                    local nonce = DFiveAC.Crypto.RandomHex(16)
                    st.nonce = nonce
                    st.sentAt = now
                    TriggerClientEvent('dfive_ac:guardChallenge', src, nonce)
                end
            end
        end
    end
end)

AddEventHandler('playerDropped', function()
    pendingChallenges[source] = nil
end)
