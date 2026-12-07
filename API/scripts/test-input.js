#!/usr/bin/env node
/**
 * Test input for a date range on a database that already holds data.
 *
 *   node API/scripts/test-input.js --from=2026-11-15 --to=2026-12-05 [--seed=7] [--dry]
 *
 * Unlike demo-year.js this does not reset anything: it only ADDS days through the real routers,
 * mounted in this process against the running dev database. Every request runs at a simulated
 * time (JavaScript Date and MySQL NOW()/CURRENT_TIMESTAMP follow it), so document numbers, shift
 * windows, stock movements and journal dates land on the day they belong to.
 *
 * What a day contains
 *   branches  : open shift, 15-30 sales (cash/QRIS/card/e-wallet/transfer, a few vouchers and
 *               manager discounts, occasional returns and voids), close shift with a small count
 *               difference. Phone sales get a customer; serialized IMEIs are picked from stock.
 *   warehouse : goods receipts on Mondays / 1st / 16th, transfers to branches on Tue & Fri
 *               (sent from the warehouse, received with an occasional shortage), a stock opname
 *               at month end.
 *   accounting: expenses (rent, utilities, salaries, supplies, bank fee, MDR settlement),
 *               cash deposits to the bank, QRIS/EDC settlement, pulsa top-ups, capital/drawings.
 *
 * Checks at the end: per-day sales counts, trial balance, balance sheet company-wide and per
 * location, and profit & loss for the range.
 */
const RealDate = Date;
const args = Object.fromEntries(process.argv.slice(2).map((a) => {
    const [k, v] = a.replace(/^--/, '').split('=');
    return [k, v === undefined ? true : v];
}));
const TODAY = new RealDate();
const ymd = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const REAL_TODAY = ymd(TODAY);
const FROM = args.from || '2026-11-15';
const TO = args.to || REAL_TODAY;
const SEED = Number(args.seed || 7);
const DRY = args.dry === true;

if (process.env.NODE_ENV === 'production') {
    console.error('test-input: refusing to run with NODE_ENV=production');
    process.exit(1);
}
require('dotenv').config();

// ── deterministic randomness ────────────────────────────────────────────────
let seed = SEED;
const rand = () => {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    return seed / 2147483648;
};
const chance = (p) => rand() < p;
const between = (a, b) => a + Math.floor(rand() * (b - a + 1));
const pick = (list) => list[Math.floor(rand() * list.length)];
const roundTo = (n, step) => Math.round(n / step) * step;
const weighted = (items, w) => {
    const total = items.reduce((s, i) => s + w(i), 0);
    let r = rand() * total;
    for (const item of items) {
        r -= w(item);
        if (r <= 0) return item;
    }
    return items[items.length - 1];
};
// Index of the chosen option, for tables like [[hour, weight], ...].
const pickIndex = (items, w) => {
    const total = items.reduce((s, i) => s + w(i), 0);
    let r = rand() * total;
    for (let i = 0; i < items.length; i += 1) {
        r -= w(items[i]);
        if (r <= 0) return i;
    }
    return items.length - 1;
};

// ── dates ───────────────────────────────────────────────────────────────────
const parseDay = (s) => {
    const [y, m, d] = s.split('-').map(Number);
    return new RealDate(y, m - 1, d);
};
const addDays = (s, n) => {
    const d = parseDay(s);
    d.setDate(d.getDate() + n);
    return ymd(d);
};
const dow = (s) => parseDay(s).getDay(); // 0 = Sunday
const dayNum = (s) => Number(s.slice(8));
const monthOf = (s) => s.slice(0, 7);
const lastDayOfMonth = (s) => {
    const d = parseDay(s);
    return ymd(new RealDate(d.getFullYear(), d.getMonth() + 1, 0));
};
const prevMonth = (ym) => monthOf(addDays(`${ym}-01`, -1));
const MONTHS = ['Januari', 'Februari', 'Maret', 'April', 'Mei', 'Juni', 'Juli', 'Agustus', 'September', 'Oktober', 'November', 'Desember'];
const monthName = (ym) => `${MONTHS[Number(ym.slice(5, 7)) - 1]} ${ym.slice(0, 4)}`;

// ── simulated clock ─────────────────────────────────────────────────────────
let simNow = RealDate.now();
class SimDate extends RealDate {
    constructor(...a) {
        if (a.length === 0) super(simNow);
        else super(...a);
    }
    static now() {
        return simNow;
    }
}
const setClock = (t) => {
    simNow = Math.max(t, simNow + 1);
};
const at = (day, h, m = 0, s = 0) => {
    const d = parseDay(day);
    d.setHours(h, m, s, between(0, 999));
    return d.getTime();
};

// ── shop ────────────────────────────────────────────────────────────────────
// Branch weights follow the size of each branch; busy weekend/rent multipliers keep the shape
// of a real week.
const BRANCHES = [
    { code: 'BR01', weight: 1.2, kasir: 'kasir1', admin: 'admin1', dayOff: 1, rent: 6_000_000 },
    { code: 'BR02', weight: 1.0, kasir: 'kasir2', admin: 'admin2', dayOff: 2, rent: 5_000_000 },
    { code: 'BR03', weight: 0.78, kasir: 'kasir3', admin: 'admin3', dayOff: 3, rent: 4_000_000 },
];
const BASE_TX = 20;
const TYPE_P = { phone: 0.1, acc: 0.52, digital: 0.3, service: 0.08 };
const typeProbs = (day) => {
    const p = { ...TYPE_P };
    const md = day.slice(5);
    if (md >= '12-10' && md <= '12-14') p.phone *= 1.3;
    if (md >= '12-20') p.acc *= 1.15;
    if (md === '11-11' || md === '12-12') p.acc *= 1.3;
    const total = Object.values(p).reduce((s, x) => s + x, 0);
    for (const k of Object.keys(p)) p[k] /= total;
    return p;
};
const dayMult = (day) => {
    let m = [1.2, 0.9, 0.95, 0.95, 1.0, 1.05, 1.3][dow(day)];
    const d = dayNum(day);
    if (d === 1) m *= 1.15;
    if (d >= 25) m *= 1.08;
    return m;
};
const PAYMENT_MIX = {
    phone: [['cash', 32], ['qris', 20], ['card', 30], ['transfer', 15], ['ewallet', 3]],
    acc: [['cash', 58], ['qris', 36], ['ewallet', 6]],
    digital: [['cash', 72], ['qris', 28]],
    service: [['cash', 60], ['qris', 35], ['transfer', 5]],
};
const ACC_LINES = [[1, 0.65], [2, 0.27], [3, 0.08]];
const DEVICES = ['Samsung A12', 'Samsung A05', 'Redmi 9A', 'Redmi 10C', 'Redmi Note 11', 'OPPO A5s', 'OPPO A16',
    'vivo Y12', 'realme C11', 'Infinix Hot 30', 'iPhone 7', 'iPhone XR'];
const FIRST_NAMES = ['Andi', 'Budi', 'Citra', 'Dewi', 'Eka', 'Fajar', 'Gita', 'Hendra', 'Indah', 'Joko', 'Kartika', 'Lukman',
    'Maya', 'Nur', 'Oki', 'Putri', 'Rizky', 'Sari', 'Taufik', 'Vina', 'Wahyu', 'Yusuf', 'Zahra', 'Ahmad', 'Ayu', 'Bayu', 'Dian',
    'Fitri', 'Hasan', 'Ilham', 'Lina', 'Mega', 'Nanda', 'Rahmat', 'Rina', 'Siti', 'Teguh', 'Wulan', 'Yani'];
const LAST_NAMES = ['Saputra', 'Wijaya', 'Santoso', 'Pratama', 'Hidayat', 'Nugroho', 'Kusuma', 'Rahman', 'Setiawan', 'Siregar',
    'Daeng', 'Mappa', 'Syamsuddin', 'Rasyid', 'Halim', 'Gunawan', 'Wibowo', 'Putra', 'Utami', 'Firmansyah', 'Kurniawan',
    'Hakim', 'Amir', 'Basri', 'Tahir', 'Latif', 'Salim', 'Anwar', 'Arsyad', 'Jufri', 'Nasir'];
const SUPPLIERS = [
    { key: 'SSD', name: 'PT Sinar Seluler Distribusi', terms: 14 },
    { key: 'MGN', name: 'PT Mega Gadget Nusantara', terms: 14 },
    { key: 'PAM', name: 'CV Prima Aksesori Makassar', terms: 7 },
    { key: 'MDK', name: 'CV Mitra Digital Komunika', terms: 7 },
];

// ── run state ───────────────────────────────────────────────────────────────
let pool;
let jwt;
let BASE_URL;
const USERS = {};
const LOC = {};
const PM = {};
const VARIANTS = [];
const SUPPLIER_ID = {};
const STOCK = {};
const SHIFT = {};
const CUSTOMERS = [];
const usedPhones = new Set();
const stats = { requests: 0, sales: 0, revenue: 0, lost: 0, returns: 0, voids: 0, receipts: 0, transfers: 0, expenses: 0, journals: 0, opnames: 0, failures: 0, errors: new Map() };
const month = { sales: 0, revenue: 0, failures: 0 };
let EVENTS = [];
let FUTURE = new Map();

const q = async (sql, params = []) => (await pool.execute(sql, params))[0];

const recordError = (label, error) => {
    stats.failures += 1;
    month.failures += 1;
    const key = `${label}: ${String(error.message).replace(/[0-9a-f]{8}-[0-9a-f-]{27}/g, '…').slice(0, 220)}`;
    stats.errors.set(key, (stats.errors.get(key) || 0) + 1);
    if (process.env.VERBOSE) console.error(`  ! ${new RealDate(simNow).toISOString()} ${key}`);
};

const api = async (user, method, url, body) => {
    if (DRY) {
        stats.requests += 1;
        return {};
    }
    const token = jwt.sign({ userId: USERS[user] }, process.env.JWT_SECRET, { expiresIn: '1d' });
    const res = await fetch(`${BASE_URL}/api${url}`, {
        method,
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
        body: body === undefined ? undefined : JSON.stringify(body),
    });
    stats.requests += 1;
    const text = await res.text();
    let data = null;
    try {
        data = text ? JSON.parse(text) : null;
    } catch {
        data = { error: text.slice(0, 200) };
    }
    if (!res.ok) {
        const error = new Error(`${method} ${url.split('?')[0]} (${user}) ${res.status}: ${data?.error || text.slice(0, 200)}`);
        error.status = res.status;
        throw error;
    }
    return data;
};

const schedule = (t, label, fn) => EVENTS.push({ t, label, fn });
const later = (day, fn) => {
    if (day > TO) return;
    if (!FUTURE.has(day)) FUTURE.set(day, []);
    FUTURE.get(day).push(fn);
};

// ── catalog helpers ─────────────────────────────────────────────────────────
const onHand = (locId, v) => (v.serialized ? (STOCK[locId].units.get(v.id) || []).length : STOCK[locId].qty.get(v.id) || 0);
const takeStock = (locId, v, qty, unitId) => {
    if (v.serialized) {
        const list = STOCK[locId].units.get(v.id) || [];
        STOCK[locId].units.set(v.id, list.filter((id) => id !== unitId));
    } else {
        STOCK[locId].qty.set(v.id, (STOCK[locId].qty.get(v.id) || 0) - qty);
    }
};
const putStock = (locId, v, qty, unitIds = []) => {
    if (v.serialized) STOCK[locId].units.set(v.id, [...(STOCK[locId].units.get(v.id) || []), ...unitIds]);
    else STOCK[locId].qty.set(v.id, (STOCK[locId].qty.get(v.id) || 0) + qty);
};
const reloadStock = async (locId) => {
    const qty = new Map();
    for (const r of await q('SELECT variant_id, qty FROM stock_levels WHERE location_id = ?', [locId])) qty.set(r.variant_id, Number(r.qty));
    const units = new Map();
    for (const r of await q("SELECT id, variant_id FROM product_units WHERE location_id = ? AND status = 'in_stock' ORDER BY created_at, id", [locId])) {
        if (!units.has(r.variant_id)) units.set(r.variant_id, []);
        units.get(r.variant_id).push(r.id);
    }
    STOCK[locId] = { qty, units };
};
const reloadSellable = async () => {
    const rows = await q(`SELECT v.id, v.sku, v.name AS vname, v.base_price, v.cost_price, p.name AS product, p.kind,
            p.is_serialized, c.name AS cat
        FROM product_variants v JOIN products p ON p.id = v.product_id
        LEFT JOIN categories c ON c.id = p.category_id
        WHERE v.is_active = 1 AND v.deleted_at IS NULL AND p.deleted_at IS NULL`);
    const CAT_KEY = { Handphone: 'phone', Aksesoris: 'acc', 'Pulsa & Digital': 'digital', 'Jasa Servis': 'service' };
    VARIANTS.length = 0;
    for (const r of rows) {
        VARIANTS.push({
            id: r.id, key: r.sku, cat: CAT_KEY[r.cat] || null, kind: r.kind, serialized: !!r.is_serialized,
            price: Number(r.base_price), cost: r.cost_price === null ? null : Number(r.cost_price),
            label: r.vname ? `${r.product} ${r.vname}` : r.product,
        });
    }
};
const ofCat = (cat) => VARIANTS.filter((v) => v.cat === cat);
const weightOf = (v) => (v.cat === 'phone' ? 1.5 : v.cat === 'acc' ? 4 : v.cat === 'digital' ? 8 : 2);

// ── serials ─────────────────────────────────────────────────────────────────
let imeiSeq = 0;
const luhn = (digits) => {
    let sum = 0;
    for (let i = 0; i < digits.length; i += 1) {
        let x = Number(digits[i]);
        if (i % 2 === 1) {
            x *= 2;
            if (x > 9) x -= 9;
        }
        sum += x;
    }
    return String((10 - (sum % 10)) % 10);
};
const tacOf = (v) => `3588${String(v.id % 100).padStart(2, '0')}`; // 6-digit TAC
const newUnit = (v) => {
    const serial = String(900000 + imeiSeq).padStart(8, '0'); // 8-digit serial: 14 digits total
    imeiSeq += 2;
    const a = `${tacOf(v)}${serial}`;
    const b = `${tacOf(v)}${String(Number(serial) + 1).padStart(8, '0')}`;
    return { imei1: a + luhn(a), imei2: b + luhn(b) };
};
const newCustomer = () => {
    let phone;
    do phone = `0800${between(10_000_000, 99_999_999)}`; while (usedPhones.has(phone));
    usedPhones.add(phone);
    return { name: `${pick(FIRST_NAMES)} ${pick(LAST_NAMES)}`, phone };
};

// ── accounting helpers ──────────────────────────────────────────────────────
const balanceOf = async (code, locId, { to } = {}) => {
    const params = [code];
    let where = '';
    if (locId === null) where += ' AND jl.location_id IS NULL';
    else if (locId !== undefined) {
        where += ' AND jl.location_id = ?';
        params.push(locId);
    }
    if (to) {
        where += ' AND e.entry_date <= ?';
        params.push(to);
    }
    const [row] = await q(
        `SELECT COALESCE(SUM(jl.debit - jl.credit), 0) AS b FROM journal_lines jl
         JOIN accounts a ON a.id = jl.account_id JOIN journal_entries e ON e.id = jl.entry_id
         WHERE a.code = ?${where}`, params
    );
    return Math.round(Number(row.b));
};
const journal = async (user, locId, memo, lines) => {
    stats.journals += 1;
    return api(user, 'POST', '/accounting/journals', {
        location_id: locId,
        memo,
        lines: lines.filter((l) => (l.debit || 0) > 0 || (l.credit || 0) > 0),
    });
};
const expense = async (user, { location = null, code, amount, paidFrom = 'bank', payee, note }) => {
    stats.expenses += 1;
    return api(user, 'POST', '/expenses', { location_id: location, account_code: code, amount, paid_from: paidFrom, payee, note });
};
const step = async (label, fn) => {
    try {
        await fn();
    } catch (error) {
        recordError(label, error);
    }
};

// ── shifts ──────────────────────────────────────────────────────────────────
const shiftUser = (b, day) => (dow(day) === b.dayOff ? b.admin : b.kasir);
const openShift = async (b, day) => {
    const user = shiftUser(b, day);
    try {
        const { session } = await api(user, 'POST', '/cash-sessions', { location_id: LOC[b.code], opening_cash: 500_000 });
        SHIFT[b.code] = { id: session.id, user };
    } catch (error) {
        if (error.status !== 409) throw error;
        // Someone else's drawer is still open here: sell on that instead of giving up the day.
        const { sessions } = await api(b.admin, 'GET', `/cash-sessions?location_id=${LOC[b.code]}`);
        const open = sessions.find((s) => s.status === 'open');
        if (open) SHIFT[b.code] = { id: open.id, user: b.admin };
        else throw error;
    }
};
const CASH_DIFFS = [[-50_000, 1], [-20_000, 2], [-10_000, 3], [-5_000, 4], [-2_000, 4], [1_000, 2], [5_000, 2], [10_000, 1]];
const closeShift = async (b) => {
    const s = SHIFT[b.code];
    if (!s) return;
    const { session } = await api(s.user, 'GET', `/cash-sessions/${s.id}`);
    const expected = Number(session.summary.expected_cash);
    const diff = chance(0.92) ? 0 : CASH_DIFFS[pickIndex(CASH_DIFFS, (x) => x[1])][0];
    await api(s.user, 'POST', `/cash-sessions/${s.id}/close`, {
        counted_cash: Math.max(0, expected + diff),
        note: diff < 0 ? 'Kas kurang, sudah dihitung ulang' : diff > 0 ? 'Kas lebih' : null,
        immediate: true,
    });
    SHIFT[b.code] = null;
};

// ── sales ───────────────────────────────────────────────────────────────────
const tender = (amount) => {
    if (chance(0.3)) return amount;
    const options = [...new Set([5_000, 10_000, 20_000, 50_000, 100_000].map((n) => Math.ceil(amount / n) * n))].filter((x) => x - amount < 100_000);
    return options.length ? pick(options) : amount;
};
const reference = (type) => {
    if (type === 'ewallet') return `${pick(['DANA', 'OVO', 'GOPAY', 'SHOPEEPAY'])}-${between(10_000_000, 99_999_999)}`;
    if (type === 'card') return `EDC-${between(100_000, 999_999)}`;
    return `TRF-${between(10_000_000, 99_999_999)}`;
};

const buildCart = (b, type) => {
    const loc = LOC[b.code];
    const lines = [];
    const inStock = (v, qty = 1) => onHand(loc, v) - lines.filter((l) => l.v === v).reduce((s, l) => s + l.qty, 0) >= qty;
    const add = (v, qty = 1, extra = {}) => {
        const line = { v, qty, unitPrice: v.price, ...extra };
        if (v.cat === 'digital') {
            lines.push(line);
            return;
        }
        if (v.serialized) {
            const used = new Set(lines.filter((l) => l.unitId).map((l) => l.unitId));
            const unit = (STOCK[loc].units.get(v.id) || []).find((id) => !used.has(id));
            if (!unit) return;
            line.unitId = unit;
        }
        lines.push(line);
    };
    // Digital (pulsa, data, token) has no stock_levels row: it is sold against the pulsa deposit
    // and its cost_price is booked from there, so it never needs a stock check.
    const sellable = (v, qty = 1) => (v.cat === 'digital' ? true : inStock(v, qty));

    if (type === 'phone') {
        const phones = ofCat('phone').filter((v) => (STOCK[loc].units.get(v.id) || []).length > 0);
        if (!phones.length) return null;
        const v = weighted(phones, weightOf);
        add(v, 1);
        // Accessories ride along on a phone sale.
        for (const v2 of ofCat('acc')) {
            if (sellable(v2) && chance(v2.price < 60_000 ? 0.14 : 0.05)) add(v2, 1);
        }
    } else if (type === 'acc') {
        const n = [[1, 0.65], [2, 0.27], [3, 0.08]][pickIndex(ACC_LINES, (x) => x[1])][0];
        for (let i = 0; i < n; i += 1) {
            const v = weighted(ofCat('acc'), weightOf);
            const wanted = v.price < 60_000 ? between(1, 2) : 1;
            if (sellable(v, wanted)) add(v, wanted);
        }
    } else if (type === 'digital') {
        const v = weighted(ofCat('digital'), weightOf);
        if (sellable(v)) add(v, 1);
        if (chance(0.1)) {
            const v2 = weighted(ofCat('digital').filter((x) => x.label.includes('Paket Data')), weightOf);
            if (sellable(v2)) add(v2, 1);
        }
    } else {
        const v = weighted(ofCat('service'), weightOf);
        add(v, 1, { unitPrice: roundTo(between(v.price * 0.7, v.price * 1.9), 5_000), description: pick(DEVICES) });
    }
    return lines.length ? lines : null;
};

const activeVoucher = (day) => (day >= '2026-12-20' && day <= '2026-12-31' ? { code: 'AKHIRTAHUN10', target: 'acc', type: 'percent', value: 10 } : null);

const doSale = async (b, day) => {
    const shift = SHIFT[b.code];
    if (!shift) return;
    const p = typeProbs(day);
    const type = Object.keys(p)[pickIndex(Object.keys(p), (k) => p[k])];
    const lines = buildCart(b, type);
    if (!lines) {
        stats.lost += 1;
        return;
    }
    let customer = null;
    const wants = type === 'phone' ? 1 : type === 'service' ? 0.4 : 0.04;
    if (chance(wants)) {
        const returning = CUSTOMERS.length > 20 && chance(type === 'phone' ? 0.15 : 0.5);
        customer = returning ? pick(CUSTOMERS) : newCustomer();
    }

    const cents = (n) => Math.round(n * 100);
    const gross = lines.reduce((s, l) => s + cents(l.unitPrice * l.qty), 0);
    let voucher = null;
    let voucherCents = 0;
    const v = activeVoucher(day);
    if (v) {
        const eligible = lines.filter((l) => l.v.cat === v.target).reduce((s, l) => s + cents(l.unitPrice * l.qty), 0);
        if (eligible > 0 && chance(0.4)) {
            voucher = v;
            voucherCents = Math.min(cents(v.value), Math.round(eligible * 0.1));
        }
    }
    const manual = shift.user === b.admin && type === 'phone' && chance(0.25) ? pick([25_000, 50_000]) : 0;
    const manualCents = Math.min(cents(manual), gross - voucherCents);
    const total = (gross - voucherCents - manualCents) / 100;

    const method = PAYMENT_MIX[type][pickIndex(PAYMENT_MIX[type], (x) => x[1])][0];
    let payments;
    if (type === 'phone' && method === 'card' && chance(0.2) && total > 1_000_000) {
        const cash = pick([500_000, 1_000_000]);
        payments = [{ payment_method_id: PM.cash, amount: cash }, { payment_method_id: PM.card, amount: Math.round((total - cash) * 100) / 100, reference: reference('card') }];
    } else if (method === 'cash') {
        payments = [{ payment_method_id: PM.cash, amount: tender(total) }];
    } else {
        payments = [{ payment_method_id: PM[method], amount: total, ...(['ewallet', 'card', 'transfer'].includes(method) ? { reference: reference(method) } : {}) }];
    }

    const body = {
        id: crypto.randomUUID(),
        location_id: LOC[b.code],
        cash_session_id: shift.id,
        occurred_at: new RealDate(simNow).toISOString(),
        lines: lines.map((l) => {
            if (l.v.serialized) return { variant_id: l.v.id, unit_ids: [l.unitId] };
            if (l.v.cat === 'service') return { variant_id: l.v.id, qty: 1, unit_price: l.unitPrice, description: l.description };
            return { variant_id: l.v.id, qty: l.qty };
        }),
        payments,
        ...(voucher ? { voucher_code: voucher.code } : {}),
        ...(manualCents ? { discount: manualCents / 100 } : {}),
        ...(customer ? (customer.id ? { customer_id: customer.id } : { customer: { name: customer.name, phone: customer.phone } }) : {}),
    };

    let sale;
    try {
        sale = (await api(shift.user, 'POST', '/sales', body)).sale;
    } catch (error) {
        recordError(`sale ${type}`, error);
        if (error.status === 409 || error.status === 400) await reloadStock(LOC[b.code]);
        return;
    }
    for (const l of lines) takeStock(LOC[b.code], l.v, l.qty, l.unitId);
    stats.sales += 1;
    month.sales += 1;
    stats.revenue += Number(sale.grand_total);
    month.revenue += Number(sale.grand_total);
    if (customer && !customer.id && sale.customer_id) {
        customer.id = sale.customer_id;
        CUSTOMERS.push(customer);
    }

    // A few come back, and now and then the wrong item is rung up and voided. The lines are not in
    // the create response, so ask for the sale before planning a return.
    const wantsReturn = (type === 'acc' && chance(0.012)) || (type === 'phone' && chance(0.004)) ||
        (type === 'digital' && chance(0.004));
    if (wantsReturn) {
        let full = null;
        try {
            full = (await api(shift.user, 'GET', `/sales/${sale.id}`)).sale;
        } catch (error) {
            recordError('load sale', error);
        }
        const lines2 = full?.lines || [];
        const line = type === 'phone' ? lines2.find((l) => l.unit_id) : lines2[0];
        if (line) {
            const restock = type === 'acc' ? chance(0.5) : type === 'digital';
            const reason = type === 'phone' ? 'HP mati total / cacat pabrik (DOA)'
                : type === 'digital' ? 'Pulsa gagal masuk' : restock ? 'Tidak cocok dengan HP' : 'Barang cacat';
            const paidCash = body.payments.some((x) => x.payment_method_id === PM.cash);
            scheduleReturn(b, day, type === 'phone' ? between(0, 3) : type === 'digital' ? 0 : between(0, 6), sale, line, restock, reason, paidCash);
        }
    } else if (type !== 'phone' && chance(0.0025)) {
        schedule(simNow + between(2, 15) * 60_000, 'void', async () => {
            await api(b.admin, 'POST', `/sales/${sale.id}/void`, { reason: 'Salah input barang' });
            stats.voids += 1;
            await reloadStock(LOC[b.code]);
        });
    }
};

const drawerCovers = async (shift, amount) => {
    const { session } = await api(shift.user, 'GET', `/cash-sessions/${shift.id}`);
    return Number(session.summary.expected_cash) >= amount + 50_000;
};
const sendReturn = async (b, user, sale, line, restock, reason, cash, shift) => {
    await api(user, 'POST', `/sales/${sale.id}/returns`, {
        lines: [{ sale_line_id: line.id, qty: 1, restock }],
        refund_method_id: cash ? PM.cash : PM.transfer,
        ...(cash ? { cash_session_id: shift.id } : {}),
        reason,
    });
    stats.returns += 1;
    if (restock && line.line_type === 'goods') await reloadStock(LOC[b.code]);
};
const scheduleReturn = (b, day, afterDays, sale, line, restock, reason, paidCash) => {
    const refund = Number(line.line_total) / Number(line.qty);
    const run = (d) => {
        if (d > TO) return;
        schedule(at(d, between(10, 19), between(0, 59)), 'return', async () => {
            const shift = SHIFT[b.code];
            if (!shift) return later(addDays(d, 1), run);
            const cash = (paidCash || chance(0.5)) && (await drawerCovers(shift, refund));
            await sendReturn(b, shift.user, sale, line, restock, reason, cash, shift)
                .catch((error) => recordError('return', error));
        });
    };
    if (afterDays === 0) {
        schedule(simNow + between(20, 120) * 60_000, 'return', async () => {
            const shift = SHIFT[b.code];
            if (!shift) return later(addDays(day, 1), run);
            const cash = await drawerCovers(shift, refund);
            await sendReturn(b, shift.user, sale, line, restock, reason, cash, shift).catch((error) => recordError('return', error));
        });
    } else {
        later(addDays(day, afterDays), run);
    }
};

// ── warehouse ───────────────────────────────────────────────────────────────
// What the warehouse tries to keep on its shelves. Branches hold their own stock; these targets
// are about the warehouse only, so a Monday delivery covers the week of transfers ahead.
const WH_TARGET = { phone: 10, acc: 30 };
const BRANCH_TARGET = { phone: 4, acc: 6 };

const warehouseReceipts = async (day) => {
    const phones = dow(day) === 1;
    const accessories = dayNum(day) === 1 || dayNum(day) === 16;
    if (!phones && !accessories) return;
    const orders = new Map();
    for (const v of VARIANTS) {
        if (!((phones && v.cat === 'phone') || (accessories && v.cat === 'acc'))) continue;
        const need = WH_TARGET[v.cat] - onHand(LOC.WH, v);
        if (need <= 0) continue;
        const packSize = v.cat === 'phone' ? 2 : v.price < 50_000 ? 10 : v.price < 150_000 ? 5 : 2;
        const qty = Math.ceil(need / packSize) * packSize;
        const supplier = SUPPLIERS.find((s) => s.key === (v.cat === 'phone' ? (chance(0.5) ? 'SSD' : 'MGN') : 'PAM'));
        if (!supplier) continue;
        if (!orders.has(supplier.key)) orders.set(supplier.key, { supplier, items: [] });
        orders.get(supplier.key).items.push({ v, qty });
    }
    for (const { supplier, items } of orders.values()) {
        const received = dayNum(day) !== 1 && chance(0.15) ? addDays(day, -1) : day;
        await step('goods receipt', async () => {
            const { receipt } = await api('gudang', 'POST', '/purchasing/receipts', {
                location_id: LOC.WH,
                supplier_id: SUPPLIER_ID[supplier.key],
                received_date: received,
                invoice_no: `INV/${supplier.key}/${received.replace(/-/g, '')}/${between(100, 999)}`,
                invoice_date: received,
                due_date: addDays(received, supplier.terms),
                items: items.map(({ v, qty }) => ({
                    variant_id: v.id,
                    qty,
                    unit_cost: v.cost || (v.price < 60_000 ? roundTo(v.price * 0.5, 500) : roundTo(v.price * 0.63, 1_000)),
                    tax_rate: 11,
                    ...(v.serialized ? { units: Array.from({ length: qty }, () => newUnit(v)) } : {}),
                })),
            });
            await api('gudang', 'POST', `/purchasing/receipts/${receipt.id}/post`);
            stats.receipts += 1;
            // Pay some straight away, some partly, and leave the rest on terms so the payables
            // report has something to age.
            const total = Number(receipt.grand_total);
            if (chance(0.55) && total > 0) {
                const amount = chance(0.7) ? total : roundTo(total * between(30, 70) / 100, 1_000);
                await api('gudang', 'POST', '/purchasing/payments', {
                    receipt_id: receipt.id, amount, method: 'transfer', paid_at: received, note: 'Transfer ke supplier',
                }).catch((error) => recordError('supplier payment', error));
            }
        });
    }
    // New IMEIs only exist in the database, so re-read the warehouse rather than guess their ids.
    await reloadStock(LOC.WH);
};

const sendTransfer = async (user, fromLoc, toLoc, items, note) => {
    const { transfer } = await api(user, 'POST', '/transfers', {
        from_location_id: fromLoc,
        to_location_id: toLoc,
        note,
        items: items.map(({ v, qty, unitIds }) => (v.serialized ? { variant_id: v.id, unit_ids: unitIds } : { variant_id: v.id, qty })),
    });
    await api(user, 'POST', `/transfers/${transfer.id}/send`, {});
    for (const { v, qty, unitIds } of items) {
        if (v.serialized) for (const id of unitIds) takeStock(fromLoc, v, 1, id);
        else takeStock(fromLoc, v, qty);
    }
    stats.transfers += 1;
    return transfer;
};
const receiveTransfer = async (user, transfer, items, body = {}) => {
    await api(user, 'POST', `/transfers/${transfer.id}/receive`, body);
    const short = new Map((body.items || []).map((i) => [i.item_id, i.qty_received]));
    for (const { v, qty, unitIds } of items) {
        const item = transfer.items.find((i) => i.variant_id === v.id);
        if (v.serialized) putStock(transfer.to_location_id, v, 0, unitIds);
        else putStock(transfer.to_location_id, v, short.has(item?.id) ? short.get(item.id) : qty);
    }
};

const warehouseTransfers = async (day) => {
    if (![1, 3, 5].includes(dow(day))) return;
    for (const b of BRANCHES) {
        const loc = LOC[b.code];
        const items = [];
        for (const v of VARIANTS) {
            if (!(v.cat === 'phone' || v.cat === 'acc')) continue;
            const need = BRANCH_TARGET[v.cat] - onHand(loc, v);
            if (need <= 0) continue;
            if (v.serialized) {
                const taken = items.filter((i) => i.v.serialized).reduce((s, i) => s + i.unitIds.length, 0);
                const unitIds = (STOCK[LOC.WH].units.get(v.id) || []).slice(0, need - taken);
                if (unitIds.length) items.push({ v, qty: unitIds.length, unitIds });
            } else {
                const available = onHand(LOC.WH, v);
                if (available > 0) items.push({ v, qty: Math.min(need, available) });
            }
        }
        if (!items.length) continue;
        await step('transfer', async () => {
            const transfer = await sendTransfer('gudang', LOC.WH, loc, items, `Restock ${b.code}`);
            const short = transfer.items && chance(0.05) ? transfer.items[0] : null;
            const body = short ? { items: [{ item_id: short.id, qty_received: Math.max(0, short.qty - 1), note: 'Kurang 1 saat bongkar' }] } : {};
            schedule(simNow + between(1, 3) * 3600_000, 'receive transfer', async () => {
                await receiveTransfer(b.admin, transfer, items, body).catch((error) => recordError('receive transfer', error));
            });
        });
    }
};
const branchTransfers = async (day) => {
    void day;
    // Accessories move between branches when one runs dry — a small share of the transfers.
    if (chance(0.08)) {
        const [a, b] = [pick(BRANCHES), pick(BRANCHES)];
        if (a.code === b.code) return;
        const v = pick(ofCat('acc'));
        const qty = Math.min(2, onHand(LOC[a.code], v));
        if (qty <= 0) return;
        await step('branch transfer', async () => {
            const transfer = await sendTransfer(a.admin, LOC[a.code], LOC[b.code], [{ v, qty }], `Pinjam ${v.label}`);
            await receiveTransfer(b.admin, transfer, [{ v, qty }]);
        });
    }
};

// ── stock opname (month end) ────────────────────────────────────────────────
const stockCount = async (day, code, user) => {
    const loc = LOC[code];
    await step('stock count', async () => {
        const { opname } = await api(user, 'POST', '/opnames', { location_id: loc, note: `Stok opname akhir bulan ${monthName(monthOf(day))}` });
        const counts = opname.items.filter((i) => !i.is_serialized).map((i) => {
            let counted = Number(i.system_qty);
            if (counted > 0 && chance(0.06)) counted -= chance(0.8) ? 1 : 2;
            else if (chance(0.015)) counted += 1;
            return { variant_id: i.variant_id, counted_qty: Math.max(0, counted), ...(counted !== Number(i.system_qty) ? { note: 'Selisih hitung' } : {}) };
        });
        if (counts.length) await api(user, 'PUT', `/opnames/${opname.id}/counts`, { counts });
        for (const item of opname.items.filter((i) => i.is_serialized)) {
            for (const unit of item.units) {
                await api(user, 'POST', `/opnames/${opname.id}/scan`, { identifier: unit.imei1 });
            }
        }
        await api(user, 'POST', `/opnames/${opname.id}/approve`, {});
        stats.opnames += 1;
        await reloadStock(loc);
    });
};

// ── accountant ──────────────────────────────────────────────────────────────
const depositsAndSettlements = async () => {
    for (const b of BRANCHES) {
        const loc = LOC[b.code];
        await step('cash deposit', async () => {
            const kas = await balanceOf('1-1100', loc);
            const deposit = Math.floor((kas - 2_500_000) / 100_000) * 100_000;
            if (deposit > 0) {
                await journal('akuntan', loc, `Setoran tunai ${b.code} ke bank`, [{ account_code: '1-1200', debit: deposit }, { account_code: '1-1100', credit: deposit }]);
            }
        });
        await step('settlement', async () => {
            const qris = await balanceOf('1-1300', loc);
            const card = await balanceOf('1-1310', loc);
            if (qris + card <= 0) return;
            const fee = Math.round(Math.max(0, qris) * 0.007) + Math.round(Math.max(0, card) * 0.015);
            await journal('akuntan', loc, `Pencairan QRIS / e-wallet & EDC ${b.code}`, [
                { account_code: '1-1200', debit: qris + card - fee },
                { account_code: '6-4000', debit: fee, memo: 'MDR QRIS 0,7% / EDC 1,5%' },
                { account_code: '1-1300', credit: qris },
                { account_code: '1-1310', credit: card },
            ]);
        });
    }
};

const pulsaTopUps = async () => {
    for (const b of BRANCHES) {
        await step('pulsa top-up', async () => {
            const balance = await balanceOf('1-1600', LOC[b.code]);
            if (balance < 1_500_000) {
                await api(b.admin, 'POST', '/pulsa-deposit/top-ups', { location_id: LOC[b.code], amount: 5_000_000, paid_from: 'bank', note: 'Transfer ke server pulsa' });
            }
        });
    }
};

const accountantMorning = async (day) => {
    const d = dayNum(day);
    const ym = monthOf(day);
    const lastYm = prevMonth(ym);
    const ymIsNew = d <= 6;
    if (ymIsNew) {
        for (const b of BRANCHES) await step('rent', () => expense('akuntan', { location: LOC[b.code], code: '6-1000', amount: b.rent, payee: `Pemilik ruko ${b.code}`, note: `Sewa ${monthName(ym)}` }));
        await step('warehouse rent', () => expense('akuntan', { location: LOC.WH, code: '6-1000', amount: 3_000_000, payee: 'Pemilik gudang', note: `Sewa ${monthName(ym)}` }));
    }
    if (d === 3) await step('ads', () => expense('akuntan', { code: '6-5000', amount: 1_500_000, payee: 'Iklan media sosial', note: monthName(ym) }));
    const places = [...BRANCHES.map((b) => ({ code: b.code, branch: b })), { code: 'WH' }];
    for (let i = 0; i < places.length; i += 1) {
        const p = places[i];
        if (d !== 5 + i) continue;
        const elec = roundTo(p.branch ? between(1_200_000, 1_700_000) : between(600_000, 800_000), 1_000);
        await step('utilities', async () => {
            await expense('akuntan', { location: LOC[p.code], code: '6-3000', amount: elec, payee: 'PLN', note: `Listrik ${monthName(lastYm)}` });
            if (p.branch) await expense('akuntan', { location: LOC[p.code], code: '6-3000', amount: roundTo(between(110_000, 190_000), 500), payee: 'PDAM', note: `Air ${monthName(lastYm)}` });
            await expense('akuntan', { location: LOC[p.code], code: '6-3000', amount: 385_000, payee: 'Internet', note: `Internet ${monthName(ym)}` });
        });
    }
    if (d === 25) {
        const payroll = [...BRANCHES.map((b) => [LOC[b.code], 8_400_000, b.code]), [LOC.WH, 3_800_000, 'WH'], [null, 5_500_000, 'kantor pusat']];
        for (const [location, amount, who] of payroll) {
            await step('salary', () => expense('akuntan', { location, code: '6-2000', amount, payee: `Karyawan ${who}`, note: `Gaji ${monthName(ym)}` }));
        }
    }
    if (day === lastDayOfMonth(day)) await step('bank fee', () => expense('akuntan', { code: '6-4000', amount: 25_000, payee: 'Bank', note: `Biaya administrasi rekening ${monthName(ym)}` }));
    if (dow(day) === 1) {
        await step('capital', async () => {
            if ((await balanceOf('1-1200')) < 100_000_000) {
                await journal('superadmin', null, 'Setoran modal pemilik', [
                    { account_code: '1-1200', debit: 150_000_000 }, { account_code: '3-1000', credit: 150_000_000 },
                ]);
            }
        });
    }
};

const eveningTasks = async (day) => {
    const d = dayNum(day);
    for (const b of BRANCHES) {
        const loc = LOC[b.code];
        if (d === 2 || d === 16) {
            await step('supplies', () => expense(b.admin, { location: loc, code: '6-6000', amount: roundTo(between(150_000, 400_000), 5_000), paidFrom: 'cash', payee: 'Toko grosir', note: 'Kantong plastik, kertas struk, alat tulis' }));
        }
        if (d === 10) {
            await step('security fee', () => expense(b.admin, { location: loc, code: '6-9000', amount: 100_000, paidFrom: 'cash', payee: 'Pengelola ruko', note: `Iuran keamanan & kebersihan ${monthName(monthOf(day))}` }));
        }
        if (['12-20', '12-24'].includes(day.slice(5)) && chance(0.7)) {
            await step('banner', () => expense(b.admin, { location: loc, code: '6-5000', amount: 350_000, paidFrom: 'cash', payee: 'Percetakan', note: 'Spanduk promo akhir tahun' }));
        }
        if (chance(1 / 25)) {
            const damaged = ofCat('acc').filter((v) => onHand(loc, v) > 2);
            if (damaged.length) {
                const v = pick(damaged);
                await step('write-off', async () => {
                    await api(b.admin, 'POST', '/stock/adjust', { location_id: loc, variant_id: v.id, qty_change: -1, note: 'Rusak / cacat, tidak bisa dijual' });
                    takeStock(loc, v, 1);
                });
            }
        }
    }
    if (day === lastDayOfMonth(day)) {
        for (const [code, user] of [...BRANCHES.map((b) => [b.code, b.admin]), ['WH', 'gudang']]) await stockCount(day, code, user);
    }
};

// ── one day ─────────────────────────────────────────────────────────────────
const branchDay = (b, day) => {
    const dayOff = dow(day) === b.dayOff;
    schedule(at(day, 9, between(0, 9)), 'open shift', () => openShift(b, day));
    const n = Math.round(BASE_TX * b.weight * dayMult(day) * (0.85 + rand() * 0.3) * (dayOff ? 0.9 : 1));
    const HOURS = [[9, 0.5], [10, 0.8], [11, 1.0], [12, 1.1], [13, 1.0], [14, 0.8], [15, 0.8], [16, 0.9], [17, 1.0], [18, 1.25], [19, 1.3], [20, 0.9]];
    for (let i = 0; i < n; i += 1) {
        const hour = HOURS[pickIndex(HOURS, (x) => x[1])][0];
        const minute = hour === 9 ? between(15, 59) : hour === 20 ? between(0, 55) : between(0, 59);
        schedule(at(day, hour, minute, between(0, 59)), 'sale', () => doSale(b, day));
    }
    schedule(at(day, 21, between(0, 14)), 'close shift', () => closeShift(b));
};

// Drawers left open before the range (a crashed tablet, a forgotten close) would block every new
// shift at that branch. They are closed here at their own last evening, with the expected amount.
const finalizeStaleShifts = async () => {
    const stale = await q(`SELECT cs.id, cs.location_id, cs.opened_by, u.username, DATE_FORMAT(cs.opened_at,'%Y-%m-%d') AS opened
        FROM cash_sessions cs JOIN users u ON u.id = cs.opened_by WHERE cs.status = 'open' AND cs.opened_at < ?`, [FROM]);
    for (const s of stale) {
        setClock(at(s.opened, 23, 30));
        await step('stale shift', async () => {
            const { session } = await api(s.username, 'GET', `/cash-sessions/${s.id}`);
            const expected = Number(session.summary.expected_cash);
            await api(s.username, 'POST', `/cash-sessions/${s.id}/close`, { counted_cash: expected, note: 'Ditutup otomatis saat penutupan hari', immediate: true });
            console.log(`  shift ${s.opened} ${s.username} ditutup (Rp ${Math.round(expected).toLocaleString('id-ID')})`);
        });
    }
};

const runDay = async (day) => {
    EVENTS = [];
    for (const loc of Object.values(LOC)) await reloadStock(loc);

    schedule(at(day, 6, 5), 'accountant', () => accountantMorning(day));
    schedule(at(day, 8, 0), 'warehouse receipts', () => warehouseReceipts(day));
    schedule(at(day, 8, 20), 'warehouse transfers', () => warehouseTransfers(day));
    if ([1, 4].includes(dow(day))) schedule(at(day, 8, 30), 'deposits', depositsAndSettlements);
    schedule(at(day, 8, 45), 'pulsa', pulsaTopUps);
    for (const b of BRANCHES) branchDay(b, day);
    schedule(at(day, 10, 0), 'branch transfers', () => branchTransfers(day));
    for (const fn of FUTURE.get(day) || []) fn(day);
    FUTURE.delete(day);
    schedule(at(day, 21, 30), 'evening', () => eveningTasks(day));

    while (EVENTS.length) {
        let index = 0;
        for (let i = 1; i < EVENTS.length; i += 1) if (EVENTS[i].t < EVENTS[index].t) index = i;
        const event = EVENTS.splice(index, 1)[0];
        setClock(event.t);
        try {
            await event.fn();
        } catch (error) {
            recordError(event.label, error);
        }
    }
};

// ── main ────────────────────────────────────────────────────────────────────
const main = async () => {
    const started = RealDate.now();
    if (!/^\d{4}-\d{2}-\d{2}$/.test(FROM) || !/^\d{4}-\d{2}-\d{2}$/.test(TO) || FROM > TO || TO > REAL_TODAY) {
        console.error('test-input: --from/--to must be YYYY-MM-DD, from <= to, to <= today');
        process.exit(1);
    }

    globalThis.Date = SimDate;
    simNow = at(addDays(FROM, -1), 22, 0);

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
            try {
                return await conn[method](...a);
            } finally {
                conn.release();
            }
        };
    }
    jwt = require('jsonwebtoken');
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
    const server = await new Promise((resolve) => {
        const s = app.listen(0, '127.0.0.1', () => resolve(s));
    });
    BASE_URL = `http://127.0.0.1:${server.address().port}`;

    for (const u of await q('SELECT id, username FROM users')) USERS[u.username] = u.id;
    for (const l of await q('SELECT id, code FROM locations')) LOC[l.code] = l.id;
    for (const m of await q('SELECT id, type FROM payment_methods WHERE is_active = 1 ORDER BY sort_order, id')) PM[m.type] = PM[m.type] || m.id;
    for (const s of await q('SELECT id, code FROM suppliers')) SUPPLIER_ID[s.code] = s.id;
    for (const need of ['superadmin', 'akuntan', 'gudang', ...BRANCHES.flatMap((b) => [b.admin, b.kasir])]) {
        if (!USERS[need]) {
            console.error(`test-input: user ${need} is missing; run npm run seed`);
            process.exit(1);
        }
    }
    await reloadSellable();
    if (!DRY) await finalizeStaleShifts();

    console.log(`test-input: ${FROM} → ${TO}, seed ${SEED}${DRY ? ' (dry run)' : ''}`);
    let monthStarted = RealDate.now();
    for (let day = FROM; day <= TO; day = addDays(day, 1)) {
        await runDay(day);
        if (day === lastDayOfMonth(day) || day === TO) {
            const secs = ((RealDate.now() - monthStarted) / 1000).toFixed(0);
            console.log(`  ${monthOf(day)}  ${String(month.sales).padStart(5)} penjualan  Rp ${Math.round(month.revenue).toLocaleString('id-ID').padStart(15)}  ${month.failures ? `${month.failures} gagal  ` : ''}(${secs}s)`);
            Object.assign(month, { sales: 0, revenue: 0, failures: 0 });
            monthStarted = RealDate.now();
        }
    }

    // Checks: the books balance company-wide and per location, and every day has sales.
    setClock(simNow + 60_000);
    const tb = await api('akuntan', 'GET', '/accounting/trial-balance');
    const bs = await api('akuntan', 'GET', `/accounting/balance-sheet?to=${TO}`);
    const perLocation = [];
    for (const [code, id] of Object.entries(LOC)) {
        const own = await api('akuntan', 'GET', `/accounting/balance-sheet?to=${TO}&location_id=${id}`);
        perLocation.push(`${code} ${own.totals?.difference === 0 ? 'seimbang' : `selisih ${own.totals?.difference}`}`);
    }
    const pl = await api('akuntan', 'GET', `/accounting/profit-loss?from=${FROM}&to=${TO}`);
    const rp = (n) => `Rp ${Math.round(n).toLocaleString('id-ID')}`;
    const days = await q(`SELECT DATE_FORMAT(occurred_at,'%Y-%m-%d') AS d, COUNT(*) AS n FROM sales
        WHERE occurred_at >= ? AND occurred_at < ? GROUP BY d ORDER BY d`, [FROM, addDays(TO, 1)]);
    const empty = [];
    for (let day = FROM; day <= TO; day = addDays(day, 1)) if (!days.some((r) => r.d === day)) empty.push(day);

    console.log('\ntest-input: selesai');
    console.log(`  ${stats.sales} penjualan, ${rp(stats.revenue)}; ${stats.lost} pembeli batal karena stok kosong`);
    console.log(`  ${stats.returns} retur, ${stats.voids} pembatalan, ${stats.receipts} penerimaan barang, ${stats.transfers} transfer, ${stats.opnames} opname`);
    console.log(`  ${stats.expenses} biaya, ${stats.journals} jurnal manual, ${stats.requests} request API`);
    console.log(`  hari tanpa penjualan: ${empty.length ? empty.join(' ') : 'tidak ada'}`);
    console.log(`  Laba bersih ${FROM} → ${TO}: ${rp(pl.totals?.net_profit || 0)}`);
    console.log(`  Neraca saldo: debit ${rp(tb.totals?.debit || 0)} = kredit ${rp(tb.totals?.credit || 0)}${tb.totals && tb.totals.debit === tb.totals.credit ? '' : '  (TIDAK SEIMBANG)'}`);
    console.log(`  Neraca ${TO}: aset ${rp(bs.totals?.assets || 0)}, selisih ${bs.totals?.difference}; per lokasi: ${perLocation.join(', ')}`);
    if (stats.failures) {
        console.log(`  ${stats.failures} langkah gagal:`);
        for (const [key, n] of [...stats.errors.entries()].sort((a, b) => b[1] - a[1]).slice(0, 20)) console.log(`    ${String(n).padStart(4)}× ${key}`);
    }
    console.log(`  (${((RealDate.now() - started) / 60000).toFixed(1)} menit)`);

    server.close();
    await pool.end();
};

main().catch((error) => {
    console.error(error);
    process.exit(1);
});