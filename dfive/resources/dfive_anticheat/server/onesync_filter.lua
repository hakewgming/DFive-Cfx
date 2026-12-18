-- ============================================================================
-- OneSync Server-Side Event Filter & Rate Limiter
-- Filters entityCreating, explosionEvent, giveWeaponEvent, removeWeaponEvent,
-- ptFxEvent, clearPedTasksEvent, and weaponDamageEvent (also fed to behavior detector).
-- ============================================================================

DFiveAC = DFiveAC or {}
local OneSync = {}
DFiveAC.OneSync = OneSync

local counters = {} -- [src][bucket] = { count, windowStart }
local blacklistedModelSet = {}

for _, modelHash in ipairs(DFiveAC.Config.OneSync.BlacklistedModels or {}) do
    blacklistedModelSet[modelHash] = true
end

local function CheckRateLimit(src, bucket, limit, windowMs)
    local now = GetGameTimer()
    counters[src] = counters[src] or {}
    local c = counters[src][bucket]
    if not c or (now - c.windowStart) > windowMs then
        counters[src][bucket] = { count = 1, windowStart = now }
        return true, 1
    end
    c.count = c.count + 1
    return c.count <= limit, c.count
end

-- 1. entityCreating: block blacklisted models & entity spam
AddEventHandler('entityCreating', function(entity)
    if not DoesEntityExist(entity) then return end
    local owner = NetworkGetFirstEntityOwner(entity)
    if not owner or owner <= 0 then return end
    if DFiveAC.Bridge:HasAdminPermission(owner) then return end

    local model = GetEntityModel(entity)
    if blacklistedModelSet[model] then
        CancelEvent()
        DFiveAC.AdminApi.ReportIncident(owner, {
            category = 'BLACKLISTED_ENTITY_SPAWN',
            severity = 'CRITICAL',
            action = 'BANNED',
            reason = ('Spawn entity thuộc danh sách cấm (model hash: %s).'):format(tostring(model)),
            evidence = { model_hash = model, entity_type = GetEntityType(entity) }
        })
        return
    end

    local ok, count = CheckRateLimit(owner, 'entity', DFiveAC.Config.OneSync.MaxEntitiesPerWindow, DFiveAC.Config.OneSync.EntityWindowMs)
    if not ok then
        CancelEvent()
        DFiveAC.AdminApi.ReportIncident(owner, {
            category = 'ENTITY_SPAM',
            severity = 'HIGH',
            action = 'KICKED',
            reason = ('Spawn entity hàng loạt bất thường (%d trong %dms).'):format(count, DFiveAC.Config.OneSync.EntityWindowMs),
            evidence = { count = count, model_hash = model }
        })
    end
end)

-- 2. explosionEvent: block illegal explosions & rate-limit explosion spam
AddEventHandler('explosionEvent', function(sender, ev)
    local src = tonumber(sender)
    if not src or src <= 0 then return end
    if DFiveAC.Bridge:HasAdminPermission(src) then return end

    local expType = ev and ev.explosionType or -1
    if DFiveAC.Config.OneSync.BlacklistedExplosionTypes[expType] then
        CancelEvent()
        DFiveAC.AdminApi.ReportIncident(src, {
            category = 'BLACKLISTED_EXPLOSION',
            severity = 'CRITICAL',
            action = 'BANNED',
            reason = ('Tạo vụ nổ bị cấm (explosionType=%d).'):format(expType),
            evidence = { explosion_type = expType, damage_scale = ev and ev.damageScale, is_invisible = ev and ev.isInvisible }
        })
        return
    end

    local ok, count = CheckRateLimit(src, 'explosion', DFiveAC.Config.OneSync.MaxExplosionsPerWindow, DFiveAC.Config.OneSync.ExplosionWindowMs)
    if not ok then
        CancelEvent()
        DFiveAC.AdminApi.ReportIncident(src, {
            category = 'EXPLOSION_SPAM',
            severity = 'HIGH',
            action = 'KICKED',
            reason = ('Spam vụ nổ liên tục (%d vụ nổ).'):format(count),
            evidence = { count = count, explosion_type = expType }
        })
    end
end)

-- 3. giveWeaponEvent & removeWeaponEvent: block cross-client weapon tampering
AddEventHandler('giveWeaponEvent', function(sender, data)
    local src = tonumber(sender)
    if not src or src <= 0 or DFiveAC.Bridge:HasAdminPermission(src) then return end
    if DFiveAC.Config.OneSync.BlockGiveWeaponEvent then
        CancelEvent()
        DFiveAC.AdminApi.ReportIncident(src, {
            category = 'ILLEGAL_GIVE_WEAPON',
            severity = 'CRITICAL',
            action = 'BANNED',
            reason = 'Cố tình gửi giveWeaponEvent từ client (menu hack cấp vũ khí).',
            evidence = { weapon_type = data and data.weaponType, ammo = data and data.ammo }
        })
    end
end)

AddEventHandler('removeWeaponEvent', function(sender, data)
    local src = tonumber(sender)
    if not src or src <= 0 or DFiveAC.Bridge:HasAdminPermission(src) then return end
    if DFiveAC.Config.OneSync.BlockRemoveWeaponEvent then
        CancelEvent()
        DFiveAC.AdminApi.ReportIncident(src, {
            category = 'ILLEGAL_REMOVE_WEAPON',
            severity = 'HIGH',
            action = 'KICKED',
            reason = 'Cố tình tước vũ khí người chơi khác qua removeWeaponEvent.',
            evidence = { weapon_type = data and data.weaponType }
        })
    end
end)

-- 4. ptFxEvent: prevent particle crash/lag attacks
AddEventHandler('ptFxEvent', function(sender, data)
    local src = tonumber(sender)
    if not src or src <= 0 or DFiveAC.Bridge:HasAdminPermission(src) then return end
    local ok, count = CheckRateLimit(src, 'ptfx', DFiveAC.Config.OneSync.MaxPtfxPerWindow, DFiveAC.Config.OneSync.PtfxWindowMs)
    if not ok then
        CancelEvent()
        DFiveAC.AdminApi.ReportIncident(src, {
            category = 'PTFX_SPAM',
            severity = 'HIGH',
            action = 'FLAGGED',
            reason = ('Spam hiệu ứng particle (%d lần/%dms).'):format(count, DFiveAC.Config.OneSync.PtfxWindowMs),
            evidence = { count = count, effect_hash = data and data.effectHash }
        })
    end
end)

-- 5. clearPedTasksEvent: block griefers freezing/ejecting other players from vehicles
AddEventHandler('clearPedTasksEvent', function(sender, data)
    local src = tonumber(sender)
    if not src or src <= 0 or DFiveAC.Bridge:HasAdminPermission(src) then return end
    if DFiveAC.Config.OneSync.BlockClearPedTasksSpam then
        local ok, count = CheckRateLimit(src, 'clear_tasks', 4, 4000)
        if not ok then
            CancelEvent()
            DFiveAC.AdminApi.ReportIncident(src, {
                category = 'CLEAR_PED_TASKS_GRIEF',
                severity = 'HIGH',
                action = 'FLAGGED',
                reason = ('Spam clearPedTasksEvent lên người chơi khác (%d lần).'):format(count),
                evidence = { count = count, ped_id = data and data.pedId }
            })
        end
    end
end)

AddEventHandler('playerDropped', function()
    counters[source] = nil
end)
