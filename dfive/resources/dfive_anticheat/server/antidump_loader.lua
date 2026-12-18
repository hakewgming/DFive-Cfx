-- ============================================================================
-- Dynamic In-Memory Client Loader (Anti-Dump)
-- Reads protected client Lua modules from server-only disk (never listed in
-- fxmanifest.lua client_scripts/files), encrypts per-player with session key,
-- and streams to client RAM after dfive_bridge verification.
-- ============================================================================

DFiveAC = DFiveAC or {}
local AntiDump = {}
DFiveAC.AntiDump = AntiDump

local loadedClients = {}

RegisterNetEvent('dfive_ac:requestProtectedModules', function()
    local src = source
    if not DFiveAC.Config.AntiDump.EnableDynamicLoader then return end
    if loadedClients[src] then return end
    loadedClients[src] = true

    -- Sync rotating SafeEvents token immediately upon client boot
    if DFiveAC.SafeEvents then
        DFiveAC.SafeEvents.SyncPlayerToken(src)
    end

    local session = DFiveAC.Sessions[src]
    local baseKey = (session and session.session_key) or DFiveAC.Crypto.RandomHex(32)
    local resName = GetCurrentResourceName()

    for idx, relPath in ipairs(DFiveAC.Config.AntiDump.ProtectedClientModules or {}) do
        local sourceCode = LoadResourceFile(resName, relPath)
        if sourceCode and #sourceCode > 0 then
            local chunkNonce = DFiveAC.Crypto.RandomHex(12)
            local chunkKey = DFiveAC.Crypto.Sha256Hex(baseKey .. ':' .. chunkNonce .. ':' .. tostring(idx))
            local encrypted = DFiveAC.Crypto.XorStream(sourceCode, chunkKey)
            local b64 = DFiveAC.Crypto.Base64Encode(encrypted)

            TriggerClientEvent('dfive_ac:loadProtectedChunk', src, idx, chunkKey, b64)
        else
            print(('[DFiveAC][AntiDump] Warning: protected module not found: %s'):format(relPath))
        end
    end
end)

AddEventHandler('playerDropped', function()
    loadedClients[source] = nil
end)
