-- ============================================================================
-- C++ dfive-guard Heartbeat Bridge (Client-Side)
-- Invokes C++ console command `dfive_guard_challenge <nonce>` and returns the
-- HMAC-SHA256 signed response convar `dfive_guard_response` to FXServer.
-- ============================================================================

RegisterNetEvent('dfive_ac:guardChallenge', function(nonce)
    if type(nonce) ~= 'string' or #nonce == 0 or #nonce > 128 then return end

    ExecuteCommand('dfive_guard_challenge ' .. nonce)
    Wait(50)
    local signedResponse = GetConvar('dfive_guard_response', '')
    TriggerServerEvent('dfive_ac:guardHeartbeatReply', signedResponse)
end)
