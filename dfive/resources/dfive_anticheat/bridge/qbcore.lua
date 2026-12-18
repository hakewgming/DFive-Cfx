-- QBCore Framework Bridge Adapter
DFiveAC = DFiveAC or {}
DFiveAC.Bridges = DFiveAC.Bridges or {}

DFiveAC.Bridges.qbcore = {
    name = 'qbcore',
    detect = function()
        return GetResourceState('qb-core') == 'started'
    end,
    init = function(self)
        self.core = exports['qb-core']:GetCoreObject()
    end,
    GetPlayer = function(self, src)
        return self.core and self.core.Functions.GetPlayer(src) or nil
    end,
    GetCharacterName = function(self, src)
        local p = self:GetPlayer(src)
        if p and p.PlayerData and p.PlayerData.charinfo then
            return (p.PlayerData.charinfo.firstname or '') .. ' ' .. (p.PlayerData.charinfo.lastname or '')
        end
        return GetPlayerName(src) or ('Player_' .. tostring(src))
    end,
    GetJob = function(self, src)
        local p = self:GetPlayer(src)
        if p and p.PlayerData and p.PlayerData.job then
            return p.PlayerData.job.name, (p.PlayerData.job.grade and p.PlayerData.job.grade.level) or 0
        end
        return 'unemployed', 0
    end,
    IsDead = function(self, src)
        local p = self:GetPlayer(src)
        if p and p.PlayerData and p.PlayerData.metadata then
            return p.PlayerData.metadata.isdead == true or p.PlayerData.metadata.inlaststand == true
        end
        return false
    end,
    HasAdminPermission = function(self, src)
        if IsPlayerAceAllowed(src, 'dfive.ac.bypass') or IsPlayerAceAllowed(src, 'command') then
            return true
        end
        if self.core and self.core.Functions and self.core.Functions.HasPermission then
            return self.core.Functions.HasPermission(src, 'admin') or self.core.Functions.HasPermission(src, 'god')
        end
        return false
    end
}
