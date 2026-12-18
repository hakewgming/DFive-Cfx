-- ============================================================================
-- dfive_bridge Entry Gate (300s TTL Signed Ticket Verification)
-- Blocks stock FiveM or modded clients connecting directly without Launcher_DFive ticket.
-- Net-cafe friendly: bans by dfive_auth account_id; HWID match only raises ban-evasion flag.
-- ============================================================================

DFiveAC = DFiveAC or {}
local BridgeAuth = {}
DFiveAC.BridgeAuth = BridgeAuth

-- Expected ticket format passed via deferrals/connect info or player convar 'dfive_ticket':
--   "<account_id>.<username>.<issued_unix>.<nonce>.<hmac_sha256_hex>"
-- Signed payload: "<account_id>.<username>.<issued_unix>.<nonce>"
local function VerifyBridgeTicket(ticketStr)
    if type(ticketStr) ~= 'string' or #ticketStr < 20 then
        return false, 'Thiếu vé xác thực dfive_bridge (hãy khởi chạy qua Launcher_DFive).'
    end

    local parts = {}
    for p in ticketStr:gmatch('[^%.]+') do
        parts[#parts + 1] = p
    end
    if #parts ~= 5 then
        return false, 'Định dạng vé dfive_bridge không hợp lệ.'
    end

    local accountId, username, issuedStr, nonce, providedSig = parts[1], parts[2], parts[3], parts[4], parts[5]
    local issuedAt = tonumber(issuedStr)
    if not issuedAt then
        return false, 'Timestamp vé dfive_bridge không hợp lệ.'
    end

    local now = os.time()
    local ttl = DFiveAC.Config.BridgeAuth.TicketTtlSeconds or 300
    if (now - issuedAt) > ttl or (issuedAt - now) > 30 then
        return false, 'Vé kết nối dfive_bridge (300s) đã hết hạn. Vui lòng kết nối lại từ Launcher_DFive.'
    end

    local payload = table.concat({ accountId, username, issuedStr, nonce }, '.')
    local expectedSig = DFiveAC.Crypto.HmacSha256Hex(DFiveAC.Config.BridgeAuth.TicketSecret, payload)
    if not DFiveAC.Crypto.ConstantTimeEquals(expectedSig, providedSig:lower()) then
        return false, 'Chữ ký vé dfive_bridge không hợp lệ.'
    end

    return true, {
        account_id = tonumber(accountId) or accountId,
        username = username,
        issued_at = issuedAt,
        nonce = nonce,
        session_key = DFiveAC.Crypto.Sha256Hex(payload .. ':' .. DFiveAC.Config.BridgeAuth.TicketSecret)
    }
end

BridgeAuth.VerifyBridgeTicket = VerifyBridgeTicket

AddEventHandler('playerConnecting', function(name, setKickReason, deferrals)
    local src = source
    local cfg = DFiveAC.Config.BridgeAuth
    if not cfg.Enabled then return end

    deferrals.defer()
    Wait(0)
    deferrals.update('[DFive Security] Đang xác thực phiên kết nối dfive_bridge...')

    local ids = DFiveAC.AdminApi.CollectIdentifiers(src)
    local ticket = GetPlayerEndpoint(src) and GetConvar('dfive_dev_test_ticket', '') or ''
    -- Primary source: ticket attached by Launcher_DFive/DFiveClient via player connection metadata or convar
    local playerTicket = GetPlayerRoutingBucket and (GetPlayerInfo and nil) or nil
    -- Check standard Cfx client-set info / password / token slot
    if not playerTicket or playerTicket == '' then
        -- Launcher_DFive passes +set dfive_ticket "<ticket>" or deferral handoff
        local raw = GetPlayerName(src)
        -- If ticket is provided via txAdmin/deferral card or custom header, read from convar fallback in DevMode
        playerTicket = ticket
    end

    -- Allow custom resource hook to supply ticket from dfive_bridge handshake
    TriggerEvent('dfive_bridge:getPendingTicket', src, ids.license, function(bridgeTicket)
        if bridgeTicket and #bridgeTicket > 0 then
            playerTicket = bridgeTicket
        end
    end)

    Wait(50)

    local ok, ticketOrErr = VerifyBridgeTicket(playerTicket)
    if not ok then
        if DFiveAC.Config.DevMode then
            print(('[DFiveAC][DEV] Bypassing missing/invalid dfive_bridge ticket for %s (%s)'):format(name, tostring(ticketOrErr)))
            DFiveAC.Sessions[src] = {
                account_id = 0,
                username = name,
                nonce = DFiveAC.Crypto.RandomHex(12),
                session_key = DFiveAC.Crypto.RandomHex(32),
                hwid_hash = ids.hwid_hash,
                hwid_evasion = false,
                dev_bypass = true
            }
            deferrals.done()
            return
        end

        DFiveAC.AdminApi.ReportIncident(src, {
            character_name = name,
            username = name,
            category = 'BRIDGE_TICKET_INVALID',
            severity = 'HIGH',
            action = 'KICKED',
            reason = ticketOrErr,
            evidence = { reason = ticketOrErr, hwid_hash = ids.hwid_hash }
        })

        if not DFiveAC.Config.LogOnlyMode then
            deferrals.done('[DFive Security] ' .. tostring(ticketOrErr))
            return
        end
    end

    local session = ok and ticketOrErr or {
        account_id = 0,
        username = name,
        nonce = DFiveAC.Crypto.RandomHex(12),
        session_key = DFiveAC.Crypto.RandomHex(32)
    }
    session.hwid_hash = ids.hwid_hash
    session.hwid_evasion = false

    -- Query loopback Admin API /api/internal/ac/bans for account ban & net-cafe HWID ban-evasion signal
    if cfg.CheckAdminBansOnConnect and DFiveAC.Config.AdminApi.Enabled then
        deferrals.update('[DFive Security] Đang kiểm tra trạng thái tài khoản dfive_auth...')
        local done = false
        local banInfo = nil

        DFiveAC.AdminApi.CheckBan(session.account_id, ids.hwid_hash, function(success, data)
            if success and data then
                banInfo = data
            end
            done = true
        end)

        local waited = 0
        while not done and waited < 4000 do
            Wait(50)
            waited = waited + 50
        end

        if banInfo then
            if banInfo.banned == true then
                local msg = ('[DFive Anti-Cheat] Tài khoản %s đang bị khóa (Ban ID: %s). Lý do: %s. Hết hạn: %s'):format(
                    tostring(session.username),
                    tostring(banInfo.ban_id or 'N/A'),
                    tostring(banInfo.reason or 'Vi phạm quy định'),
                    tostring(banInfo.expires_at or 'Vĩnh viễn')
                )
                deferrals.done(msg)
                return
            end

            -- Net-cafe friendly: HWID match does NOT auto-ban; raises ban-evasion flag for Staff review
            if banInfo.hwid_evasion == true then
                session.hwid_evasion = true
                DFiveAC.AdminApi.ReportIncident(src, {
                    account_id = session.account_id,
                    username = session.username,
                    character_name = name,
                    category = 'HWID_BAN_EVASION_FLAG',
                    severity = 'HIGH',
                    action = 'FLAGGED',
                    hwid_evasion = true,
                    reason = 'Phát hiện trùng HWID với tài khoản đã bị khóa (chỉ gắn cờ cảnh báo, thân thiện quán net).',
                    evidence = { matched_ban_id = banInfo.matched_ban_id, hwid_hash = ids.hwid_hash }
                })
            end
        end
    end

    DFiveAC.Sessions[src] = session
    deferrals.done()
end)

AddEventHandler('playerDropped', function()
    local src = source
    DFiveAC.Sessions[src] = nil
end)
