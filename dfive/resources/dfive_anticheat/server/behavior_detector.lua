-- ============================================================================
-- Behavior-Based Anti-Cheat Detector (Flag-First Architecture)
-- Inspired by WaveShield & ElectronAC: server-side speed/teleport, godmode,
-- silent-aim/wallbang/triggerbot vector & DPS analysis, and weapon modifiers.
-- Noisy signals go to Flag Queue (never instant auto-ban on lag).
-- ============================================================================

DFiveAC = DFiveAC or {}
local Behavior = {}
DFiveAC.Behavior = Behavior

local playerState = {} -- [src] = { lastCoords, lastCheckMs, teleportGraceUntil, lastHealth, hitTimestamps, flagScore }

-- Export for spawn/teleport/housing scripts so legitimate server teleports don't trigger flags
function Behavior.AllowTeleport(src, durationMs)
    playerState[src] = playerState[src] or {}
    playerState[src].teleportGraceUntil = GetGameTimer() + (durationMs or 5000)
end

exports('AllowServerTeleport', function(src, durationMs)
    Behavior.AllowTeleport(src, durationMs)
end)

-- 1. Periodic server-side movement, teleport, and health/armor check (lightweight, runs every 2.5s)
CreateThread(function()
    while true do
        local interval = DFiveAC.Config.Behavior.CheckIntervalMs or 2500
        Wait(interval)

        local now = GetGameTimer()
        for _, sid in ipairs(GetPlayers()) do
            local src = tonumber(sid)
            if src and not DFiveAC.Bridge:HasAdminPermission(src) then
                local ped = GetPlayerPed(src)
                if ped and ped ~= 0 and DoesEntityExist(ped) then
                    local coords = GetEntityCoords(ped)
                    local veh = GetVehiclePedIsIn(ped, false)
                    local ping = GetPlayerPing(src) or 0
                    local st = playerState[src]

                    if not st then
                        playerState[src] = {
                            lastCoords = coords,
                            lastCheckMs = now,
                            teleportGraceUntil = now + 10000, -- initial spawn grace
                            hitTimestamps = {},
                            flagScore = 0
                        }
                    else
                        local dt = math.max((now - st.lastCheckMs) / 1000.0, 0.25)
                        local dist = #(coords - st.lastCoords)
                        local speedMps = dist / dt
                        local inGrace = st.teleportGraceUntil and now < st.teleportGraceUntil
                        local highPing = ping > (DFiveAC.Config.Behavior.MaxPingForStrictCheck or 220)

                        if not inGrace then
                            -- Teleport check (horizontal + vertical jump far beyond vehicle/falling limits)
                            if dist > (DFiveAC.Config.Behavior.MaxTeleportDistance or 130.0) and (veh == 0 or speedMps > 165.0) then
                                DFiveAC.AdminApi.ReportIncident(src, {
                                    category = 'TELEPORT_ANOMALY',
                                    severity = highPing and 'LOW' or 'HIGH',
                                    action = 'FLAGGED',
                                    reason = ('Dịch chuyển tức thời bất thường (%.1fm trong %.1fs, ping=%dms).'):format(dist, dt, ping),
                                    evidence = { distance_m = dist, dt_s = dt, speed_mps = speedMps, in_vehicle = veh ~= 0, ping = ping }
                                })
                            -- On-foot speed hack check (ignore falling downward rapidly)
                            elseif veh == 0 and speedMps > (DFiveAC.Config.Behavior.MaxOnFootSpeedMps or 16.5) and (st.lastCoords.z - coords.z) < 8.0 then
                                DFiveAC.AdminApi.ReportIncident(src, {
                                    category = 'SPEED_HACK_ONFOOT',
                                    severity = highPing and 'LOW' or 'MEDIUM',
                                    action = 'FLAGGED',
                                    reason = ('Tốc độ di chuyển đi bộ bất thường (%.1f m/s, ping=%dms).'):format(speedMps, ping),
                                    evidence = { speed_mps = speedMps, distance_m = dist, dt_s = dt, ping = ping }
                                })
                            end
                        end

                        -- Server-side health/armor cap sanity check
                        local health = GetEntityHealth(ped)
                        local armor = GetPedArmour(ped)
                        if health > 250 or armor > 105 then
                            DFiveAC.AdminApi.ReportIncident(src, {
                                category = 'HEALTH_ARMOR_TAMPER',
                                severity = 'HIGH',
                                action = 'FLAGGED',
                                reason = ('Chỉ số máu/giáp vượt trần hợp lệ (HP=%d, Armor=%d).'):format(health, armor),
                                evidence = { health = health, armor = armor }
                            })
                        end

                        st.lastCoords = coords
                        st.lastCheckMs = now
                    end
                end
            end
        end
    end
end)

-- 2. Server-side weaponDamageEvent: Weapon Modifier, Rapid-Fire/Triggerbot, Silent Aim vector heuristic
AddEventHandler('weaponDamageEvent', function(sender, data)
    local src = tonumber(sender)
    if not src or src <= 0 or DFiveAC.Bridge:HasAdminPermission(src) then return end
    if type(data) ~= 'table' then return end

    local now = GetGameTimer()
    local st = playerState[src]
    if not st then
        st = { lastCoords = vector3(0, 0, 0), lastCheckMs = now, hitTimestamps = {}, flagScore = 0 }
        playerState[src] = st
    end

    local dmg = tonumber(data.weaponDamage) or 0
    local weaponType = data.weaponType

    -- 2a. Weapon damage modifier (instant one-shot multiplier)
    if dmg > (DFiveAC.Config.Behavior.MaxWeaponDamagePerHit or 260) then
        CancelEvent()
        DFiveAC.AdminApi.ReportIncident(src, {
            category = 'WEAPON_DAMAGE_MODIFIER',
            severity = 'HIGH',
            action = 'FLAGGED',
            reason = ('Sát thương vũ khí bất thường (%d HP/viên, weapon=%s).'):format(dmg, tostring(weaponType)),
            evidence = { weapon_type = weaponType, damage = dmg, hit_global_id = data.hitGlobalId }
        })
        return
    end

    -- 2b. Rapid-fire / Triggerbot hit burst rate (hits per 1000ms)
    local hits = st.hitTimestamps
    hits[#hits + 1] = now
    while #hits > 0 and (now - hits[1]) > 1000 do
        table.remove(hits, 1)
    end
    if #hits > (DFiveAC.Config.Behavior.MaxHitsPerSecond or 14) then
        DFiveAC.AdminApi.ReportIncident(src, {
            category = 'RAPID_FIRE_OR_TRIGGERBOT',
            severity = 'MEDIUM',
            action = 'FLAGGED',
            reason = ('Tần suất trúng đạn bất thường (%d phát/giây).'):format(#hits),
            evidence = { hits_per_sec = #hits, weapon_type = weaponType }
        })
    end

    -- 2c. Silent-Aim / Impossible Range heuristic (attacker vs victim coords & heading alignment)
    if data.hitGlobalId and data.hitGlobalId ~= 0 then
        local victimEnt = NetworkGetEntityFromNetworkId(data.hitGlobalId)
        local attackerPed = GetPlayerPed(src)
        if victimEnt and victimEnt ~= 0 and DoesEntityExist(victimEnt) and attackerPed and attackerPed ~= 0 then
            local aPos = GetEntityCoords(attackerPed)
            local vPos = GetEntityCoords(victimEnt)
            local dist = #(vPos - aPos)

            -- Impossible weapon range (> 350m for standard firearms)
            if dist > 350.0 then
                CancelEvent()
                DFiveAC.AdminApi.ReportIncident(src, {
                    category = 'WEAPON_RANGE_MODIFIER',
                    severity = 'HIGH',
                    action = 'FLAGGED',
                    reason = ('Bắn trúng mục tiêu ở khoảng cách bất khả thi (%.1fm).'):format(dist),
                    evidence = { distance_m = dist, weapon_type = weaponType, damage = dmg }
                })
                return
            end

            -- Coarse silent-aim angular deviation check (when target > 6m away)
            if dist > 6.0 then
                local headingRad = math.rad(GetEntityHeading(attackerPed))
                local fwdX, fwdY = -math.sin(headingRad), math.cos(headingRad)
                local dirX, dirY = (vPos.x - aPos.x), (vPos.y - aPos.y)
                local horizLen = math.sqrt(dirX * dirX + dirY * dirY)
                if horizLen > 1.0 then
                    local dot = ((fwdX * dirX) + (fwdY * dirY)) / horizLen
                    dot = math.max(-1.0, math.min(1.0, dot))
                    local angleDeg = math.deg(math.acos(dot))
                    if angleDeg > (DFiveAC.Config.Behavior.MaxSilentAimAngleDeg or 42.0) * 2.2 then
                        -- Shooting someone nearly behind the ped's body orientation
                        DFiveAC.AdminApi.ReportIncident(src, {
                            category = 'SILENT_AIM_SUSPECT',
                            severity = 'MEDIUM',
                            action = 'FLAGGED',
                            reason = ('Nghi vấn Silent Aim (góc lệch hướng nhân vật %.1f° ở %.1fm).'):format(angleDeg, dist),
                            evidence = { angle_deg = angleDeg, distance_m = dist, weapon_type = weaponType }
                        })
                    end
                end
            end
        end
    end
end)

-- 3. Receive client-side integrity telemetry from dynamically loaded protected_client/integrity.lua
RegisterNetEvent('dfive_ac:clientReport', function(category, details)
    local src = source
    if DFiveAC.Bridge:HasAdminPermission(src) then return end
    if type(category) ~= 'string' then return end

    -- Always Flag-First for client-reported signals (never blindly auto-ban solely on client reports)
    DFiveAC.AdminApi.ReportIncident(src, {
        category = 'CLIENT_' .. category:upper():sub(1, 32),
        severity = 'MEDIUM',
        action = 'FLAGGED',
        reason = ('Tín hiệu bất thường từ client integrity monitor: %s'):format(category),
        evidence = type(details) == 'table' and details or { raw = tostring(details) }
    })
end)

AddEventHandler('playerDropped', function()
    playerState[source] = nil
end)
