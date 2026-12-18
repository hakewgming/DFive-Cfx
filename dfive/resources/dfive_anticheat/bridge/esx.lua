-- ESX Legacy Framework Bridge Adapter
DFiveAC = DFiveAC or {}
DFiveAC.Bridges = DFiveAC.Bridges or {}

DFiveAC.Bridges.esx = {
    name = 'esx',
    detect = function()
        return GetResourceState('es_extended') == 'started'
    end,
    init = function(self)
        local ok, obj = pcall(function()
            return exports['es_extended']:getSharedObject()
        end)
        if ok and obj then
            self.core = obj
        end
    end,
    GetPlayer = function(self, src)
        return self.core and self.core.GetPlayerFromId and self.core.GetPlayerFromId(src) or nil
    end,
    GetCharacterName = function(self, src)
        local xPlayer = self:GetPlayer(src)
        if xPlayer and xPlayer.getName then
            return xPlayer.getName()
        end
        return GetPlayerName(src) or ('Player_' .. tostring(src))
    end,
    GetJob = function(self, src)
        local xPlayer = self:GetPlayer(src)
        if xPlayer and xPlayer.getJob then
            local job = xPlayer.getJob()
            if job then
                return job.name or 'unemployed', job.grade or 0
            end
        end
        return 'unemployed', 0
    end,
    IsDead = function(self, src)
        local ped = GetPlayerPed(src)
        return ped and ped ~= 0 and GetEntityHealth(ped) <= 0
    end,
    HasAdminPermission = function(self, src)
        if IsPlayerAceAllowed(src, 'dfive.ac.bypass') or IsPlayerAceAllowed(src, 'command') then
            return true
        end
        local xPlayer = self:GetPlayer(src)
        if xPlayer and xPlayer.getGroup then
            local grp = xPlayer.getGroup()
            return grp == 'admin' or grp == 'superadmin' or grp == 'owner'
        end
        return false
    end
}
