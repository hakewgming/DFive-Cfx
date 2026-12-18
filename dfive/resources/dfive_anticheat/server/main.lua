-- ============================================================================
-- DFive Super Anti-Cheat Orchestrator & Console Commands
-- ============================================================================

DFiveAC = DFiveAC or {}

local function IsConsoleOrAdmin(src)
    return src == 0 or DFiveAC.Bridge:HasAdminPermission(src)
end

RegisterCommand('dfive_ac_logonly', function(src, args)
    if not IsConsoleOrAdmin(src) then return end
    local val = args[1]
    if val == '1' or val == 'true' or val == 'on' then
        DFiveAC.Config.LogOnlyMode = true
    elseif val == '0' or val == 'false' or val == 'off' then
        DFiveAC.Config.LogOnlyMode = false
    else
        DFiveAC.Config.LogOnlyMode = not DFiveAC.Config.LogOnlyMode
    end
    print(('[DFiveAC] LogOnlyMode = %s'):format(tostring(DFiveAC.Config.LogOnlyMode)))
end, false)

RegisterCommand('dfive_ac_audit', function(src)
    if not IsConsoleOrAdmin(src) then return end
    if DFiveAC.Auditor then
        DFiveAC.Auditor.RunAudit()
    end
end, false)

RegisterCommand('dfive_ac_kick', function(src, args)
    if not IsConsoleOrAdmin(src) then return end
    local target = tonumber(args[1])
    if not target or not GetPlayerName(target) then
        print('[DFiveAC] Usage: dfive_ac_kick <serverId> [reason]')
        return
    end
    local reason = table.concat(args, ' ', 2)
    if reason == '' then reason = 'Kicked by DFive Admin' end
    DFiveAC.AdminApi.ReportIncident(target, {
        category = 'ADMIN_MANUAL_KICK',
        severity = 'HIGH',
        action = 'KICKED',
        reason = reason,
        evidence = { issued_by = src == 0 and 'console' or GetPlayerName(src) }
    })
end, false)

RegisterCommand('dfive_ac_ban', function(src, args)
    if not IsConsoleOrAdmin(src) then return end
    local target = tonumber(args[1])
    if not target or not GetPlayerName(target) then
        print('[DFiveAC] Usage: dfive_ac_ban <serverId> [reason]')
        return
    end
    local reason = table.concat(args, ' ', 2)
    if reason == '' then reason = 'Banned by DFive Admin' end
    DFiveAC.AdminApi.ReportIncident(target, {
        category = 'ADMIN_MANUAL_BAN',
        severity = 'CRITICAL',
        action = 'BANNED',
        reason = reason,
        evidence = { issued_by = src == 0 and 'console' or GetPlayerName(src) }
    })
end, false)

print(('^2[DFiveAC] Loaded v1.0.0 | Framework=%s | LogOnly=%s | DevMode=%s | BridgeAuth=%s | GuardHB=%s^7'):format(
    tostring(DFiveAC.Bridge and DFiveAC.Bridge.name or 'unknown'),
    tostring(DFiveAC.Config.LogOnlyMode),
    tostring(DFiveAC.Config.DevMode),
    tostring(DFiveAC.Config.BridgeAuth.Enabled),
    tostring(DFiveAC.Config.GuardHeartbeat.Enabled)
))
