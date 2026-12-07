#!/usr/bin/env node
/**
 * Fills the gap in the test period: 2026-11-15 .. 2026-12-05.
 *
 * Everything is posted through the real routers, in this process, on a simulated clock
 * (same trick as API/scripts/demo-year.js): Date and MySQL NOW() follow simNow, so document
 * numbers, journal dates and stock movement times all land on the day they belong to.
 *
 *   node API/scripts/fill-period.js                # fill every missing day
 *   node API/scripts/fill-period.js --dry          # plan only, no writes
 *   node API/scripts/fill-period.js --from=... --to=...
 *
 * Store model:
 *   WH  = Gudang Utama (warehouse)    BR01/BR02/BR03 = branches
 * Every Monday the warehouse buys stock (goods receipt -> inventory / accounts payable).
 * Every morning it ships what the branches need (transfer send) and the branches receive it.
 * Branches open a shift, sell all day, and close the shift at night.
 */
require('dotenv').config();
const fs = require('fs');
const path = require('path');
const jwt = require('jsonwebtoken');
const crypto = require('crypto');

const RealDate = Date;
const args = Object.fromEntries(process.argv.slice(2).filter((a) => a.startsWith('--')).map((a) => {
    const [k, v] = a.replace(/^--/, '').split('=');
    return [k, v === undefined ? true : v];
}));

const FROM = args.from || '2026-11-15';
const TO = args.to || '2026-12-05';
const DRY = args.dry === true;
const SEED = Number(args.seed || 55);
if (process.env.NODE_ENV === 'production') {
    console.error('refusing to run with NODE_ENV=production');
    process.exit(1);
}

// ── simulated clock ───────────────────────────────────────────────────────────
let simNow = 0;
class SimDate extends RealDate {
    constructor(...a) {
        if (a.length === 0) super(simNow);
        else super(...a);
    }
    static now() { return simNow; }
}
const setClock = (t) => { simNow = t; };
const parseDay = (s) => { const [y, m, d] = s.split('-').map(Number); return new RealDate(y, m - 1, d); };
const addDays = (s, n) => { const d = parseDay(s); d.setDate(d.getDate() + n); return ymd(d); };
const ymd = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const dow = (s) => parseDay(s).getDay();
const at = (day, h, m = 0, s = 0) => { const d = parseDay(day); d.setHours(h, m, s, Math.floor(rand() * 999)); return d.getTime(); };

// ── random (seeded, reproducible) ─────────────────────────────────────────────
let rngState = SEED >>> 0;
const rand = () => {
    rngState = (rngState + 0x6D2B79F5) >>> 0;
    let t = rngState;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
};
const chance = (p) => rand() < p;
const between = (a, b) => a + Math.floor(rand() * (b - a + 1));
const pick = (l) => l[Math.floor(rand() * l.length)];
const weighted = (items, w) => {
    const total = items.reduce((s, i) => s + w(i), 0);
    let r = rand() * total;
    for (const i of items) { r -= w(i); if (r <= 0) return i; }
    return items[items.length - 1];
};
const roundTo = (n, step) => Math.round(n / step) * step;

// ── the shop ──────────────────────────────────────────────────────────────────
const LOC = { WH: 1, BR01: 2, BR02: 3, BR03: 4 };
// Which warehouse supplier supplies what, and at what cost (cost = the real purchase price used).
const SUPPLIER_OF = { Spring: 'SSD', Samsung: 'SSD', Xiaomi: 'MGN', OPPO: 'MGN', vivo: 'MGN', realme: 'SSD', Infinix: 'MGN' };

const report = { sales: 0, salesValue: 0, receipts: 0, receiptValue: 0, transfers: 0, expenses: 0, expenseValue: 0, journeys: 0, opened: 0, closed: 0, errors: [] };
const daily = new Map();

// ── API harness (mounted routers, no network) ─────────────────────────────────
let pool; let server; let BASE;
const USERS = {};

const api = async (user, method, url, body) => {
    const token = jwt.sign({ userId: USERS[user] }, process.env.JWT_SECRET, { expiresIn: '1d' });
    const res = await fetch(BASE + '/api' + url, {
        method,
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
        ...(body ? { body: JSON.stringify(body) } : {}),
    });
    const text = await res.text();
    let json = null;
    try { json = text ? JSON.parse(text) : null; } catch { json = { raw: text.slice(0, 200) }; }
    if (!res.ok) {
        const error = new Error(json?.error || json?.message || `HTTP ${res.status}`);
        error.status = res.status;
        error.body = json;
        throw error;
    }
    return json;
};

const step = async (label, fn) => {
    try {
        return await fn();
    } catch (e) {
        report.errors.push(`${new RealDate(simNow).toISOString().slice(0, 16)} ${label}: ${String(e.message).slice(0, 160)}`);
        return null;
    }
};

// ── stock helpers ─────────────────────────────────────────────────────────────
const stockQty = new Map(); // `${loc}:${variant}` -> qty
const unitsCache = new Map(); // `${loc}:${variant}` -> [unit ids]
const vkey = (loc, v) => `${loc}:${v.id}`;

const loadStock = async () => {
    const [levels] = await pool.query('SELECT location_id, variant_id, qty FROM stock_levels');
    stockQty.clear();
    for (const r of levels) stockQty.set(`${r.location_id}:${r.variant_id}`, Number(r.qty));
    const [units] = await pool.query("SELECT id, variant_id, location_id FROM product_units WHERE status = 'in_stock' ORDER BY created_at");
    unitsCache.clear();
    for (const u of units) {
        const k = `${u.location_id}:${u.variant_id}`;
        if (!unitsCache.has(k)) unitsCache.set(k, []);
        unitsCache.get(k).push(u.id);
    }
};
const available = (loc, v) => (v.serialized ? (unitsCache.get(vkey(loc, v)) || []).length : (stockQty.get(vkey(loc, v)) || 0));
const reloadAll = async () => {
    await loadStock();
    const [rows] = await pool.query('SELECT id, variant_id FROM product_variants WHERE is_active = 1');
    const byId = new Map(rows.map((r) => [r.id, r.variant_id]));
    return byId;
};

// ── catalog ───────────────────────────────────────────────────────────────────
let PHONES = []; // kind=goods, is_serialized -> sold per IMEI
let ACCESSORIES = []; // kind=goods, not serialized -> sold per quantity
let DIGITAL = []; // kind=digital -> sold from the pulsa deposit, no shelf stock
let SERVICES = []; // kind=service -> not stocked at all
let PM = {};
let CUSTOMERS = [];

// Display name: variant name already carries the model when it differs from the product.
const displayName = (r) => (r.variant_name && r.variant_name !== r.product_name
    ? `${r.product_name} ${r.variant_name}`
    : (r.variant_name || r.product_name));

const loadCatalog = async () => {
    const [variants] = await pool.query(
        `SELECT v.id, v.sku, v.base_price, v.cost_price, v.is_active, v.min_price,
                v.name AS variant_name, p.name AS product_name, p.is_serialized, p.kind,
                c.name AS category, COALESCE(b.name,'-') AS brand
         FROM product_variants v
         JOIN products p ON p.id = v.product_id
         LEFT JOIN categories c ON c.id = p.category_id
         LEFT JOIN brands b ON b.id = p.brand_id
         WHERE v.is_active = 1 AND p.is_active = 1`
    );
    const shape = (r) => ({
        id: r.id, key: r.sku, name: displayName(r),
        price: Number(r.base_price), cost: r.cost_price === null ? null : Number(r.cost_price),
        serialized: Boolean(r.is_serialized), kind: r.kind, cat: r.category, brand: r.brand, w: 1,
    });
    const all = variants.map(shape);
    const goods = all.filter((v) => v.kind === 'goods');
    PHONES = goods.filter((v) => v.serialized);
    ACCESSORIES = goods.filter((v) => !v.serialized);
    DIGITAL = all.filter((v) => v.kind === 'digital');
    SERVICES = all.filter((v) => v.kind === 'service');
    const [pms] = await pool.query("SELECT id, name, type, requires_reference, location_id FROM payment_methods WHERE is_active = 1 ORDER BY sort_order");
    PM = {};
    for (const p of pms) {
        if (!PM[p.type]) PM[p.type] = p.id;
        if (!PM[p.name]) PM[p.name] = p.id;
    }
    const [cus] = await pool.query('SELECT id, name, phone FROM customers WHERE deleted_at IS NULL ORDER BY id DESC LIMIT 120');
    CUSTOMERS = cus;
    return { phones: PHONES.length, acc: ACCESSORIES.length, digital: DIGITAL.length, service: SERVICES.length };
};

// Accessory / digital items have a catalog price; goods need a cost for COGS at receipt time.
const costOf = (v) => (v.cost === null ? Math.round(Number(v.price) * 0.75) : v.cost);

// ── cart building ─────────────────────────────────────────────────────────────
const TYPE_P = { phone: 0.10, acc: 0.52, digital: 0.30, service: 0.08 };
const ACC_LINES = [[1, 0.65], [2, 0.27], [3, 0.08]];
const PAYMENT_MIX = {
    phone: [['cash', 32], ['qris', 20], ['card', 30], ['transfer', 15], ['ewallet', 3]],
    acc: [['cash', 62], ['qris', 22], ['ewallet', 10], ['transfer', 6]],
    digital: [['cash', 74], ['qris', 18], ['ewallet', 8]],
    service: [['cash', 88], ['qris', 7], ['transfer', 5]],
};
const DEVICES = ['Samsung A12', 'Redmi 9A', 'OPPO A17', 'vivo Y16', 'Infinix Hot 12', 'Realme C35'];

const tender = (amount) => {
    if (chance(0.3)) return amount;
    const options = [...new Set([5_000, 10_000, 20_000, 50_000, 100_000].map((n) => Math.ceil(amount / n) * n))]
        .filter((x) => x - amount < 100_000);
    return options.length ? pick(options) : amount;
};
const reference = (type) => {
    if (type === 'ewallet') return `${pick(['DANA', 'OVO', 'GOPAY', 'SHOPEEPAY'])}-${between(10_000_000, 99_999_999)}`;
    if (type === 'card') return `EDC-${between(100_000, 999_999)}`;
    return `TRF-${between(10_000_000, 99_999_999)}`;
};

// Picks a cart the branch can actually serve from what it has on hand.
const buildCart = (loc, type) => {
    const lines = [];
    const take = (v, qty = 1, extra = {}) => {
        // Digital/service lines are not stocked, so they never fail the on-hand check.
        if (v.kind === 'goods' && available(loc, v) < qty) return false;
        const line = { v, qty, unitPrice: v.price, ...extra };
        if (v.serialized) line.unitId = (unitsCache.get(vkey(loc, v)) || [])[lines.filter((l) => l.v === v).length];
        if (v.serialized && !line.unitId) return false;
        lines.push(line);
        return true;
    };
    if (type === 'phone') {
        const inStock = PHONES.filter((v) => available(loc, v) > 0);
        if (!inStock.length) return null;
        if (!take(weighted(inStock, (v) => v.w))) return null;
        const glass = ACCESSORIES.filter((v) => /TG|Tempered/i.test(v.key || '') && available(loc, v) > 0);
        if (glass.length && chance(0.5)) take(weighted(glass, (v) => 3));
        const casing = ACCESSORIES.filter((v) => /^CS-/i.test(v.key || '') && available(loc, v) > 0);
        if (casing.length && chance(0.45)) take(pick(casing));
        const sim = ACCESSORIES.filter((v) => /SIM/i.test(v.key || '') && available(loc, v) > 0);
        if (sim.length && chance(0.1)) take(pick(sim));
    } else if (type === 'acc') {
        const count = weighted(ACC_LINES, (x) => x[1])[0];
        let candidates = ACCESSORIES.filter((v) => available(loc, v) > 0);
        for (let i = 0; i < count && candidates.length; i += 1) {
            const v = weighted(candidates, (x) => x.w);
            candidates = candidates.filter((x) => x !== v);
            const qty = v.price < 60_000 && chance(0.1) ? 2 : 1;
            if (!take(v, qty)) continue;
        }
    } else if (type === 'digital') {
        if (!DIGITAL.length) return null;
        if (!take(weighted(DIGITAL, (v) => v.w))) return null;
        const data = DIGITAL.filter((v) => /Data|GB/i.test(v.name));
        if (data.length && chance(0.1)) take(weighted(data, (v) => v.w));
    } else {
        if (!SERVICES.length) return null;
        const v = weighted(SERVICES, (x) => x.w);
        lines.push({ v, qty: 1, unitPrice: roundTo(between(Math.round(v.price * 0.75), Math.round(v.price * 1.6)), 5_000), description: pick(DEVICES) });
    }
    return lines.length ? lines : null;
};

const doSale = async (b, day) => {
    const shift = Shift[b.code];
    if (!shift) return;
    const loc = LOC[b.code];
    const p = { ...TYPE_P };
    const type = weighted(Object.keys(p), (k) => p[k]);
    if (type === 'digital' && !DIGITAL.length) return;
    const lines = buildCart(loc, type);
    if (!lines) return;

    let customer = null;
    const wants = type === 'phone' ? 1 : type === 'service' ? 0.4 : 0.04;
    if (chance(wants) && CUSTOMERS.length) customer = pick(CUSTOMERS);

    const methodType = weighted(PAYMENT_MIX[type], (x) => x[1])[0];
    const methodId = PM[methodType] || PM.cash;
    const total = lines.reduce((s, l) => s + l.unitPrice * l.qty, 0);

    let payments;
    if (methodType === 'cash') {
        payments = [{ payment_method_id: PM.cash, amount: tender(total) }];
    } else {
        const pm = PM[methodType] || PM.qris;
        payments = [{ payment_method_id: pm, amount: total, ...(['ewallet', 'card', 'transfer'].includes(methodType) ? { reference: reference(methodType) } : {}) }];
    }

    const body = {
        id: crypto.randomUUID(),
        location_id: loc,
        cash_session_id: shift.id,
        occurred_at: new RealDate(simNow).toISOString(),
        lines: lines.map((l) => {
            if (l.v.serialized) return { variant_id: l.v.id, unit_ids: [l.unitId] };
            if (l.v.kind === 'service') return { variant_id: l.v.id, qty: 1, unit_price: l.unitPrice, description: l.description };
            return { variant_id: l.v.id, qty: l.qty };
        }),
        payments,
        ...(customer ? { customer_id: customer.id } : {}),
    };

    const ok = await step(`sale ${b.code}`, () => api(shift.user, 'POST', '/sales', body));
    if (!ok) return;
    report.sales += 1;
    report.salesValue += total;
    const d = daily.get(day) || { sales: 0, value: 0 };
    d.sales += 1; d.value += total;
    daily.set(day, d);
    // Take it out of our local snapshot, so the next sale sees what is really left.
    for (const l of lines) {
        if (l.v.kind !== 'goods') continue; // digital/service are not shelf stock
        if (l.v.serialized) {
            const arr = unitsCache.get(vkey(loc, l.v)) || [];
            unitsCache.set(vkey(loc, l.v), arr.filter((id) => id !== l.unitId));
        } else {
            stockQty.set(vkey(loc, l.v), (stockQty.get(vkey(loc, l.v)) || 0) - l.qty);
        }
    }
};

// ── shifts ────────────────────────────────────────────────────────────────────
const Shift = {};
const shiftUser = (b, day) => (dow(day) === b.dayOff ? b.admin : b.kasir);

const openShift = async (b, day) => {
    const user = shiftUser(b, day);
    const ok = await step(`open shift ${b.code}`, () => api(user, 'POST', '/cash-sessions', { location_id: LOC[b.code], opening_cash: 500_000 }));
    if (!ok) return;
    Shift[b.code] = { id: ok.session.id, user };
    report.opened += 1;
};

const CASH_DIFFS = [[-50_000, 1], [-20_000, 2], [-10_000, 3], [-5_000, 4], [-2_000, 4], [1_000, 2], [5_000, 2], [10_000, 1]];
const closeShift = async (b) => {
    const s = Shift[b.code];
    if (!s) return;
    const ok = await step(`close shift ${b.code}`, async () => {
        const { session } = await api(s.user, 'GET', `/cash-sessions/${s.id}`);
        const expected = Number(session.summary.expected_cash);
        const diff = chance(0.9) ? 0 : weighted(CASH_DIFFS, (x) => x[1])[0];
        return api(s.user, 'POST', `/cash-sessions/${s.id}/close`, {
            counted_cash: Math.max(0, expected + diff),
            note: diff < 0 ? 'Kas kurang, sudah dihitung ulang' : diff > 0 ? 'Kas lebih' : null,
        });
    });
    if (ok) report.closed += 1;
    Shift[b.code] = null;
};

// ── warehouse: buying stock ───────────────────────────────────────────────────
const BRANCHES = [
    { code: 'BR01', loc: LOC.BR01, kasir: 'kasir1', admin: 'admin1', dayOff: 1, base: 20 },
    { code: 'BR02', loc: LOC.BR02, kasir: 'kasir2', admin: 'admin2', dayOff: 2, base: 17 },
    { code: 'BR03', loc: LOC.BR03, kasir: 'kasir3', admin: 'admin3', dayOff: 3, base: 13 },
];

// What the warehouse buys: a spread of phones (needs IMEIs) plus accessories in bulk.
const buyPlan = () => {
    const items = [];
    const phones = PHONES.filter((v) => v.serialized);
    const chosen = new Set();
    while (chosen.size < Math.min(3, phones.length)) chosen.add(pick(phones));
    for (const v of chosen) {
        const qty = between(1, 3);
        items.push({ variant_id: v.id, qty, unit_cost: costOfPhone(v), units: Array.from({ length: qty }, () => ({ imei1: genImei(), imei2: genImei() })) });
    }
    const accs = ACCESSORIES.filter((v) => !v.serialized);
    for (let i = 0; i < Math.min(4, accs.length); i += 1) {
        const v = pick(accs);
        if (items.some((x) => x.variant_id === v.id)) continue;
        items.push({ variant_id: v.id, qty: between(6, 20), unit_cost: costOf(v) });
    }
    return items;
};

let imeiSeq = 0;
// A structurally valid IMEI (15 digits, Luhn check digit) so the stock service accepts it.
const genImei = () => {
    imeiSeq += 1;
    const base = `35${String(120000000 + imeiSeq).padStart(12, '0')}`.slice(0, 14);
    let sum = 0;
    for (let i = 0; i < 14; i += 1) {
        let d = Number(base[i]);
        if (i % 2 === 1) { d *= 2; if (d > 9) d -= 9; }
        sum += d;
    }
    return base + String((10 - (sum % 10)) % 10);
};
const costOfPhone = (v) => Math.round(v.price * 0.82);

const SUPPLIERS = {};
const loadSuppliers = async () => {
    const [rows] = await pool.query('SELECT id, code, name FROM suppliers ORDER BY id');
    for (const r of rows) SUPPLIERS[r.code] = r.id;
};

const warehouseReceipt = async (day) => {
    const items = buyPlan();
    if (!items.length) return;
    const created = await step('receipt create', () => api('gudang', 'POST', '/purchasing/receipts', {
        location_id: LOC.WH,
        supplier_id: pick(Object.values(SUPPLIERS)),
        invoice_no: `INV-${ymd(new RealDate(simNow)).replace(/-/g, '')}-${between(100, 999)}`,
        invoice_date: day,
        due_date: addDays(day, 14),
        received_date: day,
        note: 'Pembelian stok mingguan',
        items,
    }));
    if (!created) return;
    const posted = await step('receipt post', () => api('gudang', 'POST', `/purchasing/receipts/${created.receipt.id}/post`));
    if (!posted) return;
    report.receipts += 1;
    const value = Number(created.receipt.grand_total || 0);
    report.receiptValue += value;
    // Update the snapshot: the goods are now in the warehouse.
    for (const it of items) {
        const v = PHONES.concat(ACCESSORIES).find((x) => x.id === it.variant_id);
        if (!v) continue;
        if (v.serialized) {
            const k = vkey(LOC.WH, v);
            // The server assigned the unit ids; reload them for this variant.
            const [rows] = await pool.query("SELECT id FROM product_units WHERE variant_id = ? AND location_id = ? AND status = 'in_stock'", [v.id, LOC.WH]);
            unitsCache.set(k, rows.map((r) => r.id));
        } else {
            const k = vkey(LOC.WH, v);
            stockQty.set(k, (stockQty.get(k) || 0) + it.qty);
        }
    }
};

// ── warehouse: sending stock to the branches ──────────────────────────────────
const warehouseTransfer = async (day, b) => {
    const items = [];
    // Top up the fast movers: anything the branch is low on.
    const candidates = ACCESSORIES.filter((v) => available(LOC[b.loc], v) < 8);
    for (const v of candidates.slice(0, 6)) {
        const have = available(LOC.WH, v);
        if (have <= 0) continue;
        items.push({ variant_id: v.id, qty: Math.min(have, between(6, 12)) });
    }
    const phoneNeed = PHONES.filter((v) => v.serialized && available(LOC[b.loc], v) < 1 && available(LOC.WH, v) > 0);
    for (const v of phoneNeed.slice(0, 3)) {
        const units = (unitsCache.get(vkey(LOC.WH, v)) || []).slice(0, between(1, 2));
        if (units.length) items.push({ variant_id: v.id, unit_ids: units });
    }
    if (!items.length) return;
    const created = await step(`transfer create ${b.code}`, () => api('gudang', 'POST', '/transfers', {
        from_location_id: LOC.WH, to_location_id: LOC[b.loc], note: 'Pengiriman stok harian', items,
    }));
    if (!created) return;
    const sent = await step(`transfer send ${b.code}`, () => api('gudang', 'POST', `/transfers/${created.transfer.id}/send`, { date: day }));
    if (!sent) return;
    // Receive it at the branch later the same morning.
    setClock(at(day, 10, 30));
    const received = await step(`transfer receive ${b.code}`, () => api(b.admin, 'POST', `/transfers/${created.transfer.id}/receive`, { date: day }));
    if (!received) return;
    report.transfers += 1;
    for (const it of items) {
        const v = PHONES.concat(ACCESSORIES).find((x) => x.id === it.variant_id);
        if (!v) continue;
        if (v.serialized) {
            const [rows] = await pool.query("SELECT id FROM product_units WHERE variant_id = ? AND location_id = ? AND status = 'in_stock'", [v.id, LOC[b.loc]]);
            unitsCache.set(vkey(LOC[b.loc], v), rows.map((r) => r.id));
        } else {
            stockQty.set(vkey(LOC[b.loc], v), (stockQty.get(vkey(LOC[b.loc], v)) || 0) + it.qty);
            stockQty.set(vkey(LOC.WH, v), (stockQty.get(vkey(LOC.WH, v)) || 0) - it.qty);
        }
    }
};

// ── a branch's day ────────────────────────────────────────────────────────────
const branchDay = (b, day, fromHour) => {
    const busy = (day >= '2026-11-25' && day <= '2026-12-02') || day.slice(5) >= '12-01';
    const base = b.base * (busy ? 1.4 : 1) * (dow(day) === 0 ? 1.15 : dow(day) === 6 ? 1.3 : 1);
    const count = Math.max(4, Math.round(base + (rand() - 0.5) * 6));
    for (let i = 0; i < count; i += 1) {
        const hour = fromHour + Math.floor((i / count) * 12);
        setClock(at(day, Math.min(20, Math.max(fromHour, hour)), between(0, 59)));
        schedule.push({ t: simNow, label: 'sale', fn: () => doSale(b, day) });
    }
};

const schedule = [];

// ── expenses, once a month per branch ────────────────────────────────────────
const EXPENSE_PLAN = [
    { code: '6-1000', label: 'Sewa' },
    { code: '6-2000', label: 'Listrik' },
    { code: '6-3000', label: 'Gaji' },
];

const monthlyExpenses = async (day, locId, scale) => {
    const SEWA = { BR01: 6_000_000, BR02: 5_000_000, BR03: 4_000_000, WH: 8_000_000 };
    const code = Object.keys(SEWA).find((k) => LOC[k] === locId);
    await step(`expense rent ${code}`, () => api('akuntan', 'POST', '/expenses', {
        location_id: locId, account_code: '6-1000', amount: SEWA[code], paid_from: 'bank',
        payee: 'Pemilik Ruko', note: 'Sewa bulanan',
    }));
    report.expenses += 1;
    report.expenseValue += SEWA[code];
    const listrik = roundTo(between(900_000, 1_800_000) * scale, 10_000);
    await step(`expense power ${code}`, () => api('akuntan', 'POST', '/expenses', {
        location_id: locId, account_code: '6-2000', amount: listrik, paid_from: 'bank',
        payee: 'PLN', note: 'Listrik bulanan',
    }));
    report.expenses += 1;
    report.expenseValue += listrik;
};

// ── main ──────────────────────────────────────────────────────────────────────
const main = async () => {
    const days = [];
    for (let d = FROM; d <= TO; d = addDays(d, 1)) days.push(d);
    console.log(`fill-period: ${FROM} .. ${TO} (${days.length} days), dry=${DRY}`);

    // The catalog is read before the clock takes over (it is a plain read).
    globalThis.Date = SimDate;
    simNow = at(FROM, 6, 0);
    pool = require('../src/db');
    const rawGet = pool.getConnection.bind(pool);
    pool.getConnection = async () => {
        const conn = await rawGet();
        if (conn.connection.__simNow !== simNow) {
            await conn.query(`SET TIMESTAMP = ${(simNow / 1000).toFixed(3)}`);
            conn.connection.__simNow = simNow;
        }
        return conn;
    };
    for (const method of ['execute', 'query']) {
        pool[method] = async (...a) => {
            const conn = await pool.getConnection();
            try { return await conn[method](...a); } finally { conn.release(); }
        };
    }

    await loadCatalog();
    await loadSuppliers();
    await loadStock();

    const [users] = await pool.query('SELECT id, username FROM users');
    for (const u of users) USERS[u.username] = u.id;

    const express = require('express');
    const cookieParser = require('cookie-parser');
    const app = express();
    app.use(express.json({ limit: '20mb' }));
    app.use(cookieParser());
    for (const [prefix, file] of [['categories', 'categories'], ['vouchers', 'vouchers'], ['catalog', 'catalog'], ['stock', 'stock'],
        ['purchasing', 'purchasing'], ['transfers', 'transfers'], ['opnames', 'opnames'], ['customers', 'customers'],
        ['cash-sessions', 'cash_sessions'], ['sales', 'sales'], ['accounting', 'accounting'], ['expenses', 'expenses'], ['pulsa-deposit', 'pulsa_deposit']]) {
        app.use(`/api/${prefix}`, require(`../src/routes/${file}`));
    }
    server = await new Promise((resolve) => {
        const s = app.listen(0, '127.0.0.1', () => resolve(s));
    });
    BASE = `http://127.0.0.1:${server.address().port}`;
    console.log('catalog:', { phones: PHONES.length, acc: ACCESSORIES.length, digital: DIGITAL.length, service: SERVICES.length });

    if (DRY) {
        for (const day of days) {
            const plan = [];
            if (dow(day) === 1) plan.push('receipt');
            if (dow(day) !== 0) plan.push('transfer x3');
            plan.push('shifts x3 + sales');
            console.log(' ', day, `(${'Sun Mon Tue Wed Thu Fri Sat'.split(' ')[dow(day)]})`, plan.join(', '));
        }
        server.close();
        await pool.end();
        return;
    }

    for (const day of days) {
        setClock(at(day, 7, 30));
        if (dow(day) === 1) await warehouseReceipt(day);
        await loadStock(); // keep the snapshot honest after the purchase

        // The shop trades every day (Sunday is one of the busiest), so stock is topped up daily.
        for (const b of BRANCHES) await warehouseTransfer(day, b);
        await loadStock();

        setClock(at(day, 8, 0));
        for (const b of BRANCHES) await openShift(b, day);
        for (const b of BRANCHES) branchDay(b, day, 9);

        while (schedule.length) {
            let i = 0;
            for (let j = 1; j < schedule.length; j += 1) if (schedule[j].t < schedule[i].t) i = j;
            const ev = schedule.splice(i, 1)[0];
            setClock(ev.t);
            await ev.fn();
        }

        setClock(at(day, 21, 30));
        for (const b of BRANCHES) await closeShift(b);

        setClock(at(day, 22, 0));
        if (day === '2026-11-20' || day === '2026-12-01') {
            await monthlyExpenses(day, LOC.BR01, 1.2);
            await monthlyExpenses(day, LOC.BR02, 1.0);
            await monthlyExpenses(day, LOC.BR03, 0.8);
            await monthlyExpenses(day, LOC.WH, 1.5);
        }
        console.log(' ', day, `sales=${daily.get(day)?.sales || 0} Rp${Math.round(daily.get(day)?.value || 0).toLocaleString('id-ID')} errors=${report.errors.length}`);
    }

    server.close();
    await pool.end();
    fs.writeFileSync(path.join('tmp', 'fill-report.json'), JSON.stringify({ from: FROM, to: TO, ...report, daily: [...daily] }, null, 2));
    console.log('\n== summary ==');
    console.log(`sales ${report.sales} (Rp${Math.round(report.salesValue).toLocaleString('id-ID')})`);
    console.log(`receipts ${report.receipts} (Rp${Math.round(report.receiptValue).toLocaleString('id-ID')})`);
    console.log(`transfers ${report.transfers}`);
    console.log(`expenses ${report.expenses} (Rp${Math.round(report.expenseValue).toLocaleString('id-ID')})`);
    console.log(`shifts opened ${report.opened}, closed ${report.closed}`);
    if (report.errors.length) {
        console.log(`errors ${report.errors.length}:`);
        for (const e of report.errors.slice(0, 40)) console.log('  !', e);
    }
};

main().catch((e) => { console.error(e); process.exit(1); });