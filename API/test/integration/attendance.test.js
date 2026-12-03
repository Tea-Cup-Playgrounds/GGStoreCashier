// Attendance (absensi) end to end against a real MySQL database: site settings, device binding,
// kiosk QR, every anti-cheat check (fake GPS, outside the area, missing/expired QR, replayed
// request, one phone per employee, kiosk PIN), the manager's review / void / manual entries, the
// shift lock, the board and recap, private selfies and their 90-day clean-up.
//
// Run:  TEST_DB_NAME=gg_test_accounting npm run test:integration
// The database named by TEST_DB_NAME (it must start with "gg_test") is DROPPED and re-created.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');

const DB = process.env.TEST_DB_NAME;
const skip = !DB ? 'set TEST_DB_NAME (a database name starting with gg_test) to run' : false;

const WH = 1;
const BR01 = 2;
const BR02 = 3;
const USERS = { owner: 1, admin1: 2, kasir1: 3, admin2: 4, kasir2: 5 };
const SITE = { latitude: -5.1477, longitude: 119.4327 }; // somewhere in Makassar
const JPEG = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0xff, 0xd9]);
const PHONE_A = 'phone-aaaa-0000-0000-000000000001';
const PHONE_B = 'phone-bbbb-0000-0000-000000000002';
const KIOSK = 'kiosk-kkkk-0000-0000-000000000003';

let base;
let server;
let pool;
let jwt;
let att;
let selfieDir;

const call = async (method, url, user, body) => {
    const token = jwt.sign({ userId: USERS[user] }, process.env.JWT_SECRET, { expiresIn: '1h' });
    const res = await fetch(base + url, {
        method,
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
        body: body ? JSON.stringify(body) : undefined,
    });
    return { status: res.status, body: await res.json().catch(() => null) };
};
const ok = (r, status = 200) => {
    assert.equal(r.status, status, JSON.stringify(r.body));
    return r.body;
};
const q = async (sql, params = []) => (await pool.execute(sql, params))[0];

// GPS samples around a point, a few metres apart, taken just now.
const samplesAt = (lat, lng, { mocked = false, accuracy = 12, n = 3 } = {}) =>
    Array.from({ length: n }, (_, i) => ({ lat: lat + i * 0.00002, lng: lng - i * 0.00001, accuracy: accuracy + i, mocked, time: Date.now() - (n - i) * 1000 }));

const challenge = async (user, { location = BR01, device = PHONE_A, mode = 'phone' } = {}) =>
    ok(await call('POST', '/api/attendance/challenge', user, { location_id: location, device_uid: device, mode })).nonce;

const clock = async (user, payload, { selfie = JPEG } = {}) => {
    const token = jwt.sign({ userId: USERS[user] }, process.env.JWT_SECRET, { expiresIn: '1h' });
    const form = new FormData();
    form.append('payload', JSON.stringify({ location_id: BR01, mode: 'phone', device_time: new Date().toISOString(), ...payload }));
    if (selfie) form.append('selfie', new Blob([selfie], { type: 'image/jpeg' }), 'selfie.jpg');
    const res = await fetch(`${base}/api/attendance/clock`, { method: 'POST', headers: { Authorization: `Bearer ${token}` }, body: form });
    return { status: res.status, body: await res.json().catch(() => null) };
};
const qr = async (user = 'kasir1') => ok(await call('GET', `/api/attendance/kiosk/qr?device_uid=${KIOSK}`, user)).code;
const LIVE = { checked: true, passed: true, method: 'pose' };

const state = {};

test('attendance', { skip }, async (t) => {
    t.before(async () => {
        if (!/^gg_test/.test(DB)) throw new Error('TEST_DB_NAME must start with gg_test (the database is dropped)');
        selfieDir = fs.mkdtempSync(path.join(os.tmpdir(), 'gg-absensi-'));
        Object.assign(process.env, {
            DB_HOST: process.env.DB_HOST || '127.0.0.1', DB_USER: process.env.DB_USER || 'root', DB_PASS: process.env.DB_PASS || '',
            DB_NAME: DB, JWT_SECRET: 'integration-test', NODE_ENV: 'test', ATTENDANCE_SELFIE_DIR: selfieDir,
        });
        const root = path.join(__dirname, '..', '..', '..');
        const mysql = require(path.join(root, 'node_modules', 'mysql2/promise'));
        const admin = await mysql.createConnection({
            host: process.env.DB_HOST, port: Number(process.env.DB_PORT || 3306), user: process.env.DB_USER, password: process.env.DB_PASS,
        });
        await admin.query(`DROP DATABASE IF EXISTS \`${DB}\``);
        await admin.query(`CREATE DATABASE \`${DB}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci`);
        await admin.end();

        const knex = require(path.join(root, 'node_modules', 'knex'))(require('../../knexfile'));
        await knex.migrate.latest();
        await knex.seed.run();
        await knex.destroy();

        const express = require(path.join(root, 'node_modules', 'express'));
        const cookieParser = require(path.join(root, 'node_modules', 'cookie-parser'));
        jwt = require(path.join(root, 'node_modules', 'jsonwebtoken'));
        pool = require('../../src/db');
        att = require('../../src/services/attendance');
        const app = express();
        app.use(express.json());
        app.use(cookieParser());
        app.use('/api/attendance', require('../../src/routes/attendance'));
        app.use('/api/cash-sessions', require('../../src/routes/cash_sessions'));
        server = app.listen(0);
        base = `http://127.0.0.1:${server.address().port}`;
    });
    t.after(async () => {
        server?.close();
        await pool?.end();
        if (selfieDir) fs.rmSync(selfieDir, { recursive: true, force: true });
    });

    await t.test('site settings: owner only; enabling needs coordinates', async () => {
        assert.equal((await call('PUT', `/api/attendance/sites/${BR01}`, 'admin1', { enabled: true, ...SITE })).status, 403, 'branch manager cannot move the geofence');
        const noCoords = await call('PUT', `/api/attendance/sites/${BR01}`, 'owner', { enabled: true });
        assert.match(noCoords.body.error, /koordinat/i);
        const saved = ok(await call('PUT', `/api/attendance/sites/${BR01}`, 'owner', { enabled: true, ...SITE, radius_m: 100 }));
        assert.equal(saved.site.enabled, true);
        assert.equal(saved.site.require_qr, true);
        assert.equal(saved.site.require_selfie, true);
        const me = ok(await call('GET', `/api/attendance/me?device_uid=${PHONE_A}`, 'kasir1'));
        assert.deepEqual(me.locations.map((l) => l.id), [BR01]);
        assert.equal(me.locations[0].site.radius_m, 100);
        assert.equal(me.device, null);
    });

    await t.test('devices: approved by a manager; one phone per employee; nobody approves their own', async () => {
        const reg = ok(await call('POST', '/api/attendance/devices', 'kasir1', { device_uid: PHONE_A, platform: 'android', label: 'HP Kasir 1' }), 201);
        assert.equal(reg.device.status, 'pending');
        const early = await call('POST', '/api/attendance/challenge', 'kasir1', { location_id: BR01, device_uid: PHONE_A, mode: 'phone' });
        assert.equal(early.status, 403, 'not approved yet');

        const taken = await call('POST', '/api/attendance/devices', 'kasir2', { device_uid: PHONE_A, platform: 'android' });
        assert.equal(taken.status, 409, 'another account on the same phone');
        assert.equal((await call('POST', `/api/attendance/devices/${reg.device.id}/approve`, 'admin2')).status, 403, 'manager of another branch');
        ok(await call('POST', `/api/attendance/devices/${reg.device.id}/approve`, 'admin1'));

        const own = ok(await call('POST', '/api/attendance/devices', 'admin1', { device_uid: PHONE_B, platform: 'android' }), 201);
        assert.equal((await call('POST', `/api/attendance/devices/${own.device.id}/approve`, 'admin1')).status, 403, 'own device');
        ok(await call('POST', `/api/attendance/devices/${own.device.id}/approve`, 'owner'));
        state.adminDevice = own.device.id;
    });

    await t.test('kiosk: registered by a manager; its QR changes and expires', async () => {
        assert.equal((await call('POST', '/api/attendance/kiosks', 'kasir1', { device_uid: KIOSK, location_id: BR01 })).status, 403);
        assert.equal((await call('POST', '/api/attendance/kiosks', 'admin1', { device_uid: PHONE_A, location_id: BR01 })).status, 409, 'a personal phone');
        ok(await call('POST', '/api/attendance/kiosks', 'admin1', { device_uid: KIOSK, location_id: BR01, label: 'Tablet kasir BR01' }), 201);
        const code = await qr();
        assert.match(code, /^GGABSEN\.2\.\d+\.[0-9a-f]{20}$/);
        const [site] = await q('SELECT * FROM attendance_sites WHERE location_id = ?', [BR01]);
        assert.equal(att.verifyQr({ ...site, location_id: BR01 }, code), true);
        assert.equal(att.verifyQr({ ...site, location_id: BR01 }, code, Date.now() + 120_000), false, 'two windows later');
        assert.equal(att.verifyQr({ ...site, location_id: BR02 }, code), false, 'another location');
        const kiosk = ok(await call('GET', `/api/attendance/kiosk?device_uid=${KIOSK}`, 'kasir1'));
        assert.ok(kiosk.staff.some((s) => s.id === USERS.kasir1));
        assert.equal((await call('GET', `/api/attendance/kiosk?device_uid=${KIOSK}`, 'kasir2')).status, 403, 'staff of another branch');
    });

    await t.test('fake GPS, outside the area, no QR: rejected and kept for the audit trail', async () => {
        const mocked = ok(await clock('kasir1', {
            nonce: await challenge('kasir1'), type: 'in', device_uid: PHONE_A, samples: samplesAt(SITE.latitude, SITE.longitude, { mocked: true }), qr_code: await qr(), liveness: LIVE,
        }), 201);
        assert.equal(mocked.event.status, 'rejected');
        assert.ok(mocked.event.flags.some((f) => f.code === 'mock_location'));
        assert.match(mocked.message, /fake GPS/);

        const far = ok(await clock('kasir1', {
            nonce: await challenge('kasir1'), type: 'in', device_uid: PHONE_A, samples: samplesAt(SITE.latitude + 0.01, SITE.longitude), qr_code: await qr(), liveness: LIVE,
        }), 201);
        assert.equal(far.event.status, 'rejected');
        assert.ok(far.event.flags.some((f) => f.code === 'outside_geofence'));
        assert.ok(far.event.distance_m > 1000);

        const noQr = ok(await clock('kasir1', { nonce: await challenge('kasir1'), type: 'in', device_uid: PHONE_A, samples: samplesAt(SITE.latitude, SITE.longitude), liveness: LIVE }), 201);
        assert.equal(noQr.event.status, 'rejected');
        assert.ok(noQr.event.flags.some((f) => f.code === 'qr_missing'));
        const forged = ok(await clock('kasir1', {
            nonce: await challenge('kasir1'), type: 'in', device_uid: PHONE_A, samples: samplesAt(SITE.latitude, SITE.longitude), qr_code: 'GGABSEN.2.1.0000000000', liveness: LIVE,
        }), 201);
        assert.ok(forged.event.flags.some((f) => f.code === 'qr_invalid'));

        const me = ok(await call('GET', `/api/attendance/me?device_uid=${PHONE_A}`, 'kasir1'));
        assert.equal(me.today.open, false, 'rejected attempts do not count');
        assert.equal(me.events.length, 4);
    });

    await t.test('a real clock-in is accepted; a replayed request and a second clock-in are refused', async () => {
        const nonce = await challenge('kasir1');
        const payload = { nonce, type: 'in', device_uid: PHONE_A, samples: samplesAt(SITE.latitude, SITE.longitude), qr_code: await qr(), liveness: LIVE };
        const noSelfie = await clock('kasir1', payload, { selfie: null });
        assert.equal(noSelfie.status, 400, 'selfie required');
        assert.match(noSelfie.body.error, /selfie/i);
        const good = ok(await clock('kasir1', payload), 201);
        assert.equal(good.event.status, 'accepted', JSON.stringify(good.event.flags));
        assert.equal(good.event.qr_ok, true);
        assert.ok(good.event.distance_m < 20);
        assert.equal(good.event.has_selfie, true);
        state.kasirIn = good.event.id;

        const replay = await clock('kasir1', payload);
        assert.equal(replay.status, 409, 'nonce already used');
        const again = await clock('kasir1', { ...payload, nonce: await challenge('kasir1'), qr_code: await qr() });
        assert.equal(again.status, 409);
        assert.match(again.body.error, /Sudah absen masuk/);
    });

    await t.test('doubtful signals are flagged for a manager; nobody reviews their own', async () => {
        // Same coordinates every sample, no liveness check, phone clock 10 minutes off.
        const flat = Array.from({ length: 3 }, () => ({ lat: SITE.latitude, lng: SITE.longitude, accuracy: 3, mocked: false, time: Date.now() }));
        const flagged = ok(await clock('admin1', {
            nonce: await challenge('admin1', { device: PHONE_B }), type: 'in', device_uid: PHONE_B, samples: flat, qr_code: await qr('admin1'),
            device_time: new Date(Date.now() - 600_000).toISOString(),
        }), 201);
        assert.equal(flagged.event.status, 'flagged');
        const codes = flagged.event.flags.map((f) => f.code).sort();
        assert.deepEqual(codes, ['clock_skew', 'liveness_unverified', 'static_location']);
        assert.match(flagged.message, /menunggu pemeriksaan/);

        assert.equal((await call('POST', `/api/attendance/events/${flagged.event.id}/review`, 'admin1', { decision: 'approve' })).status, 403);
        assert.equal((await call('POST', `/api/attendance/events/${flagged.event.id}/review`, 'owner', { decision: 'reject' })).status, 400, 'reject needs a reason');
        const reviewed = ok(await call('POST', `/api/attendance/events/${flagged.event.id}/review`, 'owner', { decision: 'approve', note: 'Dicek CCTV' }));
        assert.equal(reviewed.event.status, 'accepted');
        assert.equal(reviewed.event.reviewed_by_name, 'Super Admin');
    });

    await t.test('shift lock: only someone clocked in here opens the cashier shift', async () => {
        const kasir2 = await call('POST', '/api/cash-sessions', 'kasir2', { location_id: BR02, opening_cash: 500000 });
        assert.equal(kasir2.status, 201, 'attendance is off at BR02');
        ok(await call('POST', '/api/cash-sessions', 'kasir1', { location_id: BR01, opening_cash: 500000 }), 201);
        // admin1 is clocked in (reviewed above); someone at BR01 who is not:
        await q("UPDATE attendance_events SET status = 'void' WHERE user_id = ?", [USERS.admin1]);
        const blocked = await call('POST', '/api/cash-sessions', 'admin1', { location_id: BR01, opening_cash: 0 });
        assert.equal(blocked.status, 409);
        assert.match(blocked.body.error, /Absen masuk dulu/);
        await q("UPDATE attendance_events SET status = 'accepted' WHERE user_id = ? AND status = 'void'", [USERS.admin1]);
    });

    await t.test('kiosk: employee picks their name and enters their PIN; wrong PINs lock', async () => {
        assert.equal((await call('POST', '/api/attendance/pin', 'kasir1', { password: 'Password#123', pin: '111111' })).status, 400, 'too easy');
        assert.equal((await call('POST', '/api/attendance/pin', 'kasir1', { password: 'salah', pin: '482913' })).status, 400, 'wrong password');
        ok(await call('POST', '/api/attendance/pin', 'kasir1', { password: 'Password#123', pin: '482913' }));

        const kioskClock = async (pin) => clock('admin1', {
            nonce: await challenge('admin1', { device: KIOSK, mode: 'kiosk' }), mode: 'kiosk', type: 'out', device_uid: KIOSK, user_id: USERS.kasir1, pin, liveness: LIVE,
        });
        const wrong = await kioskClock('000000');
        assert.equal(wrong.status, 400);
        assert.match(wrong.body.error, /PIN salah/);
        const out = ok(await kioskClock('482913'), 201);
        assert.equal(out.event.status, 'accepted');
        assert.equal(out.event.source, 'kiosk');
        assert.equal(out.event.user_id, USERS.kasir1);
        assert.equal(out.event.created_by, USERS.admin1, 'who held the tablet');

        assert.equal((await call('POST', '/api/attendance/challenge', 'kasir1', { location_id: BR01, device_uid: KIOSK, mode: 'phone' })).status, 403, 'a kiosk is not a phone');
    });

    await t.test('manager: manual entries (marked, never for themselves), void with reason', async () => {
        const at = new Date(Date.now() - 3600_000).toISOString();
        assert.equal((await call('POST', '/api/attendance/manual', 'admin1', { user_id: USERS.admin1, location_id: BR01, type: 'out', occurred_at: at, reason: 'x' })).status, 403);
        assert.equal((await call('POST', '/api/attendance/manual', 'admin1', { user_id: USERS.kasir1, location_id: BR01, type: 'in', occurred_at: at })).status, 400, 'reason');
        const manual = ok(await call('POST', '/api/attendance/manual', 'admin1', { user_id: USERS.kasir1, location_id: BR01, type: 'in', occurred_at: at, reason: 'HP rusak' }), 201);
        assert.equal(manual.event.source, 'manual');
        assert.ok(manual.event.flags.some((f) => f.code === 'manual'));
        const voided = ok(await call('POST', `/api/attendance/events/${manual.event.id}/void`, 'admin1', { reason: 'Salah jam' }));
        assert.equal(voided.event.status, 'void');
        assert.equal((await call('POST', `/api/attendance/events/${manual.event.id}/void`, 'admin1', { reason: 'lagi' })).status, 409);
        assert.equal((await call('POST', `/api/attendance/events/${state.kasirIn}/review`, 'admin1', { decision: 'approve' })).status, 409, 'not flagged');
    });

    await t.test('board, recap and private selfies', async () => {
        const board = ok(await call('GET', `/api/attendance/board?location_id=${BR01}`, 'admin1'));
        const kasir = board.people.find((p) => p.user_id === USERS.kasir1);
        assert.equal(kasir.status, 'done');
        assert.equal(kasir.rejected, 4);
        assert.ok(kasir.first_in && kasir.last_out);
        assert.equal(board.people.find((p) => p.user_id === USERS.admin1).status, 'working');
        assert.equal((await call('GET', `/api/attendance/board?location_id=${BR01}`, 'kasir1')).status, 403);
        assert.equal((await call('GET', `/api/attendance/board?location_id=${BR02}`, 'admin1')).status, 403);

        const recap = ok(await call('GET', `/api/attendance/recap?location_id=${BR01}`, 'admin1'));
        const row = recap.people.find((p) => p.user_id === USERS.kasir1);
        assert.equal(row.days_present, 1);
        assert.equal(row.rejected, 4);

        const token = (u) => `Bearer ${jwt.sign({ userId: USERS[u] }, process.env.JWT_SECRET, { expiresIn: '1h' })}`;
        const photo = (u) => fetch(`${base}/api/attendance/events/${state.kasirIn}/selfie`, { headers: { Authorization: token(u) } });
        assert.equal((await photo('kasir1')).status, 200, 'own');
        assert.equal((await photo('admin1')).status, 200, 'their manager');
        assert.equal((await photo('kasir2')).status, 403, 'a colleague elsewhere');
        const mine = ok(await call('GET', '/api/attendance/events', 'kasir2'));
        assert.equal(mine.events.length, 0, 'employees only see their own');
    });

    await t.test('selfies are deleted after 90 days', async () => {
        const [row] = await q('SELECT selfie_path FROM attendance_events WHERE id = ?', [state.kasirIn]);
        const file = path.join(selfieDir, row.selfie_path);
        assert.ok(fs.existsSync(file));
        await q('UPDATE attendance_events SET occurred_at = DATE_SUB(NOW(), INTERVAL 91 DAY) WHERE id = ?', [state.kasirIn]);
        assert.ok((await att.purgeOldSelfies(pool)) >= 1);
        assert.equal(fs.existsSync(file), false);
        const [after] = await q('SELECT selfie_path, selfie_purged_at FROM attendance_events WHERE id = ?', [state.kasirIn]);
        assert.equal(after.selfie_path, null);
        assert.ok(after.selfie_purged_at);
    });
});
