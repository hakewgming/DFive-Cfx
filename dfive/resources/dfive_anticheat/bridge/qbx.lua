-- Qbox (QBX) Framework Bridge Adapter
DFiveAC = DFiveAC or {}
DFiveAC.Bridges = DFiveAC.Bridges or {}

DFiveAC.Bridges.qbx = {
    name = 'qbx',
    detect = function()
        return GetResourceState('qbx_core') == 'started'
    end,
    init = function(self)
        self.core = exports.qbx_core
    end,
    GetPlayer = function(self, src)
        local ok, p = pcall(function()
            return exports.qbx_core:GetPlayer(src)
        end)
        return ok and p or nil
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
        return IsPlayerAceAllowed(src, 'group.admin') or IsPlayerAceAllowed(src, 'group.god')
    end
}
