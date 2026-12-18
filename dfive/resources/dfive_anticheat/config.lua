-- ============================================================================
-- DFive Super Anti-Cheat Configuration (SERVER-ONLY — NEVER SEND TO CLIENT)
-- Override sensitive values via server.cfg convars (see server-security.cfg.example)
-- ============================================================================

DFiveAC = DFiveAC or {}

DFiveAC.Config = {
    -- Framework: 'auto' | 'qbcore' | 'esx' | 'qbx' | 'standalone'
    Framework = GetConvar('dfive_ac_framework', 'auto'),

    -- Safe rollout mode: when true, NEVER auto-kick or auto-ban; log + Flag Queue + Staff Discord only.
    LogOnlyMode = GetConvarInt('dfive_ac_log_only', 0) == 1,

    -- Local Dev Mode: relaxes dfive_bridge ticket & C++ dfive-guard heartbeat enforcement for localhost testing.
    DevMode = GetConvarInt('dfive_ac_dev_mode', 0) == 1,

    -- Timezone offset for Discord embed timestamps (Vietnam UTC+7)
    TimezoneOffsetHours = 7,

    -- 1. dfive_bridge signed ticket verification (300s TTL)
    BridgeAuth = {
        Enabled = GetConvarInt('dfive_bridge_require_ticket', 1) == 1,
        TicketSecret = GetConvar('dfive_bridge_ticket_secret', 'CHANGE_ME_BRIDGE_HMAC_SECRET'),
        TicketTtlSeconds = GetConvarInt('dfive_bridge_ticket_ttl', 300),
        -- Optional: also verify ticket against local Auth API /api/internal/ac/bans
        CheckAdminBansOnConnect = true,
        -- Net-cafe friendly policy: NEVER auto-ban by HWID; only flag ban-evasion for staff review
        AutoBanHwid = false
    },

    -- 2. C++ dfive-guard Heartbeat challenge-response
    GuardHeartbeat = {
        Enabled = GetConvarInt('dfive_guard_heartbeat', 1) == 1,
        HmacKey = GetConvar('dfive_guard_hmac_key', 'dfive-guard-default-hmac-key-v1'),
        IntervalMs = 30000,
        TimeoutMs = 15000,
        MaxMissedHeartbeats = 2,
        KickOnTamper = true
    },

    -- 3. Internal Loopback Admin API (127.0.0.1:40120 ONLY — never public Caddy)
    AdminApi = {
        Enabled = GetConvarInt('dfive_admin_api_enabled', 1) == 1,
        BaseUrl = GetConvar('dfive_admin_api_url', 'http://127.0.0.1:40120'),
        InternalKey = GetConvar('dfive_admin_internal_key', 'CHANGE_ME_INTERNAL_LOOPBACK_KEY'),
        ActionPollIntervalMs = 4000,
        FallbackLogDir = 'logs'
    },

    -- 4. Dual Discord Webhooks (SERVER-ONLY — NEVER expose to client/shared)
    Discord = {
        -- Staff Detailed Webhook: full technical evidence, identifiers, coords, ping, HWID evasion
        StaffWebhook = GetConvar('dfive_ac_staff_webhook', ''),
        -- Public Ban-Wall Webhook: sanitized deterrence notice (NO IP, NO tokens, NO sensitive data)
        PublicBanWallWebhook = GetConvar('dfive_ac_public_webhook', ''),
        ServerName = GetConvar('dfive_server_name', 'DFive — Dual Fate Roleplay'),
        -- Optional screenshot-basic / server-side capture hook
        EnableScreenshotEvidence = GetConvarInt('dfive_ac_screenshots', 0) == 1,
        MinSpacingMs = 1100
    },

    -- 5. Safe Events & Honeypots
    SafeEvents = {
        TokenRotateIntervalMs = 300000, -- rotate session nonce every 5 minutes
        DefaultCooldownMs = 750,
        HoneypotAutoKick = true,
        HoneypotEvents = {
            -- Common QBCore / ESX / QBX menu-scanner targets (never used by real DFive scripts)
            'qb-core:server:AddMoney',
            'QBCore:Server:AddItem',
            'esx:giveInventoryItem',
            'esx_society:withdrawMoney',
            'esx_billing:sendBill',
            'esx_ambulancejob:revive',
            'hospital:server:RevivePlayer',
            'qbx_core:server:AddMoney',
            'adminmenu:server:giveCash',
            'dfive_honeypot:triggerAdmin'
        }
    },

    -- 6. OneSync Server-Side Filters & Rate Limits
    OneSync = {
        MaxEntitiesPerWindow = 12,
        EntityWindowMs = 5000,
        MaxExplosionsPerWindow = 3,
        ExplosionWindowMs = 5000,
        MaxPtfxPerWindow = 10,
        PtfxWindowMs = 5000,
        BlockGiveWeaponEvent = true,
        BlockRemoveWeaponEvent = true,
        BlockClearPedTasksSpam = true,
        BlacklistedExplosionTypes = {
            [0] = true,  -- GRENADE
            [1] = true,  -- GRENADELAUNCHER
            [2] = true,  -- STICKYBOMB
            [4] = true,  -- ROCKET
            [5] = true,  -- TANKSHELL
            [18] = true, -- BULLET (explosive ammo)
            [25] = true, -- PROGRAMMABLEAR
            [29] = true, -- BLIMP
            [32] = true, -- PLANE_ROCKET
            [33] = true, -- VEHICLE_BULLET
            [37] = true, -- RAILGUN
            [38] = true, -- BLIMP2
            [70] = true  -- RAYGUN
        },
        BlacklistedModels = {
            -- Heavy griefing vehicles / props / peds
            `rhino`, `hydra`, `lazer`, `khanjali`, `oppressor2`, `chernobog`, `cargoplane`,
            `jet`, `blimp`, `blimp2`, `blimp3`, `avenger`, `strikeforce`, `volatol`,
            `stt_prop_stunt_ramp`, `prop_fnclink_05crnr1`, `xs_prop_hamburgher_wl`,
            `a_c_mtlion`, `s_m_y_swat_01`
        }
    },

    -- 7. Behavior-based Detection (Flag-First to avoid false positives from lag)
    Behavior = {
        CheckIntervalMs = 2500,
        MaxOnFootSpeedMps = 16.5,        -- sprint ~7.5 m/s; generous buffer for ragdoll/falls
        MaxTeleportDistance = 130.0,     -- meters per check interval without server-authorized teleport
        MaxPingForStrictCheck = 220,     -- above this ping, only flag with low severity
        MaxWeaponDamagePerHit = 260,     -- flags damage modifiers
        MaxHitsPerSecond = 14,           -- flags rapid-fire / triggerbot bursts
        MaxSilentAimAngleDeg = 42.0,     -- angular deviation threshold between camera/aim vector and target
        FlagsBeforeEscalation = 3
    },

    -- 8. Anti-Dump Dynamic Loader & Manifest Auditor
    AntiDump = {
        EnableDynamicLoader = true,
        EnableStartupAudit = true,
        ProtectedClientModules = {
            'protected_client/integrity.lua'
        }
    }
}
