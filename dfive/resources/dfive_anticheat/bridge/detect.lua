-- Framework Auto-Detection & Unified Bridge Facade
DFiveAC = DFiveAC or {}

local StandaloneBridge = {
    name = 'standalone',
    init = function() end,
    GetPlayer = function(_, src) return { source = src } end,
    GetCharacterName = function(_, src) return GetPlayerName(src) or ('Player_' .. tostring(src)) end,
    GetJob = function() return 'unemployed', 0 end,
    IsDead = function(_, src)
        local ped = GetPlayerPed(src)
        return ped and ped ~= 0 and GetEntityHealth(ped) <= 0
    end,
    HasAdminPermission = function(_, src)
        return IsPlayerAceAllowed(src, 'dfive.ac.bypass') or IsPlayerAceAllowed(src, 'command')
    end
}

local function ResolveBridge()
    local pref = (DFiveAC.Config.Framework or 'auto'):lower()
    if pref ~= 'auto' and DFiveAC.Bridges[pref] then
        local b = DFiveAC.Bridges[pref]
        b:init()
        return b
    end

    -- Check qbx first because qbx_core often provides qb-core compatibility exports
    for _, key in ipairs({ 'qbx', 'qbcore', 'esx' }) do
        local b = DFiveAC.Bridges[key]
        if b and b.detect() then
            b:init()
            return b
        end
    end

    return StandaloneBridge
end

DFiveAC.Bridge = ResolveBridge()
print(('[DFiveAC] Active framework bridge: %s'):format(DFiveAC.Bridge.name))
