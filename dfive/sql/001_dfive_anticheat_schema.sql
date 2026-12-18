-- ============================================================================
-- DFive Anti-Cheat Database Migration for `dfive_auth` (MySQL / MariaDB)
-- Tables: ac_logs, ac_flags (Flag Queue), ac_bans (synced with Accounts tab)
-- Safe to run multiple times (CREATE TABLE IF NOT EXISTS).
-- ============================================================================

USE `dfive_auth`;

-- 1. ac_logs: Immutable audit log of every Anti-Cheat detection, flag, kick, or ban
CREATE TABLE IF NOT EXISTS `ac_logs` (
    `id`            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    `account_id`    BIGINT UNSIGNED NULL COMMENT 'Links to dfive_auth accounts.id',
    `username`      VARCHAR(64)     NOT NULL DEFAULT 'Unknown',
    `character_name` VARCHAR(128)   NULL,
    `server_id`     INT             NULL,
    `category`      VARCHAR(64)     NOT NULL COMMENT 'e.g. HONEYPOT_EVENT_TRIGGERED, GUARD_MODULE_OR_HOOK_TAMPER, SILENT_AIM_SUSPECT',
    `severity`      ENUM('LOW','MEDIUM','HIGH','CRITICAL') NOT NULL DEFAULT 'MEDIUM',
    `action_taken`  ENUM('FLAGGED','KICKED','BANNED','DISMISSED') NOT NULL DEFAULT 'FLAGGED',
    `reason`        VARCHAR(512)    NULL,
    `evidence_json` LONGTEXT        NULL COMMENT 'Structured JSON payload (event, coords, weapon, dlls, identifiers)',
    `coords`        VARCHAR(64)     NULL COMMENT 'x, y, z',
    `ping`          INT             NOT NULL DEFAULT 0,
    `hwid_hash`     VARCHAR(64)     NULL COMMENT 'SHA-256 privacy hash of client hardware tokens',
    `hwid_evasion`  TINYINT(1)      NOT NULL DEFAULT 0 COMMENT '1 if hwid_hash matches another active banned account',
    `created_at`    TIMESTAMP       NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    KEY `idx_ac_logs_account` (`account_id`, `created_at`),
    KEY `idx_ac_logs_category` (`category`, `severity`),
    KEY `idx_ac_logs_hwid` (`hwid_hash`),
    KEY `idx_ac_logs_created` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- 2. ac_flags: Flag Queue for staff review (noisy signals like aimbot/speed/economy)
CREATE TABLE IF NOT EXISTS `ac_flags` (
    `id`            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    `log_id`        BIGINT UNSIGNED NOT NULL,
    `account_id`    BIGINT UNSIGNED NULL,
    `username`      VARCHAR(64)     NOT NULL DEFAULT 'Unknown',
    `category`      VARCHAR(64)     NOT NULL,
    `severity`      ENUM('LOW','MEDIUM','HIGH','CRITICAL') NOT NULL DEFAULT 'MEDIUM',
    `status`        ENUM('pending','dismissed','kicked','banned') NOT NULL DEFAULT 'pending',
    `reviewed_by`   VARCHAR(64)     NULL,
    `review_note`   VARCHAR(255)    NULL,
    `reviewed_at`   TIMESTAMP       NULL DEFAULT NULL,
    `created_at`    TIMESTAMP       NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    KEY `idx_ac_flags_status` (`status`, `created_at`),
    KEY `idx_ac_flags_account` (`account_id`),
    CONSTRAINT `fk_ac_flags_log`
        FOREIGN KEY (`log_id`) REFERENCES `ac_logs` (`id`)
        ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- 3. ac_bans: Account-based bans (net-cafe friendly: HWID is signal-only, not auto-banned)
CREATE TABLE IF NOT EXISTS `ac_bans` (
    `id`            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    `ban_code`      VARCHAR(32)     NOT NULL COMMENT 'Public Ban ID e.g. DFB-9A3F1C20',
    `account_id`    BIGINT UNSIGNED NOT NULL COMMENT 'Primary ban target in dfive_auth',
    `username`      VARCHAR(64)     NOT NULL DEFAULT 'Unknown',
    `reason`        VARCHAR(512)    NOT NULL,
    `banned_by`     VARCHAR(64)     NOT NULL DEFAULT 'DFiveAC',
    `expires_at`    DATETIME        NULL DEFAULT NULL COMMENT 'NULL = Permanent',
    `is_active`     TINYINT(1)      NOT NULL DEFAULT 1,
    `hwid_hash`     VARCHAR(64)     NULL COMMENT 'Recorded at ban time for ban-evasion detection',
    `hwid_flag`     TINYINT(1)      NOT NULL DEFAULT 0 COMMENT '1 if ban-evasion HWID match was observed',
    `unbanned_by`   VARCHAR(64)     NULL,
    `unbanned_at`   DATETIME        NULL DEFAULT NULL,
    `created_at`    TIMESTAMP       NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    UNIQUE KEY `uq_ac_bans_code` (`ban_code`),
    KEY `idx_ac_bans_account_active` (`account_id`, `is_active`),
    KEY `idx_ac_bans_hwid_active` (`hwid_hash`, `is_active`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Helper view for Web DFive Admin (Ban Manager + Accounts tab sync)
CREATE OR REPLACE VIEW `v_ac_active_bans` AS
SELECT
    b.id,
    b.ban_code,
    b.account_id,
    b.username,
    b.reason,
    b.banned_by,
    b.expires_at,
    b.hwid_hash,
    b.hwid_flag,
    b.created_at
FROM `ac_bans` b
WHERE b.is_active = 1
  AND (b.expires_at IS NULL OR b.expires_at > UTC_TIMESTAMP());
