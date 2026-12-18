-- ============================================================================
-- Protected Client Integrity Monitor (SERVER-ONLY FILE — Loaded Dynamically in RAM)
-- NEVER listed in fxmanifest.lua client_scripts or files.
-- Runs every 4000ms (< 0.02ms resmon) and reports suspicious client state to
-- FXServer Flag Queue (Flag-First, never blindly bans without server context).
-- ============================================================================

CreateThread(function()
    local lastReportAt = {}

    local function ReportOnce(category, payload, cooldownMs)
        local now = GetGameTimer()
        if lastReportAt[category] and (now - lastReportAt[category]) < (cooldownMs or 15000) then
            return
        end
        lastReportAt[category] = now
        TriggerServerEvent('dfive_ac:clientReport', category, payload)
    end

    while true do
        Wait(4000)

        local ped = PlayerPedId()
        if ped and ped ~= 0 and DoesEntityExist(ped) then
            local playerId = PlayerId()

            -- 1. Invincibility / Godmode check (ignore while dead/spawning)
            if not IsEntityDead(ped) and GetPlayerInvincible(playerId) then
                ReportOnce('GODMODE_INVINCIBLE', { health = GetEntityHealth(ped), armor = GetPedArmour(ped) }, 20000)
            end

            -- 2. Noclip / freecam / collision disabled while on foot & moving
            if not IsPedInAnyVehicle(ped, false) and not IsEntityAttached(ped) then
                local heightAboveGround = GetEntityHeightAboveGround(ped)
                if not IsEntityVisible(ped) and not IsEntityDead(ped) and GetEntitySpeed(ped) > 3.0 then
                    ReportOnce('INVISIBLE_NOCLIP_SUSPECT', { height = heightAboveGround, speed = GetEntitySpeed(ped) }, 20000)
                end
            end

            -- 3. Thermal / Night vision exploit without helmet/helicopter
            if (GetUsingseethrough() or GetUsingnightvision()) and not IsPedInAnyHeli(ped) then
                ReportOnce('VISION_EXPLOIT', { thermal = GetUsingseethrough(), nightvision = GetUsingnightvision() }, 30000)
            end

            -- 4. Weapon damage modifier check
            local dmgMod = GetPlayerWeaponDamageModifier(playerId)
            if dmgMod and dmgMod > 1.35 then
                ReportOnce('WEAPON_DMG_MODIFIER', { modifier = dmgMod, weapon = GetSelectedPedWeapon(ped) }, 15000)
            end
        end
    end
end)
