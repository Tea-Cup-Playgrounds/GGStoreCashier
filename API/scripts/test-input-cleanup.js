#!/usr/bin/env node
/**
 * Removes two artifacts my own multi-range runs left behind:
 *   1. Duplicate monthly bills (rent, internet, PLN, PDAM, supplies) posted once per range.
 *   2. Draft goods receipts created but never posted.
 *
 * Everything goes through the real routers, so each void posts a reversing journal. The earliest
 * bill of each group is kept; later duplicates are voided. Drafts are deleted (they never posted).
 *
 *   node API/scripts/test-input-cleanup.js [--dry]
 */
const args = Object.fromEntries(process.argv.slice(2).map((a) => {
    const [k, v] = a.replace(/^--/, '').split('=');
    return [k, v === undefined ? true : v];
}));
const DRY = args.dry === true;
require('dotenv').config();
if (process.env.NODE_ENV === 'production') {
    console.error('cleanup: refusing to run with NODE_ENV=production');
    process.exit(1);
}

let pool;
let jwt;
let BASE_URL;
const USERS = {};

const q = async (sql, p = []) => (await pool.execute(sql, p))[0];

const api = async (user, method, url, body) => {
    if (DRY) return {};
    const token = jwt.sign({ userId: USERS[user] }, process.env.JWT_SECRET, { expiresIn: '1d' });
    const res = await fetch(`${BASE_URL}/api${url}`, {
        method,
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
        body: body === undefined ? undefined : JSON.stringify(body),
    });
    const text = await res.text();
    const data = text ? JSON.parse(text) : null;
    if (!res.ok) throw new Error(`${method} ${url} (${user}) ${res.status}: ${data?.error || text.slice(0, 200)}`);
    return data;
};

const main = async () => {
    pool = require('../src/db');
    jwt = require('jsonwebtoken');
    const express = require('express');
    const app = express();
    app.use(express.json({ limit: '20mb' }));
    app.use(require('cookie-parser')());
    app.use('/api/expenses', require('../src/routes/expenses'));
    app.use('/api/purchasing', require('../src/routes/purchasing'));
    const server = await new Promise((resolve) => {
        const s = app.listen(0, '127.0.0.1', () => resolve(s));
    });
    BASE_URL = `http://127.0.0.1:${server.address().port}`;
    for (const u of await q('SELECT id, username FROM users')) USERS[u.username] = u.id;

    // 1. The monthly rent is a single bill per location per month. My runs of several date ranges
    //    posted it once per run, so keep the earliest bill of each (month, location) and void the
    //    rest. Utilities and supplies repeat on purpose (per location, per fortnight), so they are
    //    left alone.
    const dupes = await q(`SELECT DATE_FORMAT(x.expense_date,'%Y-%m') AS m, x.account_id, a.code AS acc,
            x.location_id, l.code AS loc, COUNT(*) AS n
        FROM expenses x JOIN accounts a ON a.id = x.account_id LEFT JOIN locations l ON l.id = x.location_id
        WHERE x.status <> 'voided' AND x.expense_date >= '2026-11-01' AND a.code = '6-1000'
        GROUP BY m, x.account_id, x.location_id HAVING COUNT(*) > 1`);
    let voided = 0;
    for (const d of dupes) {
        const rows = await q(`SELECT id, number, expense_date, amount FROM expenses
            WHERE status <> 'voided' AND account_id = ? AND location_id <=> ? AND DATE_FORMAT(expense_date,'%Y-%m') = ?
            ORDER BY created_at, id`, [d.account_id, d.location_id, d.m]);
        for (const extra of rows.slice(1)) {
            if (DRY) {
                console.log(`  would void ${extra.number} ${d.m} ${d.loc} sewa Rp ${Math.round(Number(extra.amount)).toLocaleString('id-ID')}`);
                continue;
            }
            await api('akuntan', 'POST', `/expenses/${extra.id}/void`, { reason: 'Duplikat: sewa bulan ini sudah tercatat sekali' });
            voided += 1;
            console.log(`  void ${extra.number} ${d.m} ${d.loc} sewa Rp ${Math.round(Number(extra.amount)).toLocaleString('id-ID')}`);
        }
    }
    console.log(`cleanup: ${voided} sewa duplikat dibatalkan${DRY ? ' (dry run)' : ''}`);

    // 2. draft receipts that never posted: delete them so no stock is expected.
    const drafts = await q(`SELECT id, number, received_date, grand_total FROM goods_receipts WHERE status = 'draft'`);
    let deleted = 0;
    for (const d of drafts) {
        if (DRY) {
            console.log(`  would delete draft ${d.number}`);
            continue;
        }
        await api('gudang', 'DELETE', `/purchasing/receipts/${d.id}`);
        deleted += 1;
        console.log(`  delete draft ${d.number} Rp ${Math.round(Number(d.grand_total)).toLocaleString('id-ID')}`);
    }
    console.log(`cleanup: ${deleted} draf penerimaan dihapus${DRY ? ' (dry run)' : ''}`);

    server.close();
    await pool.end();
};

main().catch((error) => {
    console.error(error.message);
    process.exit(1);
});