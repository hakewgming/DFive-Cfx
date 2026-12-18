-- ============================================================================
-- Dual Discord Webhook System (SERVER-ONLY — Rate-Limited Queue + HTTP 429 Backoff)
-- 1. Staff Detailed Webhook: full technical evidence, identifiers, coords, ping, HWID evasion
-- 2. Public Ban-Wall Webhook: sanitized deterrence announcement (NO IPs, NO session tokens)
-- ============================================================================

DFiveAC = DFiveAC or {}
local Discord = {}
DFiveAC.Discord = Discord

local webhookQueue = {}
local isProcessing = false

local SEVERITY_COLORS = {
    LOW      = 3447003,  -- Blue
    MEDIUM   = 16753920, -- Orange
    HIGH     = 15158332, -- Red
    CRITICAL = 10038562  -- Dark Crimson
}

local function FormatVietnamTime(utcEpoch)
    local offset = (DFiveAC.Config.TimezoneOffsetHours or 7) * 3600
    return os.date('!%d/%m/%Y %H:%M:%S (UTC+7)', (utcEpoch or os.time()) + offset)
end

local function Truncate(str, maxLen)
    str = tostring(str or '')
    if #str > maxLen then
        return str:sub(1, maxLen - 3) .. '...'
    end
    return str
end

local function EnqueueWebhook(url, payload)
    if not url or url == '' then return end
    if #webhookQueue >= 120 then
        table.remove(webhookQueue, 1) -- prevent unbounded memory growth under attack
    end
    webhookQueue[#webhookQueue + 1] = { url = url, payload = payload, retries = 0 }
end

local function ProcessQueue()
    if isProcessing then return end
    isProcessing = true

    CreateThread(function()
        while #webhookQueue > 0 do
            local item = table.remove(webhookQueue, 1)
            local done = false
            local retryAfterMs = 0

            PerformHttpRequest(item.url, function(statusCode, body, headers)
                if statusCode == 429 then
                    local waitSec = 2
                    if body and #body > 0 then
                        local ok, parsed = pcall(json.decode, body)
                        if ok and parsed and parsed.retry_after then
                            waitSec = tonumber(parsed.retry_after) or 2
                        end
                    end
                    retryAfterMs = math.ceil(waitSec * 1000) + 250
                    if item.retries < 3 then
                        item.retries = item.retries + 1
                        table.insert(webhookQueue, 1, item)
                    end
                end
                done = true
            end, 'POST', json.encode(item.payload), { ['Content-Type'] = 'application/json' })

            local waited = 0
            while not done and waited < 10000 do
                Wait(50)
                waited = waited + 50
            end

            if retryAfterMs > 0 then
                Wait(retryAfterMs)
            else
                Wait(DFiveAC.Config.Discord.MinSpacingMs or 1100)
            end
        end
        isProcessing = false
    end)
end

function Discord.NotifyIncident(record)
    local cfg = DFiveAC.Config.Discord
    local ids = record.identifiers or {}
    local vnTime = FormatVietnamTime(record.timestamp_utc)
    local discordMention = ids.discord and ('<@%s> (`%s`)'):format(ids.discord, ids.discord) or 'N/A'

    -- 1. Staff Detailed Webhook (all incidents: FLAGGED / KICKED / BANNED)
    if cfg.StaffWebhook and cfg.StaffWebhook ~= '' then
        local evidenceStr = Truncate(json.encode(record.evidence or {}), 900)
        local coordsStr = record.coords and ('`%.2f, %.2f, %.2f`'):format(record.coords.x or 0, record.coords.y or 0, record.coords.z or 0) or 'N/A'
        local hwidStatus = record.hwid_evasion and '⚠️ **TRÙNG HWID (Nghi vấn Ban-Evasion)**' or 'Bình thường'

        local staffEmbed = {
            username = 'DFive Anti-Cheat [Staff]',
            embeds = { {
                title = ('[%s] %s — %s'):format(record.action_taken or 'FLAGGED', record.category or 'AC', record.severity or 'MEDIUM'),
                color = SEVERITY_COLORS[record.severity] or 16753920,
                fields = {
                    {
                        name = 'Người chơi & Tài khoản',
                        value = ('**Nhân vật:** %s (ID: `%s`)\n**dfive_auth:** `%s` (Account ID: `%s`)\n**Discord:** %s'):format(
                            record.character_name or 'Unknown',
                            tostring(record.server_id or 0),
                            record.username or 'Unknown',
                            tostring(record.account_id or 0),
                            discordMention
                        ),
                        inline = false
                    },
                    {
                        name = 'Định danh (Identifiers)',
                        value = ('**License:** `%s`\n**Steam:** `%s`\n**FiveM:** `%s`\n**HWID Hash:** `%s` (%s)'):format(
                            ids.license or 'N/A',
                            ids.steam or 'N/A',
                            ids.fivem or 'N/A',
                            record.hwid_hash or 'N/A',
                            hwidStatus
                        ),
                        inline = false
                    },
                    {
                        name = 'Xử lý & Thông số',
                        value = ('**Hành động:** `%s`%s\n**Lý do:** %s\n**Tọa độ:** %s | **Ping:** `%dms` | **Tái phạm:** `%d`'):format(
                            record.action_taken or 'FLAGGED',
                            record.ban_id and (' (Ban ID: `' .. record.ban_id .. '`, Thời hạn: `' .. (record.duration or 'Permanent') .. '`)') or '',
                            Truncate(record.reason, 220),
                            coordsStr,
                            tonumber(record.ping) or 0,
                            tonumber(record.offense_count) or 1
                        ),
                        inline = false
                    },
                    {
                        name = 'Bằng chứng kỹ thuật (Evidence)',
                        value = '```json\n' .. evidenceStr .. '\n```',
                        inline = false
                    }
                },
                footer = {
                    text = ('%s • %s'):format(cfg.ServerName or 'DFive', vnTime)
                }
            } }
        }

        if record.screenshot_url and record.screenshot_url ~= '' then
            staffEmbed.embeds[1].image = { url = record.screenshot_url }
        end

        EnqueueWebhook(cfg.StaffWebhook, staffEmbed)
    end

    -- 2. Public Ban-Wall Webhook (ONLY sanitized KICKED/BANNED deterrence — ZERO IPs/tokens/raw payloads)
    if cfg.PublicBanWallWebhook and cfg.PublicBanWallWebhook ~= '' and (record.action_taken == 'BANNED' or record.action_taken == 'KICKED') then
        local publicMention = ids.discord and ('<@%s>'):format(ids.discord) or 'Không liên kết'
        local publicEmbed = {
            username = 'DFive Security — Ban Wall',
            embeds = { {
                title = record.action_taken == 'BANNED' and '🛡️ XỬ LÝ VI PHẠM — KHÓA TÀI KHOẢN' or '⚠️ CẢNH CÁO — NGẮT KẾT NỐI',
                color = record.action_taken == 'BANNED' and 15158332 or 16753920,
                fields = {
                    { name = 'Tài khoản / Nhân vật', value = ('**%s** (`%s`)'):format(record.character_name or 'Player', record.username or 'N/A'), inline = true },
                    { name = 'Discord', value = publicMention, inline = true },
                    { name = 'Loại vi phạm', value = ('`%s`'):format(record.category or 'ANTI_CHEAT'), inline = true },
                    { name = 'Hình phạt', value = record.action_taken == 'BANNED' and ('Khóa tài khoản (`%s`)'):format(record.duration or 'Permanent') or 'Ngắt kết nối (Kick)', inline = true },
                    { name = 'Mã xử lý (Ban ID)', value = ('`%s`'):format(record.ban_id or 'N/A'), inline = true },
                    { name = 'Thời gian', value = vnTime, inline = true }
                },
                footer = {
                    text = (cfg.ServerName or 'DFive') .. ' • Hệ thống bảo vệ DFive Anti-Cheat'
                }
            } }
        }

        EnqueueWebhook(cfg.PublicBanWallWebhook, publicEmbed)
    end

    ProcessQueue()
end
