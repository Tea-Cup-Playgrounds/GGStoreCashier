const express = require('express');
const pool = require('../db');
const { authenticateToken, requirePermission } = require('../middleware/auth');
const { logAudit } = require('../services/audit');
const shifts = require('../services/shifts');
const attendance = require('../services/attendance');
const { AppError, withTransaction } = require('../utils/transaction');
const { requireLocation, parseMoney } = require('../utils/request');
const { uuidv7 } = require('../utils/uuid');

// Cashier shifts. Optional (a sale may have no session), one active session per user per location.
// Lifecycle (see services/shifts.js):  open → closing (cashier counted, cancellable) → closed at 00:00.
// Closing compares counted cash with expected cash:
//   expected = opening cash + cash received (net of change) - cash refunds, voided sales excluded.
const router = express.Router();

router.use(authenticateToken);

const canSeeSession = (req, session) =>
    session.opened_by === req.user.id || req.access.can('cash_session.view_all', session.location_id);

const canClose = (req, session) =>
    (session.opened_by === req.user.id && req.access.can('cash_session.close', session.location_id)) ||
    req.access.can('cash_session.view_all', session.location_id);

// The caller's active (open or closing) session at a location, or null. Finalizes overdue closings
// first and, when the branch has auto-open on and its time has passed, opens one automatically.
router.get('/current', requirePermission('sales.create'), requireLocation, async (req, res) => {
    try {
        await shifts.finalizeDueClosings();
        const find = async () => {
            const [[row]] = await pool.execute(
                "SELECT id FROM cash_sessions WHERE location_id = ? AND opened_by = ? AND status IN ('open','closing') ORDER BY opened_at DESC LIMIT 1",
                [req.locationId, req.user.id]
            );
            return row ? row.id : null;
        };
        let id = await find();
        let autoOpened = false;
        if (!id && req.access.can('cash_session.open', req.locationId)) {
            id = await shifts.maybeAutoOpen(req, req.locationId);
            autoOpened = Boolean(id);
            if (!id) id = await find(); // another device may have opened one meanwhile
        }
        res.json({
            session: id ? await shifts.loadSession(pool, id) : null,
            auto_opened: autoOpened,
            settings: await shifts.loadShiftSettings(pool, req.locationId),
        });
    } catch (error) {
        console.error('Get current session error:', error);
        res.status(500).json({ error: 'Gagal mengambil data shift' });
    }
});

// GET /api/cash-sessions?location_id=  — own sessions, or all with cash_session.view_all.
router.get('/', requirePermission('sales.create'), requireLocation, async (req, res) => {
    try {
        const all = req.access.can('cash_session.view_all', req.locationId);
        const [sessions] = await pool.execute(
            `SELECT cs.id, cs.status, cs.opened_at, cs.closed_at, cs.close_requested_at, cs.opening_cash, cs.expected_cash,
                    cs.counted_cash, cs.difference, cs.auto_opened, ou.name AS opened_by_name
             FROM cash_sessions cs LEFT JOIN users ou ON ou.id = cs.opened_by
             WHERE cs.location_id = ? ${all ? '' : 'AND cs.opened_by = ?'}
             ORDER BY cs.opened_at DESC LIMIT 100`,
            all ? [req.locationId] : [req.locationId, req.user.id]
        );
        res.json({ sessions });
    } catch (error) {
        console.error('Get sessions error:', error);
        res.status(500).json({ error: 'Gagal mengambil data shift' });
    }
});

router.get('/:id', async (req, res) => {
    try {
        const session = await shifts.loadSession(pool, req.params.id);
        if (!session) return res.status(404).json({ error: 'Shift tidak ditemukan' });
        if (!canSeeSession(req, session)) return res.status(403).json({ error: 'Akses tidak diizinkan' });
        res.json({ session });
    } catch (error) {
        console.error('Get session error:', error);
        res.status(500).json({ error: 'Gagal mengambil data shift' });
    }
});

// Body: { location_id, opening_cash }
router.post('/', requirePermission('cash_session.open'), requireLocation, async (req, res) => {
    const opening = req.body.opening_cash === undefined ? 0 : parseMoney(req.body.opening_cash);
    if (Number.isNaN(opening)) return res.status(400).json({ error: 'Modal awal tidak valid' });

    await shifts.finalizeDueClosings();
    const result = await withTransaction(res, 'Gagal membuka shift', async (conn) => {
        const [active] = await conn.execute(
            "SELECT id, status FROM cash_sessions WHERE location_id = ? AND opened_by = ? AND status IN ('open','closing') FOR UPDATE",
            [req.locationId, req.user.id]
        );
        if (active.some((s) => s.status === 'open')) throw new AppError('Anda masih memiliki shift yang terbuka di lokasi ini', 409);
        if (active.length > 0) {
            throw new AppError('Shift sebelumnya sedang dalam proses tutup (otomatis pukul 00:00). Batalkan penutupannya untuk lanjut berjualan, atau tutup final sekarang.', 409);
        }
        // Where attendance is on, only someone clocked in here may open the drawer.
        const blocked = await attendance.shiftBlockedReason(conn, req.user.id, req.locationId);
        if (blocked) throw new AppError(blocked, 409);
        const id = uuidv7();
        await conn.execute(
            'INSERT INTO cash_sessions (id, location_id, device_id, opened_by, opened_at, opening_cash) VALUES (?, ?, ?, ?, NOW(3), ?)',
            [id, req.locationId, req.deviceId || null, req.user.id, opening]
        );
        await logAudit(conn, req, { action: 'open', entity: 'cash_session', entityId: id, locationId: req.locationId, after: { opening_cash: opening } });
        return shifts.loadSession(conn, id);
    });
    if (result) res.status(201).json({ message: 'Shift dibuka', session: result });
});

// Body: { counted_cash, note, immediate? }
// Default: the shift becomes `closing` and is finalized at 00:00 (cancellable until then).
// immediate: true finalizes now (old behaviour), e.g. to start a second shift the same day.
// A difference is posted to the cash over/short account when the shift is finalized.
router.post('/:id/close', async (req, res) => {
    const counted = parseMoney(req.body.counted_cash);
    if (Number.isNaN(counted)) return res.status(400).json({ error: 'Jumlah kas dihitung wajib diisi' });
    const immediate = req.body.immediate === true;

    const result = await withTransaction(res, 'Gagal menutup shift', async (conn) => {
        const [[session]] = await conn.execute('SELECT * FROM cash_sessions WHERE id = ? FOR UPDATE', [req.params.id]);
        if (!session) throw new AppError('Shift tidak ditemukan', 404);
        if (!canClose(req, session)) throw new AppError('Akses tidak diizinkan', 403);
        if (session.status === 'closed') throw new AppError('Shift ini sudah ditutup');

        // A recount while closing just replaces the earlier count.
        await conn.execute(
            `UPDATE cash_sessions SET status = 'closing', close_requested_at = NOW(3), close_requested_by = ?, counted_cash = ?, note = ?
             WHERE id = ?`,
            [req.user.id, counted, req.body.note || null, session.id]
        );
        const [[updated]] = await conn.execute('SELECT * FROM cash_sessions WHERE id = ? FOR UPDATE', [session.id]);
        if (immediate) {
            await shifts.finalize(conn, updated, { req, closedBy: req.user.id });
        } else {
            await logAudit(conn, req, {
                action: 'close_requested', entity: 'cash_session', entityId: session.id, locationId: session.location_id,
                after: { counted },
            });
        }
        return shifts.loadSession(conn, session.id);
    });
    if (!result) return;
    if (immediate) {
        const diff = Number(result.difference);
        return res.json({ message: diff === 0 ? 'Shift ditutup, kas sesuai' : `Shift ditutup, selisih kas ${diff > 0 ? '+' : ''}${diff}`, session: result });
    }
    res.json({ message: 'Shift akan ditutup otomatis pukul 00:00. Sampai saat itu penutupan masih bisa dibatalkan.', session: result });
});

// Undo a close request before 00:00: the same shift is open again and selling continues.
router.post('/:id/cancel-close', async (req, res) => {
    await shifts.finalizeDueClosings();
    const result = await withTransaction(res, 'Gagal membatalkan penutupan shift', async (conn) => {
        const [[session]] = await conn.execute('SELECT * FROM cash_sessions WHERE id = ? FOR UPDATE', [req.params.id]);
        if (!session) throw new AppError('Shift tidak ditemukan', 404);
        if (!canClose(req, session)) throw new AppError('Akses tidak diizinkan', 403);
        if (session.status === 'closed') throw new AppError('Shift ini sudah ditutup final (lewat 00:00) dan tidak bisa dibuka lagi', 409);
        if (session.status !== 'closing') throw new AppError('Shift ini tidak sedang ditutup', 409);

        const [other] = await conn.execute(
            "SELECT id FROM cash_sessions WHERE location_id = ? AND opened_by = ? AND status = 'open' AND id <> ? FOR UPDATE",
            [session.location_id, session.opened_by, session.id]
        );
        if (other.length > 0) throw new AppError('Kasir ini sudah membuka shift lain; tutup shift itu dulu', 409);

        await conn.execute(
            `UPDATE cash_sessions SET status = 'open', close_requested_at = NULL, close_requested_by = NULL, counted_cash = NULL, note = NULL
             WHERE id = ?`,
            [session.id]
        );
        await logAudit(conn, req, {
            action: 'close_cancelled', entity: 'cash_session', entityId: session.id, locationId: session.location_id,
            before: { counted: session.counted_cash === null ? null : Number(session.counted_cash) },
        });
        return shifts.loadSession(conn, session.id);
    });
    if (result) res.json({ message: 'Penutupan dibatalkan, shift dilanjutkan', session: result });
});

module.exports = router;
