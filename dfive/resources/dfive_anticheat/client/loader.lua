-- ============================================================================
-- DFive Anti-Dump Dynamic In-Memory Client Loader & Safe Event Trigger
-- Idle resmon cost: ~0.00ms (event-driven, zero per-frame loops).
-- ============================================================================

local currentSessionToken = nil

RegisterNetEvent('dfive_ac:syncToken', function(token)
    if type(token) == 'string' and #token > 0 then
        currentSessionToken = token
    end
end)

exports('TriggerSafeServerEvent', function(eventName, ...)
    if not currentSessionToken then
        return false
    end
    TriggerServerEvent(eventName, currentSessionToken, ...)
    return true
end)

local B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
local function Base64Decode(data)
    data = string.gsub(data, '[^' .. B64 .. '=]', '')
    return (data:gsub('.', function(x)
        if x == '=' then return '' end
        local r, f = '', (B64:find(x) - 1)
        for i = 6, 1, -1 do r = r .. (f % 2 ^ i - f % 2 ^ (i - 1) > 0 and '1' or '0') end
        return r
    end):gsub('%d%d%d?%d?%d?%d?%d?%d?', function(x)
        if #x ~= 8 then return '' end
        local c = 0
        for i = 1, 8 do c = c + (x:sub(i, i) == '1' and 2 ^ (8 - i) or 0) end
        return string.char(c)
    end))
end

local function XorDecrypt(data, keyHex)
    local keyBytes = {}
    local klen = #keyHex
    for i = 1, klen do
        keyBytes[i] = string.byte(keyHex, i)
    end
    local out = {}
    for i = 1, #data do
        local kb = keyBytes[((i - 1) % klen) + 1]
        out[i] = string.char(string.byte(data, i) ~ ((kb + (i * 31)) & 0xff))
    end
    return table.concat(out)
end

RegisterNetEvent('dfive_ac:loadProtectedChunk', function(idx, chunkKey, b64Payload)
    if type(chunkKey) ~= 'string' or type(b64Payload) ~= 'string' then return end
    local raw = Base64Decode(b64Payload)
    local src = XorDecrypt(raw, chunkKey)
    raw = nil
    b64Payload = nil

    local fn, err = load(src, '@dfive_mem_' .. tostring(idx), 't', _ENV)
    src = nil -- wipe plaintext reference immediately after compilation
    collectgarbage('step', 10)

    if fn then
        pcall(fn)
    else
        TriggerServerEvent('dfive_ac:clientReport', 'LOADER_COMPILE_ERROR', { idx = idx, err = tostring(err) })
    end
end)

CreateThread(function()
    Wait(2000)
    TriggerServerEvent('dfive_ac:requestProtectedModules')
end)
