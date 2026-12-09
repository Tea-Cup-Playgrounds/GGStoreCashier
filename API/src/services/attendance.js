// Attendance (absensi): the checks every clock-in goes through, and the shared helpers.
//
// No single check stops a determined cheater, so each clock-in collects independent signals
// (GPS samples and the mock flag, distance to the store, the rotating QR from the store's kiosk,
// the device it came from, the phone's clock, the liveness result of the selfie) and the server
// decides: a hard failure rejects it, softer doubts send it to a manager (flagged), the rest is
// accepted. Rejected attempts are stored too, so cheating leaves a trail.
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const QR_WINDOW_SECONDS = 30; // the kiosk QR changes this often; the current and previous code are valid
const CHALLENGE_SECONDS = 120; // a nonce must be used within this time
const CLOCK_SKEW_SECONDS = 120; // phone clock further off than this is flagged
const LOW_ACCURACY_M = 50; // best GPS sample worse than this is flagged
const STALE_SECONDS = 120; // GPS samples older than this (vs. the phone's clock) are flagged
const SELFIE_RETENTION_DAYS = 90;
const MAX_SAMPLES = 10;
const PIN_MAX_FAILS = 5;
const PIN_LOCK_MINUTES = 15;

// TEMPORARY for testing: the GPS/location checks (area, fake GPS, missing GPS, accuracy, frozen or
// stale coordinates) can be switched off. Off by default outside production, on in production;
// ATTENDANCE_LOCATION_CHECK=on|off overrides. With it off, the distance is still recorded on the
// clock-in, it just never flags or rejects it. QR, selfie and phone-clock checks are unaffected.
const LOCATION_CHECK = process.env.ATTENDANCE_LOCATION_CHECK
    ? process.env.ATTENDANCE_LOCATION_CHECK !== 'off'
    : process.env.NODE_ENV === 'production';
if (!LOCATION_CHECK) console.warn('⚠️  Attendance location checks are OFF (ATTENDANCE_LOCATION_CHECK / NODE_ENV) — testing only');

// Every check that can be recorded on a clock-in. hard = the clock-in is rejected.
const FLAGS = {
    mock_location: { label: 'Lokasi palsu (fake GPS) terdeteksi', hard: true, weight: 100 },
    outside_geofence: { label: 'Di luar area lokasi', hard: true, weight: 100 },
    no_location: { label: 'Lokasi GPS tidak dikirim', hard: true, weight: 100 },
    qr_missing: { label: 'Belum memindai QR di tablet toko', hard: true, weight: 100 },
    qr_invalid: { label: 'QR tidak valid, kedaluwarsa, atau dari lokasi lain', hard: true, weight: 100 },
    low_accuracy: { label: 'Akurasi GPS rendah', hard: false, weight: 20 },
    static_location: { label: 'Koordinat GPS sama persis di semua sampel (ciri lokasi palsu)', hard: false, weight: 35 },
    stale_location: { label: 'Data GPS sudah lama, bukan lokasi saat ini', hard: false, weight: 30 },
    few_samples: { label: 'Sampel GPS terlalu sedikit', hard: false, weight: 10 },
    clock_skew: { label: 'Jam di HP berbeda jauh dari server', hard: false, weight: 25 },
    liveness_unverified: { label: 'Pemeriksaan wajah hidup tidak berjalan di perangkat ini', hard: false, weight: 30 },
    liveness_failed: { label: 'Pemeriksaan wajah hidup gagal', hard: false, weight: 50 },
    kiosk_outside: { label: 'Tablet kios berada di luar area lokasi', hard: false, weight: 50 },
    manual: { label: 'Dicatat manual oleh manajer', hard: false, weight: 0 },
};

const describeFlags = (codes) => (codes || []).map((code) => ({ code, ...(FLAGS[code] || { label: code, hard: false, weight: 0 }) }));

// Great-circle distance in metres.
const distanceMeters = (lat1, lng1, lat2, lng2) => {
    const rad = (d) => (d * Math.PI) / 180;
    const dLat = rad(lat2 - lat1);
    const dLng = rad(lng2 - lng1);
    const a = Math.sin(dLat / 2) ** 2 + Math.cos(rad(lat1)) * Math.cos(rad(lat2)) * Math.sin(dLng / 2) ** 2;
    return 6371000 * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
};

// GPS samples from the phone: [{ lat, lng, accuracy, mocked, time }] (time = epoch ms).
const parseSamples = (raw) => {
    if (!Array.isArray(raw)) return [];
    return raw.slice(0, MAX_SAMPLES).map((s) => ({
        lat: Number(s?.lat),
        lng: Number(s?.lng),
        accuracy: Number(s?.accuracy),
        mocked: s?.mocked === true,
        time: Number(s?.time) || null,
    })).filter((s) => Number.isFinite(s.lat) && Number.isFinite(s.lng) && Math.abs(s.lat) <= 90 && Math.abs(s.lng) <= 180);
};

// ── rotating QR on the kiosk ─────────────────────────────────────────────────

const qrWindow = (now = Date.now()) => Math.floor(now / 1000 / QR_WINDOW_SECONDS);
const qrSignature = (secret, locationId, window) =>
    crypto.createHmac('sha256', secret).update(`${locationId}.${window}`).digest('hex').slice(0, 20);
const qrCodeFor = (site, now = Date.now()) => {
    const window = qrWindow(now);
    return {
        code: `GGABSEN.${site.location_id}.${window}.${qrSignature(site.qr_secret, site.location_id, window)}`,
        expires_in: (window + 1) * QR_WINDOW_SECONDS - Math.floor(now / 1000),
    };
};
// Valid for the site's location in the current or previous window (up to a minute old).
const verifyQr = (site, code, now = Date.now()) => {
    const parts = String(code || '').trim().split('.');
    if (parts.length !== 4 || parts[0] !== 'GGABSEN') return false;
    const [, locationId, windowText, signature] = parts;
    const window = Number(windowText);
    const current = qrWindow(now);
    if (Number(locationId) !== site.location_id || !Number.isInteger(window) || window > current || window < current - 1) return false;
    const expected = qrSignature(site.qr_secret, site.location_id, window);
    return expected.length === signature.length && crypto.timingSafeEqual(Buffer.from(expected), Buffer.from(signature));
};

// ── the decision ─────────────────────────────────────────────────────────────

/**
 * Runs the checks for one clock-in and returns { flags, status, score, best, distance }.
 *   mode 'phone': a personal phone; GPS is required, the QR when the site asks for it.
 *   mode 'kiosk': the store's tablet; GPS is optional (a tablet outside the area is flagged).
 */
const evaluate = ({ site, mode, samples, qrCode, liveness, deviceTime, now = Date.now() }) => {
    const flags = new Set();
    let best = null;
    let distance = null;

    if (samples.length > 0) {
        best = samples.reduce((a, b) => ((Number.isFinite(b.accuracy) ? b.accuracy : 9999) < (Number.isFinite(a.accuracy) ? a.accuracy : 9999) ? b : a));
        distance = Math.round(distanceMeters(Number(site.latitude), Number(site.longitude), best.lat, best.lng));
    }

    if (!LOCATION_CHECK) {
        // Location checks switched off (testing): nothing GPS-based is flagged.
    } else if (samples.length > 0) {
        if (samples.some((s) => s.mocked)) flags.add('mock_location');
        const accuracy = Number.isFinite(best.accuracy) ? best.accuracy : 9999;
        // A little of the reported accuracy is forgiven at the edge of the area.
        const inside = distance <= site.radius_m + Math.min(accuracy, 25);
        if (!inside) flags.add(mode === 'kiosk' ? 'kiosk_outside' : 'outside_geofence');
        if (accuracy > LOW_ACCURACY_M) flags.add('low_accuracy');
        if (samples.length >= 3) {
            const first = samples[0];
            const identical = samples.every((s) => s.lat === first.lat && s.lng === first.lng && s.accuracy === first.accuracy);
            if (identical) flags.add('static_location');
        } else if (mode === 'phone') {
            flags.add('few_samples');
        }
        const reference = deviceTime ? deviceTime.getTime() : now;
        const newest = Math.max(...samples.map((s) => s.time || 0));
        if (newest && reference - newest > STALE_SECONDS * 1000) flags.add('stale_location');
    } else if (mode === 'phone') {
        flags.add('no_location');
    }

    if (mode === 'phone' && site.require_qr) {
        if (!qrCode) flags.add('qr_missing');
        else if (!verifyQr(site, qrCode, now)) flags.add('qr_invalid');
    }
    if (deviceTime && Math.abs(deviceTime.getTime() - now) > CLOCK_SKEW_SECONDS * 1000) flags.add('clock_skew');
    if (site.require_selfie) {
        if (!liveness || liveness.checked !== true) flags.add('liveness_unverified');
        else if (liveness.passed !== true) flags.add('liveness_failed');
    }

    const codes = [...flags];
    const described = describeFlags(codes);
    const status = described.some((f) => f.hard) ? 'rejected' : codes.length ? 'flagged' : 'accepted';
    const score = Math.min(100, described.reduce((s, f) => s + f.weight, 0));
    return { flags: codes, status, score, best, distance };
};

// ── state ────────────────────────────────────────────────────────────────────

const loadSite = async (db, locationId) => {
    const [[site]] = await db.execute('SELECT * FROM attendance_sites WHERE location_id = ?', [locationId]);
    if (!site) return null;
    return {
        ...site,
        enabled: !!site.enabled,
        require_selfie: !!site.require_selfie,
        require_qr: !!site.require_qr,
        require_for_shift: !!site.require_for_shift,
        latitude: site.latitude === null ? null : Number(site.latitude),
        longitude: site.longitude === null ? null : Number(site.longitude),
    };
};

const startOfToday = (now = new Date()) => new Date(now.getFullYear(), now.getMonth(), now.getDate());

// Today's state of a user across locations: open = the last counted event is a clock-in.
const todayState = async (db, userId, now = new Date()) => {
    const [[last]] = await db.execute(
        `SELECT e.id, e.type, e.location_id, l.code AS location_code, e.occurred_at, e.status
         FROM attendance_events e JOIN locations l ON l.id = e.location_id
         WHERE e.user_id = ? AND e.occurred_at >= ? AND e.status IN ('accepted', 'flagged')
         ORDER BY e.occurred_at DESC, e.created_at DESC LIMIT 1`,
        [userId, startOfToday(now)]
    );
    return { open: last?.type === 'in', last: last || null };
};

// Shift lock: someone opening the cashier shift at a location where attendance is on must be
// clocked in there. Returns an error message, or null when the shift may open.
const shiftBlockedReason = async (db, userId, locationId) => {
    const site = await loadSite(db, locationId);
    if (!site || !site.enabled || !site.require_for_shift) return null;
    const state = await todayState(db, userId);
    if (state.open && state.last.location_id === locationId) return null;
    return state.open
        ? `Anda sedang absen masuk di ${state.last.location_code}. Absen pulang di sana dan absen masuk di lokasi ini sebelum membuka shift.`
        : 'Absen masuk dulu sebelum membuka shift kasir di lokasi ini.';
};

// Locations where a user works: ids, or null when an assignment covers every location.
const userLocations = async (db, userId) => {
    const [rows] = await db.execute('SELECT location_id FROM user_locations WHERE user_id = ?', [userId]);
    if (rows.some((r) => r.location_id === null)) return null;
    return [...new Set(rows.map((r) => r.location_id))];
};

// Employees who clock in at a location: a role there that holds attendance.clock.
const staffAt = async (db, locationId) => {
    const [rows] = await db.execute(
        `SELECT DISTINCT u.id, u.name, u.username, u.pin_hash IS NOT NULL AS has_pin
         FROM user_locations ul
         JOIN role_permissions rp ON rp.role_id = ul.role_id AND rp.permission = 'attendance.clock'
         JOIN users u ON u.id = ul.user_id
         WHERE ul.location_id = ? AND u.is_active = 1
         ORDER BY u.name`,
        [locationId]
    );
    return rows.map((r) => ({ ...r, has_pin: !!Number(r.has_pin) }));
};

// May `access` (the acting manager) act on this employee? They need attendance.manage at one of
// the employee's locations; employees with every location (e.g. an accountant) only by managers
// with every location. Nobody acts on themselves.
const canManageUser = async (db, access, actorId, userId) => {
    if (actorId === userId) return false;
    const locations = await userLocations(db, userId);
    if (locations === null) return access.locationsFor('attendance.manage') === null;
    return locations.some((id) => access.can('attendance.manage', id));
};

// ── selfies ──────────────────────────────────────────────────────────────────

// Private (not served by express.static); tests point ATTENDANCE_SELFIE_DIR at a temp folder.
const SELFIE_DIR = process.env.ATTENDANCE_SELFIE_DIR || path.join(__dirname, '..', '..', 'uploads', 'absensi');

const isImage = (buffer) =>
    Buffer.isBuffer(buffer) && buffer.length > 8 &&
    ((buffer[0] === 0xff && buffer[1] === 0xd8 && buffer[2] === 0xff) ||
        (buffer[0] === 0x89 && buffer[1] === 0x50 && buffer[2] === 0x4e && buffer[3] === 0x47));

// Stores the photo as uploads/absensi/YYYY/MM/<event id>.jpg|png and returns that relative path.
const saveSelfie = (buffer, eventId, when = new Date()) => {
    const ext = buffer[0] === 0x89 ? 'png' : 'jpg';
    const relative = path.posix.join(String(when.getFullYear()), String(when.getMonth() + 1).padStart(2, '0'), `${eventId}.${ext}`);
    const full = path.join(SELFIE_DIR, relative);
    fs.mkdirSync(path.dirname(full), { recursive: true });
    fs.writeFileSync(full, buffer);
    return relative;
};
const selfieFile = (relative) => {
    const full = path.resolve(SELFIE_DIR, relative);
    return full.startsWith(path.resolve(SELFIE_DIR) + path.sep) && fs.existsSync(full) ? full : null;
};

// Deletes selfies older than the retention period (UU PDP: biometric data is kept only as long as needed).
const purgeOldSelfies = async (db) => {
    const cutoff = new Date(Date.now() - SELFIE_RETENTION_DAYS * 864e5);
    const [rows] = await db.execute(
        'SELECT id, selfie_path FROM attendance_events WHERE selfie_path IS NOT NULL AND selfie_purged_at IS NULL AND occurred_at < ? LIMIT 2000',
        [cutoff]
    );
    for (const row of rows) {
        const file = selfieFile(row.selfie_path);
        if (file) fs.rmSync(file, { force: true });
        await db.execute('UPDATE attendance_events SET selfie_path = NULL, selfie_purged_at = NOW(3) WHERE id = ?', [row.id]);
    }
    await db.execute('DELETE FROM attendance_challenges WHERE expires_at < DATE_SUB(NOW(3), INTERVAL 1 DAY)');
    return rows.length;
};

let purgeTimer = null;
/** Purges old selfies and stale challenges now and every 6 hours (server start). */
const startAttendanceScheduler = (db) => {
    if (purgeTimer) return;
    const run = () => purgeOldSelfies(db).catch((error) => console.error('Attendance cleanup failed:', error.message));
    run();
    purgeTimer = setInterval(run, 6 * 3600 * 1000);
    purgeTimer.unref?.();
};

// ── kiosk PIN attempts ───────────────────────────────────────────────────────

const pinFails = new Map(); // user id -> { count, lockedUntil }
const pinLockedFor = (userId) => {
    const entry = pinFails.get(userId);
    if (!entry || !entry.lockedUntil) return 0;
    const left = entry.lockedUntil - Date.now();
    if (left <= 0) {
        pinFails.delete(userId);
        return 0;
    }
    return Math.ceil(left / 60000);
};
const recordPinFail = (userId) => {
    const entry = pinFails.get(userId) || { count: 0, lockedUntil: 0 };
    entry.count += 1;
    if (entry.count >= PIN_MAX_FAILS) entry.lockedUntil = Date.now() + PIN_LOCK_MINUTES * 60000;
    pinFails.set(userId, entry);
};
const clearPinFails = (userId) => pinFails.delete(userId);

module.exports = {
    FLAGS,
    QR_WINDOW_SECONDS,
    CHALLENGE_SECONDS,
    SELFIE_RETENTION_DAYS,
    describeFlags,
    distanceMeters,
    LOCATION_CHECK,
    parseSamples,
    qrCodeFor,
    verifyQr,
    evaluate,
    loadSite,
    startOfToday,
    todayState,
    shiftBlockedReason,
    userLocations,
    staffAt,
    canManageUser,
    isImage,
    saveSelfie,
    selfieFile,
    purgeOldSelfies,
    startAttendanceScheduler,
    pinLockedFor,
    recordPinFail,
    clearPinFails,
};
