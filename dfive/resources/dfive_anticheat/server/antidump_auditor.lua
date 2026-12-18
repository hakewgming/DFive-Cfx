-- ============================================================================
-- Server-Side Manifest Security Auditor (Anti-Dump Leak Prevention)
-- Scans every running resource's fxmanifest.lua on startup and warns if
-- secrets, Discord webhooks, SQL files, or server logic are exposed to clients.
-- ============================================================================

DFiveAC = DFiveAC or {}
local Auditor = {}
DFiveAC.Auditor = Auditor

local SUSPICIOUS_CLIENT_PATTERNS = {
    { pattern = 'webhook',   label = 'Discord Webhook reference in client/shared file' },
    { pattern = 'secret',    label = 'Secret/key reference in client/shared file' },
    { pattern = 'password',  label = 'Password reference in client/shared file' },
    { pattern = '%.sql',     label = 'SQL file exposed in fxmanifest client/files' },
    { pattern = 'server/',   label = 'Server folder file exposed in client_scripts/shared_scripts' },
    { pattern = 'mysql',     label = 'MySQL/DB reference in client/shared file' },
    { pattern = 'oxmysql',   label = 'oxmysql reference in client/shared file' }
}

function Auditor.RunAudit()
    if not DFiveAC.Config.AntiDump.EnableStartupAudit then return end

    local count = GetNumResources()
    local warnings = 0

    for i = 0, count - 1 do
        local resName = GetResourceByFindIndex(i)
        if resName and resName ~= GetCurrentResourceName() then
            local manifest = LoadResourceFile(resName, 'fxmanifest.lua') or LoadResourceFile(resName, '__resource.lua')
            if manifest then
                -- Extract client_scripts / shared_scripts / files blocks roughly
                for blockType in manifest:gmatch('(client_scripts?%s*%b{})') do
                    local lower = blockType:lower()
                    for _, rule in ipairs(SUSPICIOUS_CLIENT_PATTERNS) do
                        if lower:find(rule.pattern) then
                            warnings = warnings + 1
                            print(('^3[DFiveAC][AntiDump-Audit] WARNING in resource "%s": %s^7'):format(resName, rule.label))
                        end
                    end
                end
                for blockType in manifest:gmatch('(shared_scripts?%s*%b{})') do
                    local lower = blockType:lower()
                    for _, rule in ipairs(SUSPICIOUS_CLIENT_PATTERNS) do
                        if lower:find(rule.pattern) then
                            warnings = warnings + 1
                            print(('^3[DFiveAC][AntiDump-Audit] WARNING in resource "%s" (shared_scripts): %s^7'):format(resName, rule.label))
                        end
                    end
                end
                for blockType in manifest:gmatch('(files%s*%b{})') do
                    local lower = blockType:lower()
                    if lower:find('%.sql') or lower:find('%.env') or lower:find('webhook') then
                        warnings = warnings + 1
                        print(('^3[DFiveAC][AntiDump-Audit] WARNING in resource "%s" (files): sensitive file exposed to clients!^7'):format(resName))
                    end
                end
            end
        end
    end

    print(('^2[DFiveAC][AntiDump-Audit] Completed manifest scan across %d resources (%d warnings).^7'):format(count, warnings))
end

CreateThread(function()
    Wait(3000)
    Auditor.RunAudit()
end)
