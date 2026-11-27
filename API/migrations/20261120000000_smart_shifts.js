/**
 * Smart shifts.
 *
 * Closing a shift is now a request: the cashier counts the drawer and the shift becomes
 * `closing`. It is finalized (expected cash, difference, journal) at the first 00:00 after the
 * request, so an accidental close can be cancelled the same day instead of forcing a new shift.
 * `closed_at` is set to the moment the cashier closed, not to midnight.
 *
 * Per-branch auto-open lives in locations.settings.shift (no column needed):
 *   { "auto_open": false, "auto_open_time": "08:00", "opening_cash": 0 }
 */
exports.up = async function (knex) {
    await knex.raw(`
        ALTER TABLE \`cash_sessions\`
            MODIFY \`status\` enum('open','closing','closed') NOT NULL DEFAULT 'open',
            ADD COLUMN \`close_requested_at\` datetime(3) NULL AFTER \`opening_cash\`,
            ADD COLUMN \`close_requested_by\` int NULL AFTER \`close_requested_at\`,
            ADD COLUMN \`auto_opened\` tinyint(1) NOT NULL DEFAULT 0 AFTER \`close_requested_by\`,
            ADD KEY \`idx_cs_closing\` (\`status\`, \`close_requested_at\`),
            ADD KEY \`idx_cs_opened_by_day\` (\`location_id\`, \`opened_by\`, \`opened_at\`),
            ADD CONSTRAINT \`fk_cs_close_requested_by\` FOREIGN KEY (\`close_requested_by\`) REFERENCES \`users\` (\`id\`) ON DELETE SET NULL
    `);
};

exports.down = async function (knex) {
    const [[pending]] = await knex.raw("SELECT COUNT(*) AS n FROM cash_sessions WHERE status = 'closing'");
    if (Number(pending.n) > 0) {
        throw new Error('Masih ada shift berstatus closing; tunggu sampai ditutup (00:00) sebelum rollback.');
    }
    await knex.raw(`
        ALTER TABLE \`cash_sessions\`
            DROP FOREIGN KEY \`fk_cs_close_requested_by\`,
            DROP KEY \`idx_cs_closing\`,
            DROP KEY \`idx_cs_opened_by_day\`,
            DROP COLUMN \`auto_opened\`,
            DROP COLUMN \`close_requested_by\`,
            DROP COLUMN \`close_requested_at\`,
            MODIFY \`status\` enum('open','closed') NOT NULL DEFAULT 'open'
    `);
};
