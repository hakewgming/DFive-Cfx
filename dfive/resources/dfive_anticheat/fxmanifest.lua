fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'dfive_anticheat'
author 'DFive Engineering (Dual Fate Roleplay)'
version '1.0.0'
description 'DFive Super Anti-Cheat, Anti-Dump, dfive_bridge Ticket Gate, OneSync Filter, and Admin/Discord Telemetry'

-- SECURITY: config.lua, bridges, protected_client/*, and all detection/webhook logic
-- are strictly server-only and NEVER transmitted to clients.
server_scripts {
    'config.lua',
    'server/crypto.lua',
    'bridge/qbcore.lua',
    'bridge/esx.lua',
    'bridge/qbx.lua',
    'bridge/detect.lua',
    'server/admin_api.lua',
    'server/discord_webhook.lua',
    'server/bridge_auth.lua',
    'server/safe_events.lua',
    'server/onesync_filter.lua',
    'server/behavior_detector.lua',
    'server/guard_heartbeat.lua',
    'server/antidump_loader.lua',
    'server/antidump_auditor.lua',
    'server/main.lua'
}

-- Minimal client bootstrap (<0.03ms idle). Protected client checks are streamed encrypted in RAM.
client_scripts {
    'client/loader.lua',
    'client/guard_bridge.lua'
}
