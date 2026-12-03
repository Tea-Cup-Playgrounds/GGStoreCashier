const pool = require('../db');
const { shiftBlockedReason } = require('./attendance');
const posting = require('./posting');
const { logAudit } = require('./audit');
const { uuidv7 } = require('../utils/uuid');

// Smart shifts (see migrations/20261120000000_smart_shifts.js).
//   open     selling allowed
//   closing  cashier counted the drawer; selling paused; can be cancelled until 00:00
//   closed   finalized at the first 00:00 after the request (or at once with `immediate`)
// "Day" is the server's local day, the same clock MySQL's NOW()/CURDATE() use.

const round2 = (n) => Math.round(n * 100) / 100;

const DEFAULT_SETTINGS = Object.freeze({ auto_open: false, auto_open_time: '08:00', opening_cash: 0 });
const TIME_RE = /^([01]\d|2[0-3]):[0-5]\d$/;

/** Validates locations.settings.shift. Returns an error message, or null when valid/absent. */
const validateShiftSettings = (shift) => {
    if (shift === undefined || shift === null) return null;
    if (typeof shift !== 'object' || Array.isArray(shift)) return 'settings.shift harus berupa object';
    if (shift.auto_open !== undefined && typeof shift.auto_open !== 'boolean') return 'settings.shift.auto_open harus true/false';
    if (shift.auto_open_time !== undefined && !TIME_RE.test(String(shift.auto_open_time))) {
        return 'settings.shift.auto_open_time harus berformat JJ:MM (00:00–23:59)';
    }
    if (shift.opening_cash !== undefined) {
        const n = Number(shift.opening_cash);
        if (!Number.isFinite(n) || n < 0) return 'settings.shift.opening_cash harus angka ≥ 0';
    }
    return null;
};

const settingsOf = (locationSettings) => {
    let s = locationSettings;
    if (typeof s === 'string') {
        try { s = JSON.parse(s); } catch (_) { s = null; }
    }
    const shift = s && typeof s === 'object' && s.shift && typeof s.shift === 'object' ? s.shift : {};
    return {
        auto_open: shift.auto_open === true,
        auto_open_time: TIME_RE.test(String(shift.auto_open_time)) ? String(shift.auto_open_time) : DEFAULT_SETTINGS.auto_open_time,
        opening_cash: Number.isFinite(Number(shift.opening_cash)) && Number(shift.opening_cash) >= 0 ? Number(shift.opening_cash) : 0,
    };
};

const loadShiftSettings = async (db, locationId) => {
    const [[loc]] = await db.execute('SELECT settings FROM locations WHERE id = ?', [locationId]);
    return settingsOf(loc ? loc.settings : null);
};

// Totals for a session: per payment method, plus the expected cash in the drawer.
//   expected = opening cash + cash received (net of change) - cash refunds, voided sales excluded.
const summarize = async (db, session) => {
    const [methods] = await db.execute(
        `SELECT pm.id, pm.name, pm.type, COALESCE(SUM(sp.amount), 0) AS amount, COUNT(DISTINCT s.id) AS sales
         FROM sales s
         JOIN sale_payments sp ON sp.sale_id = s.id
         JOIN payment_methods pm ON pm.id = sp.payment_method_id
         WHERE s.cash_session_id = ? AND s.status <> 'voided'
         GROUP BY pm.id, pm.name, pm.type ORDER BY pm.sort_order`,
        [session.id]
    );
    const [[sales]] = await db.execute(
        `SELECT COUNT(*) AS count, COALESCE(SUM(grand_total), 0) AS total, COALESCE(SUM(change_total), 0) AS change_total
         FROM sales WHERE cash_session_id = ? AND status <> 'voided'`,
        [session.id]
    );
    const [[refunds]] = await db.execute(
        `SELECT COALESCE(SUM(r.refund_total), 0) AS cash_refunds
         FROM sale_returns r JOIN payment_methods pm ON pm.id = r.refund_method_id
         WHERE r.cash_session_id = ? AND pm.type = 'cash'`,
        [session.id]
    );
    const cashReceived = methods.filter((m) => m.type === 'cash').reduce((s, m) => s + Number(m.amount), 0);
    const expected = round2(Number(session.opening_cash) + cashReceived - Number(sales.change_total) - Number(refunds.cash_refunds));
    return {
        sales_count: Number(sales.count),
        sales_total: Number(sales.total),
        change_total: Number(sales.change_total),
        cash_refunds: Number(refunds.cash_refunds),
        by_method: methods.map((m) => ({ ...m, amount: Number(m.amount), sales: Number(m.sales) })),
        expected_cash: expected,
    };
};

const loadSession = async (db, id) => {
    const [[session]] = await db.execute(
        `SELECT cs.*, l.code AS location_code, l.name AS location_name, ou.name AS opened_by_name,
                cu.name AS closed_by_name, ru.name AS close_requested_by_name
         FROM cash_sessions cs
         JOIN locations l ON l.id = cs.location_id
         LEFT JOIN users ou ON ou.id = cs.opened_by
         LEFT JOIN users cu ON cu.id = cs.closed_by
         LEFT JOIN users ru ON ru.id = cs.close_requested_by
         WHERE cs.id = ?`,
        [id]
    );
    if (!session) return null;
    const summary = await summarize(db, session);
    // While closing, show the difference the count would give if it were finalized now.
    const pendingDifference = session.status === 'closing' && session.counted_cash !== null
        ? round2(Number(session.counted_cash) - summary.expected_cash)
        : null;
    return { ...session, auto_opened: Boolean(session.auto_opened), pending_difference: pendingDifference, summary };
};

/**
 * Finalizes one session inside the caller's transaction (row must be locked FOR UPDATE).
 * closedBy/closedAt default to whoever requested the close and when.
 */
const finalize = async (conn, session, { req = null, closedBy = null, closedAt = null } = {}) => {
    const { expected_cash: expected } = await summarize(conn, session);
    const counted = Number(session.counted_cash);
    const difference = round2(counted - expected);
    const by = closedBy || session.close_requested_by || session.opened_by;
    await conn.execute(
        `UPDATE cash_sessions SET status = 'closed', closed_by = ?, closed_at = COALESCE(?, close_requested_at, NOW(3)),
                expected_cash = ?, difference = ?
         WHERE id = ?`,
        [by, closedAt, expected, difference, session.id]
    );
    const auditReq = req || { user: { id: by }, deviceId: null, ip: null };
    await posting.postCashSessionClose(conn, { userId: by, deviceId: auditReq.deviceId || null }, session.id);
    await logAudit(conn, auditReq, {
        action: 'close', entity: 'cash_session', entityId: session.id, locationId: session.location_id,
        after: { expected, counted, difference, finalized: req ? 'immediate' : 'midnight' },
    });
    return { expected, counted, difference };
};

/**
 * Closes every `closing` session whose request was made before today (i.e. 00:00 has passed).
 * Safe to call often and concurrently: each session is locked and re-checked.
 */
const finalizeDueClosings = async () => {
    const [due] = await pool.execute(
        "SELECT id FROM cash_sessions WHERE status = 'closing' AND close_requested_at < CURDATE() ORDER BY close_requested_at LIMIT 200"
    );
    let done = 0;
    for (const { id } of due) {
        const conn = await pool.getConnection();
        try {
            await conn.beginTransaction();
            const [[s]] = await conn.execute('SELECT * FROM cash_sessions WHERE id = ? FOR UPDATE', [id]);
            if (s && s.status === 'closing' && new Date(s.close_requested_at) < startOfToday()) {
                await finalize(conn, s);
                done += 1;
            }
            await conn.commit();
        } catch (error) {
            await conn.rollback();
            console.error(`Finalize shift ${id} failed:`, error.message);
        } finally {
            conn.release();
        }
    }
    return done;
};

const startOfToday = () => {
    const d = new Date();
    d.setHours(0, 0, 0, 0);
    return d;
};

/** "HH:MM" reached today on the server clock? */
const timeReached = (hhmm, now = new Date()) => {
    const [h, m] = hhmm.split(':').map(Number);
    return now.getHours() * 60 + now.getMinutes() >= h * 60 + m;
};

/**
 * Auto-open: when the branch enables it and its time has passed, the first time a cashier opens
 * the till that day a shift is opened for them with the branch's default opening cash.
 * At most once per cashier per day, so a shift they closed today is never reopened behind their back.
 * Returns the new session id, or null. Caller checks permission and that no shift is open.
 */
const maybeAutoOpen = async (req, locationId) => {
    const settings = await loadShiftSettings(pool, locationId);
    if (!settings.auto_open || !timeReached(settings.auto_open_time)) return null;
    // Where attendance is on, the shift opens only for someone clocked in at this location.
    if (await shiftBlockedReason(pool, req.user.id, locationId)) return null;

    const conn = await pool.getConnection();
    try {
        await conn.beginTransaction();
        const [mine] = await conn.execute(
            `SELECT id, status, opened_at FROM cash_sessions
             WHERE location_id = ? AND opened_by = ? AND (status IN ('open','closing') OR opened_at >= CURDATE())
             FOR UPDATE`,
            [locationId, req.user.id]
        );
        if (mine.length > 0) {
            await conn.commit();
            return null;
        }
        const id = uuidv7();
        await conn.execute(
            `INSERT INTO cash_sessions (id, location_id, device_id, opened_by, opened_at, opening_cash, auto_opened)
             VALUES (?, ?, ?, ?, NOW(3), ?, 1)`,
            [id, locationId, req.deviceId || null, req.user.id, settings.opening_cash]
        );
        await logAudit(conn, req, {
            action: 'open', entity: 'cash_session', entityId: id, locationId,
            after: { opening_cash: settings.opening_cash, auto_opened: true, auto_open_time: settings.auto_open_time },
        });
        await conn.commit();
        return id;
    } catch (error) {
        await conn.rollback();
        throw error;
    } finally {
        conn.release();
    }
};

let timer = null;
/** Runs finalizeDueClosings now and every minute (server start). */
const startShiftScheduler = () => {
    if (timer) return;
    const tick = () => finalizeDueClosings()
        .then((n) => { if (n > 0) console.log(`Shift: ${n} shift ditutup otomatis (lewat 00:00)`); })
        .catch((e) => console.error('Shift scheduler error:', e.message));
    tick();
    timer = setInterval(tick, 60 * 1000);
    if (timer.unref) timer.unref();
};

module.exports = {
    DEFAULT_SETTINGS,
    validateShiftSettings,
    settingsOf,
    loadShiftSettings,
    summarize,
    loadSession,
    finalize,
    finalizeDueClosings,
    maybeAutoOpen,
    startShiftScheduler,
    timeReached,
};
