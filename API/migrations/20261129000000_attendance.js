/**
 * Attendance (absensi), phase 1. The legacy `absensi` table from the original dump is left alone.
 *
 * - attendance_sites: per location, the geofence (centre + radius) and which proofs are required:
 *   selfie, the rotating QR shown on the store's kiosk (for clock-ins from a personal phone), and
 *   whether the cashier shift can only be opened by someone clocked in. Off until configured.
 * - attendance_devices: personal phones (one approved device per employee, approved by a manager)
 *   and kiosk tablets (a store device registered to one location).
 * - attendance_challenges: one-time nonces; every clock-in must use a fresh, unused one.
 * - attendance_events: clock-ins and clock-outs with the server's time, the GPS samples, the
 *   checks that ran (risk_flags) and the outcome: accepted, flagged (manager review), rejected
 *   (kept for the audit trail, not counted) or void (corrected by a manager).
 *
 * Permissions: attendance.clock (cashier, warehouse, branch manager), attendance.view_location
 * (branch manager, accountant), attendance.manage (branch manager). Geofence settings need
 * settings.manage (owner), so nobody widens their own radius.
 */
const TABLE_OPTIONS = 'ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci';

const GRANTS = [
    ['attendance.clock', ['branch_manager', 'cashier', 'warehouse']],
    ['attendance.view_location', ['branch_manager', 'accountant']],
    ['attendance.manage', ['branch_manager']],
];

exports.up = async function (knex) {
    await knex.raw(`
        CREATE TABLE \`attendance_sites\` (
            \`location_id\` int NOT NULL,
            \`enabled\` tinyint(1) NOT NULL DEFAULT 0,
            \`latitude\` decimal(10,7) NULL,
            \`longitude\` decimal(10,7) NULL,
            \`radius_m\` int NOT NULL DEFAULT 100,
            \`require_selfie\` tinyint(1) NOT NULL DEFAULT 1,
            \`require_qr\` tinyint(1) NOT NULL DEFAULT 1,
            \`require_for_shift\` tinyint(1) NOT NULL DEFAULT 1,
            \`qr_secret\` char(64) NOT NULL,
            \`updated_by\` int NULL,
            \`updated_at\` datetime(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
            PRIMARY KEY (\`location_id\`),
            CONSTRAINT \`fk_asite_location\` FOREIGN KEY (\`location_id\`) REFERENCES \`locations\` (\`id\`) ON DELETE CASCADE,
            CONSTRAINT \`fk_asite_updated_by\` FOREIGN KEY (\`updated_by\`) REFERENCES \`users\` (\`id\`) ON DELETE SET NULL
        ) ${TABLE_OPTIONS}
    `);
    await knex.raw(`
        CREATE TABLE \`attendance_devices\` (
            \`id\` char(36) NOT NULL,
            \`kind\` enum('personal','kiosk') NOT NULL,
            \`user_id\` int NULL,
            \`location_id\` int NULL,
            \`device_uid\` varchar(64) NOT NULL,
            \`label\` varchar(100) NULL,
            \`platform\` varchar(20) NULL,
            \`status\` enum('pending','active','revoked') NOT NULL DEFAULT 'pending',
            \`requested_at\` datetime(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
            \`approved_by\` int NULL,
            \`approved_at\` datetime(3) NULL,
            \`revoked_by\` int NULL,
            \`revoked_at\` datetime(3) NULL,
            \`revoke_reason\` varchar(255) NULL,
            \`last_seen_at\` datetime(3) NULL,
            PRIMARY KEY (\`id\`),
            KEY \`idx_adev_uid\` (\`device_uid\`, \`status\`),
            KEY \`idx_adev_user\` (\`user_id\`, \`status\`),
            KEY \`idx_adev_location\` (\`location_id\`, \`kind\`, \`status\`),
            CONSTRAINT \`fk_adev_user\` FOREIGN KEY (\`user_id\`) REFERENCES \`users\` (\`id\`) ON DELETE CASCADE,
            CONSTRAINT \`fk_adev_location\` FOREIGN KEY (\`location_id\`) REFERENCES \`locations\` (\`id\`) ON DELETE CASCADE,
            CONSTRAINT \`fk_adev_approved_by\` FOREIGN KEY (\`approved_by\`) REFERENCES \`users\` (\`id\`) ON DELETE SET NULL,
            CONSTRAINT \`fk_adev_revoked_by\` FOREIGN KEY (\`revoked_by\`) REFERENCES \`users\` (\`id\`) ON DELETE SET NULL
        ) ${TABLE_OPTIONS}
    `);
    await knex.raw(`
        CREATE TABLE \`attendance_challenges\` (
            \`id\` char(36) NOT NULL,
            \`user_id\` int NOT NULL,
            \`device_id\` char(36) NOT NULL,
            \`location_id\` int NOT NULL,
            \`mode\` enum('phone','kiosk') NOT NULL,
            \`expires_at\` datetime(3) NOT NULL,
            \`used_at\` datetime(3) NULL,
            \`created_at\` datetime(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
            PRIMARY KEY (\`id\`),
            KEY \`idx_achal_expires\` (\`expires_at\`),
            CONSTRAINT \`fk_achal_user\` FOREIGN KEY (\`user_id\`) REFERENCES \`users\` (\`id\`) ON DELETE CASCADE,
            CONSTRAINT \`fk_achal_device\` FOREIGN KEY (\`device_id\`) REFERENCES \`attendance_devices\` (\`id\`) ON DELETE CASCADE,
            CONSTRAINT \`fk_achal_location\` FOREIGN KEY (\`location_id\`) REFERENCES \`locations\` (\`id\`) ON DELETE CASCADE
        ) ${TABLE_OPTIONS}
    `);
    await knex.raw(`
        CREATE TABLE \`attendance_events\` (
            \`id\` char(36) NOT NULL,
            \`user_id\` int NOT NULL,
            \`location_id\` int NOT NULL,
            \`type\` enum('in','out') NOT NULL,
            \`occurred_at\` datetime(3) NOT NULL,
            \`source\` enum('phone','kiosk','manual') NOT NULL,
            \`device_id\` char(36) NULL,
            \`device_time\` datetime(3) NULL,
            \`latitude\` decimal(10,7) NULL,
            \`longitude\` decimal(10,7) NULL,
            \`accuracy_m\` decimal(8,2) NULL,
            \`distance_m\` int NULL,
            \`gps_samples\` json NULL,
            \`qr_ok\` tinyint(1) NULL,
            \`selfie_path\` varchar(255) NULL,
            \`selfie_purged_at\` datetime(3) NULL,
            \`liveness\` json NULL,
            \`risk_flags\` json NULL,
            \`risk_score\` int NOT NULL DEFAULT 0,
            \`status\` enum('accepted','flagged','rejected','void') NOT NULL,
            \`note\` varchar(500) NULL,
            \`created_by\` int NULL,
            \`reviewed_by\` int NULL,
            \`reviewed_at\` datetime(3) NULL,
            \`review_note\` varchar(500) NULL,
            \`voided_by\` int NULL,
            \`voided_at\` datetime(3) NULL,
            \`void_reason\` varchar(500) NULL,
            \`ip\` varchar(45) NULL,
            \`user_agent\` varchar(255) NULL,
            \`created_at\` datetime(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
            PRIMARY KEY (\`id\`),
            KEY \`idx_aev_user_time\` (\`user_id\`, \`occurred_at\`),
            KEY \`idx_aev_location_time\` (\`location_id\`, \`occurred_at\`),
            KEY \`idx_aev_status\` (\`status\`, \`location_id\`),
            KEY \`idx_aev_selfie\` (\`selfie_purged_at\`, \`occurred_at\`),
            CONSTRAINT \`fk_aev_user\` FOREIGN KEY (\`user_id\`) REFERENCES \`users\` (\`id\`) ON DELETE RESTRICT,
            CONSTRAINT \`fk_aev_location\` FOREIGN KEY (\`location_id\`) REFERENCES \`locations\` (\`id\`) ON DELETE RESTRICT,
            CONSTRAINT \`fk_aev_device\` FOREIGN KEY (\`device_id\`) REFERENCES \`attendance_devices\` (\`id\`) ON DELETE SET NULL,
            CONSTRAINT \`fk_aev_created_by\` FOREIGN KEY (\`created_by\`) REFERENCES \`users\` (\`id\`) ON DELETE SET NULL,
            CONSTRAINT \`fk_aev_reviewed_by\` FOREIGN KEY (\`reviewed_by\`) REFERENCES \`users\` (\`id\`) ON DELETE SET NULL,
            CONSTRAINT \`fk_aev_voided_by\` FOREIGN KEY (\`voided_by\`) REFERENCES \`users\` (\`id\`) ON DELETE SET NULL
        ) ${TABLE_OPTIONS}
    `);

    for (const [permission, roles] of GRANTS) {
        await knex.raw(
            `INSERT IGNORE INTO \`role_permissions\` (\`role_id\`, \`permission\`)
             SELECT \`id\`, ? FROM \`roles\` WHERE \`code\` IN (${roles.map(() => '?').join(', ')})`,
            [permission, ...roles]
        );
    }
};

exports.down = async function (knex) {
    await knex.raw("DELETE FROM `role_permissions` WHERE `permission` IN ('attendance.clock', 'attendance.view_location', 'attendance.manage')");
    await knex.raw('DROP TABLE IF EXISTS `attendance_events`');
    await knex.raw('DROP TABLE IF EXISTS `attendance_challenges`');
    await knex.raw('DROP TABLE IF EXISTS `attendance_devices`');
    await knex.raw('DROP TABLE IF EXISTS `attendance_sites`');
};
