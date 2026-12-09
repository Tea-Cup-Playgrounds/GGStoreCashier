const express = require('express');
const crypto = require('crypto');
const bcrypt = require('bcrypt');
const multer = require('multer');
const pool = require('../db');
const { authenticateToken, requirePermission } = require('../middleware/auth');
const { logAudit } = require('../services/audit');
const { loadAccess } = require('../services/access');
const att = require('../services/attendance');
const { AppError, withTransaction } = require('../utils/transaction');
const { parseDate } = require('../utils/request');
const { uuidv7 } = require('../utils/uuid');

// Attendance (absensi). See services/attendance.js for the checks every clock-in goes through.
//
// Two ways to clock in:
//   phone  the employee's own phone, registered once and approved by a manager (one device per
//          employee, one employee per device). GPS samples are required, plus the rotating QR
//          shown on the store's kiosk when the site asks for it.
//   kiosk  the store's tablet, registered to one location by a manager. Employees pick their
//          name and enter their PIN; the tablet's session (whoever is logged in) carries the call.
// Every clock-in needs a fresh one-time challenge (POST /challenge) and, by default, a selfie.
// Time is always the server's. Records are never edited: a manager reviews flagged ones, voids
// mistakes (with a reason) and adds manual entries, which are always marked.
const router = express.Router();
router.use(authenticateToken);

const VIEW_PERMISSIONS = ['attendance.view_location', 'attendance.manage'];
const UID = /^[A-Za-z0-9-]{16,64}$/;
const hhmm = (d) => `${String(d.getHours()).padStart(2, '0')}.${String(d.getMinutes()).padStart(2, '0')}`;
const bool = (v) => v === true || v === 1 || v === '1' || v === 'true';
const json = (v) => (v === null || v === undefined ? null : typeof v === 'string' ? JSON.parse(v) : v);

const handle = (fallback, fn) => async (req, res) => {
    try {
        await fn(req, res);
    } catch (error) {
        if (error instanceof AppError) return res.status(error.status).json({ error: error.message });
        console.error(`${fallback}:`, error);
        res.status(500).json({ error: fallback });
    }
};

// Locations whose attendance the user may read: ids, or null for every location.
const viewScope = (access) => access.locationsForAny(...VIEW_PERMISSIONS);
const canView = (access, locationId) => VIEW_PERMISSIONS.some((p) => access.can(p, locationId));

const publicSite = (site) => site && {
    enabled: site.enabled,
    latitude: site.latitude,
    longitude: site.longitude,
    radius_m: site.radius_m,
    require_selfie: site.require_selfie,
    require_qr: site.require_qr,
    require_for_shift: site.require_for_shift,
};

const shapeEvent = (row) => {
    const { selfie_path: selfiePath, gps_samples: samples, liveness, risk_flags: flags, ip, user_agent: userAgent, ...rest } = row;
    return {
        ...rest,
        latitude: rest.latitude === null ? null : Number(rest.latitude),
        longitude: rest.longitude === null ? null : Number(rest.longitude),
        accuracy_m: rest.accuracy_m === null ? null : Number(rest.accuracy_m),
        qr_ok: rest.qr_ok === null ? null : !!rest.qr_ok,
        has_selfie: !!selfiePath,
        gps_samples: json(samples),
        liveness: json(liveness),
        flags: att.describeFlags(json(flags)),
        ip,
        user_agent: userAgent,
    };
};

const EVENT_SELECT = `
    SELECT e.*, u.name AS user_name, l.code AS location_code, l.name AS location_name,
           d.label AS device_label, d.kind AS device_kind, d.platform AS device_platform,
           cb.name AS created_by_name, rb.name AS reviewed_by_name, vb.name AS voided_by_name
    FROM attendance_events e
    JOIN users u ON u.id = e.user_id
    JOIN locations l ON l.id = e.location_id
    LEFT JOIN attendance_devices d ON d.id = e.device_id
    LEFT JOIN users cb ON cb.id = e.created_by
    LEFT JOIN users rb ON rb.id = e.reviewed_by
    LEFT JOIN users vb ON vb.id = e.voided_by`;

const loadEvent = async (db, id) => {
    const [[row]] = await db.execute(`${EVENT_SELECT} WHERE e.id = ?`, [id]);
    return row ? shapeEvent(row) : null;
};

const loadDevice = async (db, id) => {
    const [[row]] = await db.execute(
        `SELECT d.*, u.name AS user_name, l.code AS location_code, ab.name AS approved_by_name, rb.name AS revoked_by_name
         FROM attendance_devices d
         LEFT JOIN users u ON u.id = d.user_id
         LEFT JOIN locations l ON l.id = d.location_id
         LEFT JOIN users ab ON ab.id = d.approved_by
         LEFT JOIN users rb ON rb.id = d.revoked_by
         WHERE d.id = ?`,
        [id]
    );
    return row || null;
};

// ── the employee ─────────────────────────────────────────────────────────────

// GET /api/attendance/me?device_uid=  — everything the clock-in screen needs.
router.get('/me', handle('Gagal mengambil data absensi', async (req, res) => {
    if (!req.access.can('attendance.clock')) return res.status(403).json({ error: 'Akses tidak diizinkan' });
    const scope = req.access.locationsFor('attendance.clock');
    const [locations] = await pool.execute(
        `SELECT l.id, l.code, l.name, l.type FROM locations l WHERE l.is_active = 1 AND l.deleted_at IS NULL ORDER BY l.type = 'warehouse', l.code`
    );
    const mine = [];
    for (const l of locations.filter((x) => scope === null || scope.includes(x.id))) {
        const site = await att.loadSite(pool, l.id);
        if (scope === null && !site?.enabled) continue; // head office: only places where attendance is on
        mine.push({ ...l, site: publicSite(site) });
    }
    const uid = String(req.query.device_uid || '');
    const [devices] = await pool.execute(
        "SELECT id, device_uid, label, platform, status, requested_at, approved_at, revoke_reason FROM attendance_devices WHERE kind = 'personal' AND user_id = ? ORDER BY requested_at DESC",
        [req.user.id]
    );
    const [[user]] = await pool.execute('SELECT pin_hash IS NOT NULL AS has_pin FROM users WHERE id = ?', [req.user.id]);
    const state = await att.todayState(pool, req.user.id);
    const [events] = await pool.execute(`${EVENT_SELECT} WHERE e.user_id = ? AND e.occurred_at >= ? ORDER BY e.occurred_at DESC`, [req.user.id, att.startOfToday()]);
    res.json({
        server_time: new Date().toISOString(),
        locations: mine,
        device: devices.find((d) => d.device_uid === uid) || null,
        has_other_active_device: devices.some((d) => d.status === 'active' && d.device_uid !== uid),
        has_pin: !!Number(user.has_pin),
        today: { open: state.open, last: state.last },
        events: events.map(shapeEvent),
    });
}));

// Body: { device_uid, platform, label }. Registers this phone for the signed-in employee; a
// manager approves it before it can be used. One device per employee, one employee per device.
router.post('/devices', async (req, res) => {
    if (!req.access.can('attendance.clock')) return res.status(403).json({ error: 'Akses tidak diizinkan' });
    const uid = String(req.body.device_uid || '');
    if (!UID.test(uid)) return res.status(400).json({ error: 'ID perangkat tidak valid' });
    const result = await withTransaction(res, 'Gagal mendaftarkan perangkat', async (conn) => {
        const [taken] = await conn.execute(
            "SELECT d.*, u.name AS user_name FROM attendance_devices d LEFT JOIN users u ON u.id = d.user_id WHERE d.device_uid = ? AND d.status IN ('pending','active') FOR UPDATE",
            [uid]
        );
        if (taken.some((d) => d.kind === 'kiosk')) throw new AppError('Perangkat ini terdaftar sebagai kios absensi toko', 409);
        const other = taken.find((d) => d.user_id !== req.user.id);
        if (other) throw new AppError('Perangkat ini sudah dipakai akun lain untuk absensi. Satu HP hanya untuk satu karyawan.', 409);
        // Owners have nobody above them to approve their phone: it is approved by themselves at once
        // (recorded in the audit log), replacing their previous phone like an approval does.
        const selfApprove = req.access.isOwner;
        const approveOwn = async (deviceId) => {
            await conn.execute(
                "UPDATE attendance_devices SET status = 'revoked', revoked_by = ?, revoked_at = NOW(3), revoke_reason = 'Diganti perangkat baru' WHERE kind = 'personal' AND user_id = ? AND status = 'active' AND id <> ?",
                [req.user.id, req.user.id, deviceId]
            );
            await conn.execute("UPDATE attendance_devices SET status = 'active', approved_by = ?, approved_at = NOW(3) WHERE id = ?", [req.user.id, deviceId]);
            await logAudit(conn, req, { action: 'approve_device', entity: 'attendance_device', entityId: deviceId, after: { user_id: req.user.id, self_approved: true } });
        };
        const own = taken.find((d) => d.user_id === req.user.id);
        if (own) {
            if (selfApprove && own.status === 'pending') {
                await approveOwn(own.id);
                return { device: await loadDevice(conn, own.id), created: false, approved: true };
            }
            return { device: own, created: false };
        }

        // A new request replaces an older one still waiting.
        await conn.execute(
            "UPDATE attendance_devices SET status = 'revoked', revoked_at = NOW(3), revoke_reason = 'Diganti permintaan baru' WHERE kind = 'personal' AND user_id = ? AND status = 'pending'",
            [req.user.id]
        );
        const id = uuidv7();
        await conn.execute(
            "INSERT INTO attendance_devices (id, kind, user_id, device_uid, label, platform, status) VALUES (?, 'personal', ?, ?, ?, ?, 'pending')",
            [id, req.user.id, uid, String(req.body.label || '').trim().slice(0, 100) || null, String(req.body.platform || '').slice(0, 20) || null]
        );
        await logAudit(conn, req, { action: 'register_device', entity: 'attendance_device', entityId: id, after: { device_uid: uid } });
        if (selfApprove) await approveOwn(id);
        return { device: await loadDevice(conn, id), created: true, approved: selfApprove };
    });
    if (!result) return;
    const message = result.approved
        ? 'Perangkat didaftarkan dan langsung aktif'
        : result.created ? 'Perangkat didaftarkan, menunggu persetujuan manajer' : 'Perangkat sudah terdaftar';
    res.status(result.created ? 201 : 200).json({ message, device: result.device });
});

// Body: { password, pin } — the employee sets their 6-digit kiosk PIN (current password required).
router.post('/pin', handle('Gagal menyimpan PIN', async (req, res) => {
    if (!req.access.can('attendance.clock')) return res.status(403).json({ error: 'Akses tidak diizinkan' });
    const pin = String(req.body.pin || '');
    if (!/^\d{6}$/.test(pin)) return res.status(400).json({ error: 'PIN harus 6 angka' });
    if (/^(\d)\1{5}$/.test(pin) || '0123456789'.includes(pin) || '9876543210'.includes(pin)) {
        return res.status(400).json({ error: 'PIN terlalu mudah ditebak' });
    }
    const [[user]] = await pool.execute('SELECT password FROM users WHERE id = ?', [req.user.id]);
    if (!user || !(await bcrypt.compare(String(req.body.password || ''), user.password))) {
        return res.status(400).json({ error: 'Kata sandi salah' });
    }
    await pool.execute('UPDATE users SET pin_hash = ? WHERE id = ?', [await bcrypt.hash(pin, 10), req.user.id]);
    await logAudit(pool, req, { action: 'set_pin', entity: 'user', entityId: req.user.id });
    res.json({ message: 'PIN absensi disimpan' });
}));

// Body: { location_id, device_uid, mode: 'phone' | 'kiosk' } -> { nonce, expires_at, server_time }
router.post('/challenge', handle('Gagal memulai absen', async (req, res) => {
    const locationId = Number(req.body.location_id);
    const mode = req.body.mode === 'kiosk' ? 'kiosk' : 'phone';
    const uid = String(req.body.device_uid || '');
    if (!Number.isInteger(locationId)) return res.status(400).json({ error: 'location_id wajib diisi' });
    const [[device]] = await pool.execute(
        "SELECT * FROM attendance_devices WHERE device_uid = ? AND kind = ? AND status = 'active' ORDER BY approved_at DESC LIMIT 1",
        [uid, mode === 'kiosk' ? 'kiosk' : 'personal']
    );
    if (mode === 'phone') {
        if (!req.access.can('attendance.clock', locationId)) return res.status(403).json({ error: 'Anda tidak terdaftar untuk absen di lokasi ini' });
        if (!device || device.user_id !== req.user.id) return res.status(403).json({ error: 'HP ini belum disetujui untuk absen. Minta manajer menyetujuinya.' });
    } else {
        if (!device || device.location_id !== locationId) return res.status(403).json({ error: 'Tablet ini bukan kios absensi lokasi ini' });
        if (!['attendance.clock', 'attendance.manage'].some((p) => req.access.can(p, locationId))) return res.status(403).json({ error: 'Akses tidak diizinkan' });
    }
    const site = await att.loadSite(pool, locationId);
    if (!site?.enabled || site.latitude === null) return res.status(400).json({ error: 'Absensi belum diaktifkan di lokasi ini' });
    const id = crypto.randomUUID();
    const expires = new Date(Date.now() + att.CHALLENGE_SECONDS * 1000);
    await pool.execute(
        'INSERT INTO attendance_challenges (id, user_id, device_id, location_id, mode, expires_at) VALUES (?, ?, ?, ?, ?, ?)',
        [id, req.user.id, device.id, locationId, mode, expires]
    );
    res.json({ nonce: id, expires_at: expires.toISOString(), server_time: new Date().toISOString(), site: publicSite(site) });
}));

const selfieUpload = multer({ storage: multer.memoryStorage(), limits: { fileSize: 4 * 1024 * 1024, files: 1 } }).single('selfie');
const readSelfie = (req, res, next) => selfieUpload(req, res, (error) => {
    if (error) return res.status(400).json({ error: error.code === 'LIMIT_FILE_SIZE' ? 'Foto terlalu besar (maks. 4 MB)' : 'Foto tidak valid' });
    next();
});

const RESULT_MESSAGES = {
    accepted: (type) => (type === 'in' ? 'Absen masuk tercatat' : 'Absen pulang tercatat'),
    flagged: (type) => `${type === 'in' ? 'Absen masuk' : 'Absen pulang'} tercatat, menunggu pemeriksaan manajer`,
    rejected: () => 'Absen ditolak',
};

// Multipart: payload (JSON) + selfie (image).
// payload: { nonce, location_id, type: 'in'|'out', mode, device_uid, device_time, samples: [{lat,lng,accuracy,mocked,time}],
//            qr_code?, liveness?: { checked, passed, method, ... }, user_id? + pin? (kiosk) }
router.post('/clock', readSelfie, async (req, res) => {
    let payload;
    try {
        payload = JSON.parse(req.body.payload || '{}');
    } catch {
        return res.status(400).json({ error: 'Data absen tidak valid' });
    }
    const locationId = Number(payload.location_id);
    const type = payload.type;
    const mode = payload.mode === 'kiosk' ? 'kiosk' : 'phone';
    if (!Number.isInteger(locationId) || !['in', 'out'].includes(type)) return res.status(400).json({ error: 'Data absen tidak lengkap' });

    let pinUser = null;
    const result = await withTransaction(res, 'Gagal mencatat absen', async (conn) => {
        const [[challenge]] = await conn.execute('SELECT * FROM attendance_challenges WHERE id = ? FOR UPDATE', [String(payload.nonce || '')]);
        if (!challenge || challenge.used_at || new Date(challenge.expires_at) < new Date() || challenge.user_id !== req.user.id ||
            challenge.location_id !== locationId || challenge.mode !== mode) {
            throw new AppError('Sesi absen tidak valid atau kedaluwarsa. Ulangi dari awal.', 409);
        }
        await conn.execute('UPDATE attendance_challenges SET used_at = NOW(3) WHERE id = ?', [challenge.id]);
        const [[device]] = await conn.execute('SELECT * FROM attendance_devices WHERE id = ?', [challenge.device_id]);
        if (!device || device.status !== 'active' || device.device_uid !== String(payload.device_uid || '')) {
            throw new AppError('Perangkat tidak dikenal atau sudah dicabut', 403);
        }

        let employeeId = req.user.id;
        if (mode === 'kiosk') {
            if (device.kind !== 'kiosk' || device.location_id !== locationId) throw new AppError('Tablet ini bukan kios absensi lokasi ini', 403);
            employeeId = Number(payload.user_id);
            const [[employee]] = await conn.execute('SELECT id, pin_hash, is_active FROM users WHERE id = ?', [employeeId]);
            if (!employee || !employee.is_active || !(await loadAccess(conn, employeeId)).can('attendance.clock', locationId)) {
                throw new AppError('Karyawan tidak terdaftar di lokasi ini', 403);
            }
            const locked = att.pinLockedFor(employeeId);
            if (locked) throw new AppError(`PIN salah terlalu sering. Coba lagi dalam ${locked} menit.`, 429);
            if (!employee.pin_hash) throw new AppError('Belum punya PIN absensi. Atur PIN di aplikasi (menu Absensi) dulu.', 400);
            if (!(await bcrypt.compare(String(payload.pin || ''), employee.pin_hash))) {
                att.recordPinFail(employeeId);
                throw new AppError('PIN salah', 400);
            }
            pinUser = employeeId;
        } else if (device.kind !== 'personal' || device.user_id !== req.user.id) {
            throw new AppError('HP ini bukan perangkat absensi Anda', 403);
        } else if (!req.access.can('attendance.clock', locationId)) {
            throw new AppError('Anda tidak terdaftar untuk absen di lokasi ini', 403);
        }

        const site = await att.loadSite(conn, locationId);
        if (!site?.enabled || site.latitude === null) throw new AppError('Absensi belum diaktifkan di lokasi ini', 400);

        const state = await att.todayState(conn, employeeId);
        if (type === 'in' && state.open) {
            throw new AppError(`Sudah absen masuk di ${state.last.location_code} pukul ${hhmm(new Date(state.last.occurred_at))}. Absen pulang dulu.`, 409);
        }
        if (type === 'out' && !state.open) throw new AppError('Belum absen masuk hari ini', 409);
        if (type === 'out' && state.last.location_id !== locationId) {
            throw new AppError(`Absen masuk Anda tercatat di ${state.last.location_code}; absen pulang di sana.`, 409);
        }

        if (site.require_selfie && !req.file) throw new AppError('Foto selfie wajib untuk absen di lokasi ini', 400);
        if (req.file && !att.isImage(req.file.buffer)) throw new AppError('File foto tidak valid (JPG atau PNG)', 400);

        const samples = att.parseSamples(payload.samples);
        let deviceTime = payload.device_time ? new Date(payload.device_time) : null;
        if (deviceTime && Number.isNaN(deviceTime.getTime())) deviceTime = null;
        const now = Date.now();
        const check = att.evaluate({ site, mode, samples, qrCode: payload.qr_code, liveness: payload.liveness, deviceTime, now });

        const id = uuidv7();
        const when = new Date(now);
        const selfiePath = req.file ? att.saveSelfie(req.file.buffer, id, when) : null;
        await conn.execute(
            `INSERT INTO attendance_events (id, user_id, location_id, type, occurred_at, source, device_id, device_time, latitude, longitude,
                                            accuracy_m, distance_m, gps_samples, qr_ok, selfie_path, liveness, risk_flags, risk_score, status,
                                            created_by, ip, user_agent)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
            [id, employeeId, locationId, type, when, mode, device.id, deviceTime, check.best?.lat ?? null, check.best?.lng ?? null,
                Number.isFinite(check.best?.accuracy) ? check.best.accuracy : null, check.distance, JSON.stringify(samples),
                mode === 'phone' && site.require_qr ? (check.flags.includes('qr_missing') || check.flags.includes('qr_invalid') ? 0 : 1) : null,
                selfiePath, payload.liveness ? JSON.stringify(payload.liveness).slice(0, 2000) : null, JSON.stringify(check.flags), check.score,
                check.status, req.user.id, String(req.ip || '').slice(0, 45), String(req.get('user-agent') || '').slice(0, 255)]
        );
        await conn.execute('UPDATE attendance_devices SET last_seen_at = NOW(3) WHERE id = ?', [device.id]);
        await logAudit(conn, req, {
            action: `clock_${type}`, entity: 'attendance_event', entityId: id, locationId,
            after: { user_id: employeeId, mode, status: check.status, flags: check.flags },
        });
        return loadEvent(conn, id);
    });
    if (!result) return;
    if (pinUser) att.clearPinFails(pinUser);
    const reasons = result.flags.filter((f) => f.hard).map((f) => f.label);
    res.status(201).json({
        message: result.status === 'rejected' ? `${RESULT_MESSAGES.rejected()}: ${reasons.join(', ')}` : RESULT_MESSAGES[result.status](type),
        event: result,
    });
});

// ── kiosk (the store's tablet) ───────────────────────────────────────────────

// Body: { device_uid, location_id, label, platform } — a manager turns this tablet into the kiosk.
router.post('/kiosks', requirePermission('attendance.manage', { location: (req) => req.body.location_id }), async (req, res) => {
    const uid = String(req.body.device_uid || '');
    if (!UID.test(uid)) return res.status(400).json({ error: 'ID perangkat tidak valid' });
    const result = await withTransaction(res, 'Gagal mendaftarkan kios', async (conn) => {
        const [taken] = await conn.execute(
            "SELECT d.*, u.name AS user_name FROM attendance_devices d LEFT JOIN users u ON u.id = d.user_id WHERE d.device_uid = ? AND d.status IN ('pending','active') FOR UPDATE",
            [uid]
        );
        const personal = taken.find((d) => d.kind === 'personal');
        if (personal) throw new AppError(`Perangkat ini terdaftar sebagai HP absensi ${personal.user_name}; cabut dulu dari daftar perangkat`, 409);
        const kiosk = taken.find((d) => d.kind === 'kiosk');
        if (kiosk && kiosk.location_id === req.locationId) return loadDevice(conn, kiosk.id);
        if (kiosk) throw new AppError('Tablet ini sudah menjadi kios lokasi lain', 409);
        const id = uuidv7();
        await conn.execute(
            `INSERT INTO attendance_devices (id, kind, location_id, device_uid, label, platform, status, approved_by, approved_at)
             VALUES (?, 'kiosk', ?, ?, ?, ?, 'active', ?, NOW(3))`,
            [id, req.locationId, uid, String(req.body.label || '').trim().slice(0, 100) || 'Tablet toko', String(req.body.platform || '').slice(0, 20) || null, req.user.id]
        );
        await logAudit(conn, req, { action: 'register_kiosk', entity: 'attendance_device', entityId: id, locationId: req.locationId });
        return loadDevice(conn, id);
    });
    if (result) res.status(201).json({ message: 'Tablet ini sekarang kios absensi', device: result });
});

// The kiosk device for ?device_uid=, checked against the caller's access.
const loadKiosk = async (req) => {
    const [[device]] = await pool.execute(
        "SELECT d.*, l.code AS location_code, l.name AS location_name FROM attendance_devices d JOIN locations l ON l.id = d.location_id WHERE d.device_uid = ? AND d.kind = 'kiosk' AND d.status = 'active'",
        [String(req.query.device_uid || '')]
    );
    if (!device) throw new AppError('Tablet ini bukan kios absensi (atau sudah dicabut)', 404);
    if (!['attendance.clock', 'attendance.manage'].some((p) => req.access.can(p, device.location_id))) throw new AppError('Akses tidak diizinkan', 403);
    return device;
};

// GET /api/attendance/kiosk?device_uid=  — the kiosk's location, settings and staff with today's state.
router.get('/kiosk', handle('Gagal mengambil data kios', async (req, res) => {
    const device = await loadKiosk(req);
    const site = await att.loadSite(pool, device.location_id);
    const staff = await att.staffAt(pool, device.location_id);
    for (const person of staff) {
        const state = await att.todayState(pool, person.id);
        person.today = { open: state.open, here: state.open && state.last.location_id === device.location_id, last: state.last };
    }
    res.json({
        device: { id: device.id, label: device.label, location_id: device.location_id, location_code: device.location_code, location_name: device.location_name },
        site: publicSite(site),
        staff: staff.map(({ username, ...p }) => p),
    });
}));

// GET /api/attendance/kiosk/qr?device_uid=  -> { code, expires_in } (changes every 30 s)
router.get('/kiosk/qr', handle('Gagal membuat QR', async (req, res) => {
    const device = await loadKiosk(req);
    const site = await att.loadSite(pool, device.location_id);
    if (!site?.enabled) return res.status(400).json({ error: 'Absensi belum diaktifkan di lokasi ini' });
    await pool.execute('UPDATE attendance_devices SET last_seen_at = NOW(3) WHERE id = ?', [device.id]);
    res.json(att.qrCodeFor(site));
}));

// ── reading ──────────────────────────────────────────────────────────────────

// GET /api/attendance/events?location_id=&from=&to=&status=&user_id=
// Managers see their locations; everyone else only their own events.
router.get('/events', handle('Gagal mengambil data absensi', async (req, res) => {
    const params = [];
    let where = 'WHERE 1 = 1';
    const scope = viewScope(req.access);
    const locationId = req.query.location_id ? Number(req.query.location_id) : null;
    const viewer = scope === null || scope.length > 0;
    if (!viewer) {
        where += ' AND e.user_id = ?';
        params.push(req.user.id);
    } else {
        if (locationId) {
            if (!canView(req.access, locationId)) throw new AppError('Akses tidak diizinkan', 403);
            where += ' AND e.location_id = ?';
            params.push(locationId);
        } else if (scope !== null) {
            where += ` AND e.location_id IN (${scope.map(() => '?').join(', ')})`;
            params.push(...scope);
        }
        if (req.query.user_id) {
            where += ' AND e.user_id = ?';
            params.push(Number(req.query.user_id));
        }
    }
    const from = parseDate(req.query.from);
    const to = parseDate(req.query.to);
    if (from) { where += ' AND e.occurred_at >= ?'; params.push(from); }
    if (to) { where += ' AND e.occurred_at < DATE_ADD(?, INTERVAL 1 DAY)'; params.push(to); }
    if (['accepted', 'flagged', 'rejected', 'void'].includes(req.query.status)) { where += ' AND e.status = ?'; params.push(req.query.status); }
    const [rows] = await pool.execute(`${EVENT_SELECT} ${where} ORDER BY e.occurred_at DESC LIMIT 500`, params);
    res.json({ events: rows.map(shapeEvent) });
}));

const loadEventFor = async (req, id) => {
    const event = await loadEvent(pool, id);
    if (!event) throw new AppError('Data absen tidak ditemukan', 404);
    if (event.user_id !== req.user.id && !canView(req.access, event.location_id)) throw new AppError('Akses tidak diizinkan', 403);
    return event;
};

router.get('/events/:id', handle('Gagal mengambil data absen', async (req, res) => {
    res.json({ event: await loadEventFor(req, req.params.id) });
}));

// The selfie of an event, for the employee and their managers only (never public).
router.get('/events/:id/selfie', handle('Gagal mengambil foto', async (req, res) => {
    await loadEventFor(req, req.params.id);
    const [[row]] = await pool.execute('SELECT selfie_path FROM attendance_events WHERE id = ?', [req.params.id]);
    const file = row?.selfie_path ? att.selfieFile(row.selfie_path) : null;
    if (!file) return res.status(404).json({ error: 'Foto tidak tersedia (sudah dihapus setelah 90 hari atau tidak ada)' });
    res.set('Cache-Control', 'private, max-age=300');
    res.sendFile(file);
}));

// Today's (or ?date=) attendance of one location: one row per employee.
const summarizeDay = (events, now = new Date()) => {
    const counted = events.filter((e) => ['accepted', 'flagged'].includes(e.status)).sort((a, b) => new Date(a.occurred_at) - new Date(b.occurred_at));
    let minutes = 0;
    let openAt = null;
    for (const e of counted) {
        if (e.type === 'in') openAt = new Date(e.occurred_at);
        else if (openAt) {
            minutes += (new Date(e.occurred_at) - openAt) / 60000;
            openAt = null;
        }
    }
    const open = counted.length > 0 && counted[counted.length - 1].type === 'in';
    if (open && openAt && openAt.toDateString() === now.toDateString()) minutes += (now - openAt) / 60000;
    const ins = counted.filter((e) => e.type === 'in');
    const outs = counted.filter((e) => e.type === 'out');
    return {
        status: counted.length === 0 ? 'absent' : open ? 'working' : 'done',
        first_in: ins[0]?.occurred_at || null,
        last_out: open ? null : outs[outs.length - 1]?.occurred_at || null,
        minutes: Math.round(minutes),
        flags: [...new Set(counted.flatMap((e) => e.flags.map((f) => f.code)))],
        pending_review: events.filter((e) => e.status === 'flagged').length,
        rejected: events.filter((e) => e.status === 'rejected').length,
        manual: counted.filter((e) => e.source === 'manual').length,
    };
};

// Staff of a location plus anyone who has events there in the range.
const peopleAt = async (locationId, events) => {
    const staff = await att.staffAt(pool, locationId);
    const people = new Map(staff.map((s) => [s.id, { user_id: s.id, name: s.name, has_pin: s.has_pin }]));
    for (const e of events) if (!people.has(e.user_id)) people.set(e.user_id, { user_id: e.user_id, name: e.user_name, has_pin: null });
    return [...people.values()];
};

router.get('/board', requirePermission('attendance.view_location'), handle('Gagal mengambil papan kehadiran', async (req, res) => {
    if (!req.locationId) return res.status(400).json({ error: 'location_id wajib diisi' });
    const date = parseDate(req.query.date) || null;
    const day = date ? new Date(`${date}T00:00:00`) : att.startOfToday();
    const next = new Date(day.getFullYear(), day.getMonth(), day.getDate() + 1);
    const [rows] = await pool.execute(`${EVENT_SELECT} WHERE e.location_id = ? AND e.occurred_at >= ? AND e.occurred_at < ? ORDER BY e.occurred_at`, [req.locationId, day, next]);
    const events = rows.map(shapeEvent);
    const people = await peopleAt(req.locationId, events);
    const site = await att.loadSite(pool, req.locationId);
    res.json({
        date: `${day.getFullYear()}-${String(day.getMonth() + 1).padStart(2, '0')}-${String(day.getDate()).padStart(2, '0')}`,
        site: publicSite(site),
        people: people.map((p) => {
            const own = events.filter((e) => e.user_id === p.user_id);
            return { ...p, ...summarizeDay(own), events: own };
        }),
    });
}));

// GET /api/attendance/recap?location_id=&month=YYYY-MM — days present and hours per employee.
router.get('/recap', requirePermission('attendance.view_location'), handle('Gagal menyusun rekap', async (req, res) => {
    if (!req.locationId) return res.status(400).json({ error: 'location_id wajib diisi' });
    const month = /^\d{4}-\d{2}$/.test(String(req.query.month || '')) ? String(req.query.month) : new Date().toISOString().slice(0, 7);
    const [y, m] = month.split('-').map(Number);
    const start = new Date(y, m - 1, 1);
    const end = new Date(y, m, 1);
    const [rows] = await pool.execute(`${EVENT_SELECT} WHERE e.location_id = ? AND e.occurred_at >= ? AND e.occurred_at < ? ORDER BY e.occurred_at`, [req.locationId, start, end]);
    const events = rows.map(shapeEvent);
    const people = await peopleAt(req.locationId, events);
    const dayOf = (e) => { const d = new Date(e.occurred_at); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };
    res.json({
        month,
        people: people.map((p) => {
            const own = events.filter((e) => e.user_id === p.user_id);
            const days = [...new Set(own.map(dayOf))].sort().map((date) => ({ date, ...summarizeDay(own.filter((e) => dayOf(e) === date)) }));
            const present = days.filter((d) => d.status !== 'absent');
            return {
                ...p,
                days_present: present.length,
                minutes: present.reduce((s, d) => s + d.minutes, 0),
                flagged_days: present.filter((d) => d.flags.some((f) => f !== 'manual')).length,
                pending_review: days.reduce((s, d) => s + d.pending_review, 0),
                rejected: days.reduce((s, d) => s + d.rejected, 0),
                manual: days.reduce((s, d) => s + d.manual, 0),
                days: days.map(({ flags, ...d }) => ({ ...d, flags })),
            };
        }),
    });
}));

// ── managers ─────────────────────────────────────────────────────────────────

const loadEventToManage = async (conn, req) => {
    const [[event]] = await conn.execute('SELECT * FROM attendance_events WHERE id = ? FOR UPDATE', [req.params.id]);
    if (!event) throw new AppError('Data absen tidak ditemukan', 404);
    if (!req.access.can('attendance.manage', event.location_id)) throw new AppError('Akses tidak diizinkan', 403);
    if (event.user_id === req.user.id) throw new AppError('Absen Anda sendiri diperiksa oleh atasan Anda', 403);
    return event;
};

// Body: { decision: 'approve' | 'reject', note }. Settles a flagged clock-in.
router.post('/events/:id/review', async (req, res) => {
    const decision = req.body.decision;
    if (!['approve', 'reject'].includes(decision)) return res.status(400).json({ error: 'Keputusan harus approve atau reject' });
    const note = String(req.body.note || '').trim().slice(0, 500);
    if (decision === 'reject' && !note) return res.status(400).json({ error: 'Alasan penolakan wajib diisi' });
    const result = await withTransaction(res, 'Gagal memeriksa absen', async (conn) => {
        const event = await loadEventToManage(conn, req);
        if (event.status !== 'flagged') throw new AppError('Hanya absen yang perlu dicek yang dapat diperiksa', 409);
        await conn.execute(
            'UPDATE attendance_events SET status = ?, reviewed_by = ?, reviewed_at = NOW(3), review_note = ? WHERE id = ?',
            [decision === 'approve' ? 'accepted' : 'rejected', req.user.id, note || null, event.id]
        );
        await logAudit(conn, req, { action: `review_${decision}`, entity: 'attendance_event', entityId: event.id, locationId: event.location_id, after: { note } });
        return loadEvent(conn, event.id);
    });
    if (result) res.json({ message: decision === 'approve' ? 'Absen disetujui' : 'Absen ditolak', event: result });
});

// Body: { reason }. Cancels a wrong clock-in or clock-out; it stays listed as void.
router.post('/events/:id/void', async (req, res) => {
    const reason = String(req.body.reason || '').trim().slice(0, 500);
    if (!reason) return res.status(400).json({ error: 'Alasan pembatalan wajib diisi' });
    const result = await withTransaction(res, 'Gagal membatalkan absen', async (conn) => {
        const event = await loadEventToManage(conn, req);
        if (!['accepted', 'flagged'].includes(event.status)) throw new AppError('Absen ini tidak dapat dibatalkan', 409);
        await conn.execute("UPDATE attendance_events SET status = 'void', voided_by = ?, voided_at = NOW(3), void_reason = ? WHERE id = ?", [req.user.id, reason, event.id]);
        await logAudit(conn, req, { action: 'void', entity: 'attendance_event', entityId: event.id, locationId: event.location_id, after: { reason } });
        return loadEvent(conn, event.id);
    });
    if (result) res.json({ message: 'Absen dibatalkan', event: result });
});

// Body: { user_id, location_id, type, occurred_at, reason }. When someone couldn't clock in (no phone,
// no signal). Always marked as manual, with the manager's name and reason; at most 7 days back.
router.post('/manual', requirePermission('attendance.manage', { location: (req) => req.body.location_id }), async (req, res) => {
    const userId = Number(req.body.user_id);
    const type = req.body.type;
    const reason = String(req.body.reason || '').trim().slice(0, 500);
    const when = req.body.occurred_at ? new Date(req.body.occurred_at) : new Date();
    if (!Number.isInteger(userId) || !['in', 'out'].includes(type)) return res.status(400).json({ error: 'Karyawan dan jenis absen wajib diisi' });
    if (!reason) return res.status(400).json({ error: 'Alasan absen manual wajib diisi' });
    if (Number.isNaN(when.getTime()) || when.getTime() > Date.now() + 60000) return res.status(400).json({ error: 'Waktu absen tidak boleh di masa depan' });
    if (when.getTime() < Date.now() - 7 * 864e5) return res.status(400).json({ error: 'Absen manual paling lama 7 hari ke belakang' });
    const result = await withTransaction(res, 'Gagal mencatat absen manual', async (conn) => {
        if (userId === req.user.id) throw new AppError('Absen manual untuk diri sendiri tidak diizinkan', 403);
        if (!(await loadAccess(conn, userId)).can('attendance.clock', req.locationId)) throw new AppError('Karyawan tidak terdaftar di lokasi ini', 400);
        const id = uuidv7();
        await conn.execute(
            `INSERT INTO attendance_events (id, user_id, location_id, type, occurred_at, source, risk_flags, risk_score, status, note, created_by, ip, user_agent)
             VALUES (?, ?, ?, ?, ?, 'manual', ?, 0, 'accepted', ?, ?, ?, ?)`,
            [id, userId, req.locationId, type, when, JSON.stringify(['manual']), reason, req.user.id, String(req.ip || '').slice(0, 45), String(req.get('user-agent') || '').slice(0, 255)]
        );
        await logAudit(conn, req, { action: 'manual', entity: 'attendance_event', entityId: id, locationId: req.locationId, after: { user_id: userId, type, reason } });
        return loadEvent(conn, id);
    });
    if (result) res.status(201).json({ message: 'Absen manual dicatat', event: result });
});

// GET /api/attendance/devices?status=  — devices of the employees and kiosks the manager looks after.
router.get('/devices', requirePermission('attendance.manage'), handle('Gagal mengambil perangkat', async (req, res) => {
    const scope = req.access.locationsFor('attendance.manage');
    const params = [];
    let where = 'WHERE 1 = 1';
    if (['pending', 'active', 'revoked'].includes(req.query.status)) { where += ' AND d.status = ?'; params.push(req.query.status); }
    const [rows] = await pool.execute(
        `SELECT d.*, u.name AS user_name, l.code AS location_code, ab.name AS approved_by_name, rb.name AS revoked_by_name
         FROM attendance_devices d
         LEFT JOIN users u ON u.id = d.user_id
         LEFT JOIN locations l ON l.id = d.location_id
         LEFT JOIN users ab ON ab.id = d.approved_by
         LEFT JOIN users rb ON rb.id = d.revoked_by
         ${where} ORDER BY d.status = 'pending' DESC, d.requested_at DESC LIMIT 500`,
        params
    );
    const [assignments] = await pool.execute(
        'SELECT ul.user_id, ul.location_id, l.code FROM user_locations ul LEFT JOIN locations l ON l.id = ul.location_id'
    );
    const places = (userId) => assignments.filter((a) => a.user_id === userId);
    const visible = rows.filter((d) => {
        if (scope === null) return true;
        if (d.kind === 'kiosk') return scope.includes(d.location_id);
        const own = places(d.user_id);
        return own.length > 0 && own.every((a) => a.location_id !== null) && own.some((a) => scope.includes(a.location_id));
    });
    res.json({
        devices: visible.map((d) => ({
            ...d,
            user_locations: d.kind === 'personal' ? places(d.user_id).map((a) => a.code || 'Semua') : [],
            is_self: d.user_id === req.user.id,
        })),
    });
}));

const loadDeviceToManage = async (conn, req) => {
    const [[device]] = await conn.execute('SELECT * FROM attendance_devices WHERE id = ? FOR UPDATE', [req.params.id]);
    if (!device) throw new AppError('Perangkat tidak ditemukan', 404);
    // Owners manage their own phone too: nobody is above them to do it.
    const allowed = device.kind === 'kiosk'
        ? req.access.can('attendance.manage', device.location_id)
        : (req.access.isOwner && device.user_id === req.user.id) || await att.canManageUser(conn, req.access, req.user.id, device.user_id);
    if (!allowed) throw new AppError(device.user_id === req.user.id ? 'Perangkat Anda sendiri disetujui oleh atasan Anda' : 'Akses tidak diizinkan', 403);
    return device;
};

// Approving a phone replaces the employee's previous one (one device per employee).
router.post('/devices/:id/approve', async (req, res) => {
    const result = await withTransaction(res, 'Gagal menyetujui perangkat', async (conn) => {
        const device = await loadDeviceToManage(conn, req);
        if (device.kind !== 'personal' || device.status !== 'pending') throw new AppError('Hanya HP yang menunggu persetujuan yang dapat disetujui', 409);
        await conn.execute(
            "UPDATE attendance_devices SET status = 'revoked', revoked_by = ?, revoked_at = NOW(3), revoke_reason = 'Diganti perangkat baru' WHERE kind = 'personal' AND user_id = ? AND status = 'active'",
            [req.user.id, device.user_id]
        );
        await conn.execute("UPDATE attendance_devices SET status = 'active', approved_by = ?, approved_at = NOW(3) WHERE id = ?", [req.user.id, device.id]);
        await logAudit(conn, req, { action: 'approve_device', entity: 'attendance_device', entityId: device.id, after: { user_id: device.user_id } });
        return loadDevice(conn, device.id);
    });
    if (result) res.json({ message: 'Perangkat disetujui', device: result });
});

// Body: { reason }
router.post('/devices/:id/revoke', async (req, res) => {
    const reason = String(req.body.reason || '').trim().slice(0, 255);
    if (!reason) return res.status(400).json({ error: 'Alasan wajib diisi' });
    const result = await withTransaction(res, 'Gagal mencabut perangkat', async (conn) => {
        const device = await loadDeviceToManage(conn, req);
        if (device.status === 'revoked') throw new AppError('Perangkat ini sudah dicabut', 409);
        await conn.execute("UPDATE attendance_devices SET status = 'revoked', revoked_by = ?, revoked_at = NOW(3), revoke_reason = ? WHERE id = ?", [req.user.id, reason, device.id]);
        await logAudit(conn, req, { action: 'revoke_device', entity: 'attendance_device', entityId: device.id, after: { reason } });
        return loadDevice(conn, device.id);
    });
    if (result) res.json({ message: 'Perangkat dicabut', device: result });
});

// Removes a phone or kiosk record completely (owners only), e.g. to start over with a phone: the
// phone then shows as not registered. Its past clock-ins stay, without the link to the device;
// the removal itself is kept in the audit log. Revoking (above) is the normal way and keeps history.
router.delete('/devices/:id', async (req, res) => {
    if (!req.access.isOwner) return res.status(403).json({ error: 'Hanya pemilik yang dapat menghapus perangkat; gunakan Cabut' });
    const result = await withTransaction(res, 'Gagal menghapus perangkat', async (conn) => {
        const device = await loadDeviceToManage(conn, req);
        await conn.execute('DELETE FROM attendance_devices WHERE id = ?', [device.id]);
        await logAudit(conn, req, {
            action: 'delete_device', entity: 'attendance_device', entityId: device.id, locationId: device.location_id,
            before: { kind: device.kind, user_id: device.user_id, device_uid: device.device_uid, label: device.label, status: device.status },
        });
        return true;
    });
    if (result) res.json({ message: 'Perangkat dihapus' });
});

// Clears an employee's kiosk PIN so they set a new one.
router.post('/users/:id/pin-reset', requirePermission('attendance.manage'), handle('Gagal mereset PIN', async (req, res) => {
    const userId = Number(req.params.id);
    if (!(await att.canManageUser(pool, req.access, req.user.id, userId))) return res.status(403).json({ error: 'Akses tidak diizinkan' });
    await pool.execute('UPDATE users SET pin_hash = NULL WHERE id = ?', [userId]);
    att.clearPinFails(userId);
    await logAudit(pool, req, { action: 'reset_pin', entity: 'user', entityId: userId });
    res.json({ message: 'PIN direset; karyawan perlu membuat PIN baru di aplikasi' });
}));

// ── sites (owner) ────────────────────────────────────────────────────────────

router.get('/sites', handle('Gagal mengambil pengaturan absensi', async (req, res) => {
    const all = req.access.can('settings.manage');
    const scope = all ? null : viewScope(req.access);
    if (!all && scope !== null && scope.length === 0) return res.status(403).json({ error: 'Akses tidak diizinkan' });
    const [locations] = await pool.execute("SELECT id, code, name, type FROM locations WHERE is_active = 1 AND deleted_at IS NULL ORDER BY type = 'warehouse', code");
    const [kiosks] = await pool.execute("SELECT location_id, COUNT(*) AS n, MAX(last_seen_at) AS last_seen_at FROM attendance_devices WHERE kind = 'kiosk' AND status = 'active' GROUP BY location_id");
    const out = [];
    for (const l of locations.filter((x) => scope === null || scope.includes(x.id))) {
        const k = kiosks.find((x) => x.location_id === l.id);
        out.push({ ...l, site: publicSite(await att.loadSite(pool, l.id)), kiosks: k ? Number(k.n) : 0, kiosk_last_seen_at: k?.last_seen_at || null });
    }
    res.json({ sites: out, can_edit: all });
}));

// Body: { enabled, latitude, longitude, radius_m, require_selfie, require_qr, require_for_shift, regenerate_qr? }
router.put('/sites/:locationId', requirePermission('settings.manage'), async (req, res) => {
    const locationId = Number(req.params.locationId);
    const lat = req.body.latitude === null || req.body.latitude === '' || req.body.latitude === undefined ? null : Number(req.body.latitude);
    const lng = req.body.longitude === null || req.body.longitude === '' || req.body.longitude === undefined ? null : Number(req.body.longitude);
    const radius = req.body.radius_m === undefined ? 100 : Number(req.body.radius_m);
    const enabled = bool(req.body.enabled);
    if ((lat === null) !== (lng === null) || (lat !== null && (!Number.isFinite(lat) || Math.abs(lat) > 90 || !Number.isFinite(lng) || Math.abs(lng) > 180))) {
        return res.status(400).json({ error: 'Koordinat tidak valid' });
    }
    if (enabled && lat === null) return res.status(400).json({ error: 'Isi koordinat lokasi sebelum mengaktifkan absensi' });
    if (!Number.isInteger(radius) || radius < 30 || radius > 2000) return res.status(400).json({ error: 'Radius harus 30–2000 meter' });
    const result = await withTransaction(res, 'Gagal menyimpan pengaturan absensi', async (conn) => {
        const [[location]] = await conn.execute('SELECT id FROM locations WHERE id = ? AND deleted_at IS NULL', [locationId]);
        if (!location) throw new AppError('Lokasi tidak ditemukan', 404);
        const before = await att.loadSite(conn, locationId);
        const secret = !before || bool(req.body.regenerate_qr) ? crypto.randomBytes(32).toString('hex') : before.qr_secret;
        const values = [enabled ? 1 : 0, lat, lng, radius, bool(req.body.require_selfie ?? true) ? 1 : 0, bool(req.body.require_qr ?? true) ? 1 : 0,
            bool(req.body.require_for_shift ?? true) ? 1 : 0, secret, req.user.id];
        await conn.execute(
            `INSERT INTO attendance_sites (enabled, latitude, longitude, radius_m, require_selfie, require_qr, require_for_shift, qr_secret, updated_by, location_id)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
             ON DUPLICATE KEY UPDATE enabled = VALUES(enabled), latitude = VALUES(latitude), longitude = VALUES(longitude), radius_m = VALUES(radius_m),
                 require_selfie = VALUES(require_selfie), require_qr = VALUES(require_qr), require_for_shift = VALUES(require_for_shift),
                 qr_secret = VALUES(qr_secret), updated_by = VALUES(updated_by)`,
            [...values, locationId]
        );
        await logAudit(conn, req, { action: 'update', entity: 'attendance_site', entityId: locationId, locationId, before: publicSite(before), after: publicSite(await att.loadSite(conn, locationId)) });
        return publicSite(await att.loadSite(conn, locationId));
    });
    if (result) res.json({ message: 'Pengaturan absensi disimpan', site: result });
});

module.exports = router;
