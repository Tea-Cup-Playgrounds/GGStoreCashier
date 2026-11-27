// Smart shifts end to end against a real MySQL database: close requests that wait for 00:00,
// cancelling them, immediate close, selling while closing, and per-branch auto-open.
//
// Run:  TEST_DB_NAME=gg_test_shifts npm run test:integration
// The database named by TEST_DB_NAME (it must start with "gg_test") is DROPPED and re-created.
const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('path');
const { randomUUID } = require('crypto');

const DB = process.env.TEST_DB_NAME;
const skip = !DB ? 'set TEST_DB_NAME (a database name starting with gg_test) to run' : false;

const BR01 = 2;
const BR02 = 3;
const USERS = { owner: 1, admin1: 2, kasir1: 3, admin2: 4 };

let base;
let server;
let pool;
let jwt;
let shifts;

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
const state = {};

const sell = (user, sessionId, extra = {}) => call('POST', '/api/sales', user, {
    id: randomUUID(), location_id: BR01, cash_session_id: sessionId, occurred_at: new Date().toISOString(),
    lines: [{ variant_id: state.charger, qty: 1 }], payments: [{ payment_method_id: 1, amount: 85000 }], ...extra,
});
/** Pretend the close was requested yesterday, i.e. 00:00 has passed since. */
const pastMidnight = (id) => q("UPDATE cash_sessions SET close_requested_at = NOW(3) - INTERVAL 1 DAY WHERE id = ?", [id]);

test('smart shifts', { skip }, async (t) => {
    t.before(async () => {
        if (!/^gg_test/.test(DB)) throw new Error('TEST_DB_NAME must start with gg_test (the database is dropped)');
        Object.assign(process.env, {
            DB_HOST: process.env.DB_HOST || '127.0.0.1', DB_USER: process.env.DB_USER || 'root', DB_PASS: process.env.DB_PASS || '',
            DB_NAME: DB, JWT_SECRET: 'integration-test', NODE_ENV: 'test',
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
        shifts = require('../../src/services/shifts');
        const app = express();
        app.use(express.json());
        app.use(cookieParser());
        for (const [prefix, file] of [['catalog', 'catalog'], ['stock', 'stock'], ['sales', 'sales'], ['cash-sessions', 'cash_sessions'], ['locations', 'locations']]) {
            app.use(`/api/${prefix}`, require(`../../src/routes/${file}`));
        }
        server = app.listen(0);
        base = `http://127.0.0.1:${server.address().port}`;

        state.charger = ok(await call('POST', '/api/catalog/products', 'owner', {
            name: 'Charger 20W', kind: 'goods', variants: [{ sku: 'T-CHG', base_price: 85000 }],
        }), 201).product.variants[0].id;
        ok(await call('POST', '/api/stock/adjust', 'owner', { location_id: BR01, variant_id: state.charger, qty_change: 50, unit_cost: 50000, note: 'Stok uji' }));
    });
    t.after(async () => {
        server?.close();
        await pool?.end();
    });

    await t.test('close is a request: shift waits in `closing`, selling is paused, nothing posted yet', async () => {
        const opened = ok(await call('POST', '/api/cash-sessions', 'kasir1', { location_id: BR01, opening_cash: 1_000_000 }), 201).session;
        state.s1 = opened.id;
        ok(await sell('kasir1', opened.id), 201);

        const closing = ok(await call('POST', `/api/cash-sessions/${opened.id}/close`, 'kasir1', { counted_cash: 1_085_000 }));
        assert.equal(closing.session.status, 'closing');
        assert.match(closing.message, /00:00/);
        assert.equal(closing.session.pending_difference, 0);
        assert.equal(closing.session.closed_at, null);

        const current = ok(await call('GET', `/api/cash-sessions/current?location_id=${BR01}`, 'kasir1'));
        assert.equal(current.session.id, opened.id, 'a closing shift is still the current one');

        const blocked = await sell('kasir1', opened.id);
        assert.equal(blocked.status, 409);
        assert.match(blocked.body.error, /proses tutup/);

        const offline = await sell('kasir1', opened.id, { offline: true });
        assert.equal(offline.status, 201, 'an offline sale made before the close still belongs to the shift');

        const second = await call('POST', '/api/cash-sessions', 'kasir1', { location_id: BR01, opening_cash: 0 });
        assert.equal(second.status, 409);
        assert.match(second.body.error, /proses tutup/);

        assert.equal((await q("SELECT COUNT(*) n FROM journal_entries WHERE source_type = 'cash_session' AND source_id = ?", [opened.id]))[0].n, 0);
    });

    await t.test('cancel before 00:00 reopens the same shift', async () => {
        const r = ok(await call('POST', `/api/cash-sessions/${state.s1}/cancel-close`, 'kasir1'));
        assert.equal(r.session.status, 'open');
        assert.equal(r.session.counted_cash, null);
        ok(await sell('kasir1', state.s1), 201);
        const again = await call('POST', `/api/cash-sessions/${state.s1}/cancel-close`, 'kasir1');
        assert.equal(again.status, 409);
    });

    await t.test('after 00:00 the request is finalized: expected recomputed, difference posted, closed_at = request time', async () => {
        // opening 1.000.000 + 3 sales × 85.000 = 1.255.000; counted 50.000 short.
        ok(await call('POST', `/api/cash-sessions/${state.s1}/close`, 'kasir1', { counted_cash: 1_205_000, note: 'uji' }));
        await pastMidnight(state.s1);
        const [{ requested }] = await q('SELECT close_requested_at AS requested FROM cash_sessions WHERE id = ?', [state.s1]);

        assert.equal(await shifts.finalizeDueClosings(), 1);
        const [s] = await q('SELECT * FROM cash_sessions WHERE id = ?', [state.s1]);
        assert.equal(s.status, 'closed');
        assert.equal(Number(s.expected_cash), 1_255_000);
        assert.equal(Number(s.difference), -50_000);
        assert.equal(s.closed_by, USERS.kasir1);
        assert.equal(new Date(s.closed_at).getTime(), new Date(requested).getTime());

        const lines = await q(
            `SELECT a.code, jl.debit + 0 AS debit, jl.credit + 0 AS credit FROM journal_entries e
             JOIN journal_lines jl ON jl.entry_id = e.id JOIN accounts a ON a.id = jl.account_id
             WHERE e.source_type = 'cash_session' AND e.source_id = ?`, [state.s1]
        );
        assert.equal(Number(lines.find((l) => l.code === '6-9100').debit), 50_000);
        assert.equal(Number(lines.find((l) => l.code === '1-1100').credit), 50_000);

        assert.equal(await shifts.finalizeDueClosings(), 0, 'idempotent');
        const late = await call('POST', `/api/cash-sessions/${state.s1}/cancel-close`, 'kasir1');
        assert.equal(late.status, 409);
        assert.match(late.body.error, /final/);
    });

    await t.test('immediate close finalizes at once and allows a second shift the same day', async () => {
        const s = ok(await call('POST', '/api/cash-sessions', 'kasir1', { location_id: BR01, opening_cash: 500_000 }), 201).session;
        const r = ok(await call('POST', `/api/cash-sessions/${s.id}/close`, 'kasir1', { counted_cash: 500_000, immediate: true }));
        assert.equal(r.session.status, 'closed');
        assert.equal(Number(r.session.difference), 0);
        const next = ok(await call('POST', '/api/cash-sessions', 'kasir1', { location_id: BR01, opening_cash: 0 }), 201).session;
        ok(await call('POST', `/api/cash-sessions/${next.id}/close`, 'kasir1', { counted_cash: 0, immediate: true }));
    });

    await t.test('auto-open: off by default; validated settings; once per cashier per day after the set time', async () => {
        let cur = ok(await call('GET', `/api/cash-sessions/current?location_id=${BR02}`, 'admin2'));
        assert.equal(cur.session, null);
        assert.equal(cur.settings.auto_open, false, 'manual by default');

        const bad = await call('PUT', `/api/locations/${BR02}`, 'owner', { settings: { shift: { auto_open: true, auto_open_time: '25:00' } } });
        assert.equal(bad.status, 400);
        assert.match(bad.body.error, /JJ:MM/);

        // Time in the future today → nothing yet (skip the check when the test runs at 23:59).
        const now = new Date();
        if (now.getHours() < 23 || now.getMinutes() < 59) {
            ok(await call('PUT', `/api/locations/${BR02}`, 'owner', { settings: { shift: { auto_open: true, auto_open_time: '23:59', opening_cash: 750_000 } } }));
            cur = ok(await call('GET', `/api/cash-sessions/current?location_id=${BR02}`, 'admin2'));
            assert.equal(cur.session, null, 'not before the configured time');
        }

        ok(await call('PUT', `/api/locations/${BR02}`, 'owner', { settings: { shift: { auto_open: true, auto_open_time: '00:00', opening_cash: 750_000 } } }));
        cur = ok(await call('GET', `/api/cash-sessions/current?location_id=${BR02}`, 'admin2'));
        assert.equal(cur.auto_opened, true);
        assert.equal(cur.session.status, 'open');
        assert.equal(cur.session.auto_opened, true);
        assert.equal(Number(cur.session.opening_cash), 750_000);

        const again = ok(await call('GET', `/api/cash-sessions/current?location_id=${BR02}`, 'admin2'));
        assert.equal(again.session.id, cur.session.id);
        assert.equal(again.auto_opened, false);

        // Closed today → not reopened automatically the same day.
        ok(await call('POST', `/api/cash-sessions/${cur.session.id}/close`, 'admin2', { counted_cash: 750_000, immediate: true }));
        const after = ok(await call('GET', `/api/cash-sessions/current?location_id=${BR02}`, 'admin2'));
        assert.equal(after.session, null);
    });
});
