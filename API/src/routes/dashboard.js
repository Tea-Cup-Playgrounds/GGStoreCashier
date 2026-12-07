const express = require('express');
const pool = require('../db');
const { authenticateToken } = require('../middleware/auth');

const router = express.Router();
router.use(authenticateToken);

// Revenue counts what customers kept: sale total minus refunds, voided sales excluded.
const NET_REVENUE = 'COALESCE(SUM(s.grand_total - s.refunded_total), 0)';

// GET /api/dashboard?location_id=
// Stats + recent sales for the locations the user sells at or reads reports for (every location with
// reports.view_all), optionally narrowed to one of them. Response keys predate the sales model
// (recentTransactions, final_amount, ...) and are kept for the app's home screen.
router.get('/', async (req, res) => {
    try {
        let scope = req.access.can('reports.view_all')
            ? null
            : req.access.locationsForAny('reports.view_location', 'sales.create');
        const requested = parseInt(req.query.location_id, 10);
        if (requested > 0) {
            if (scope !== null && !scope.includes(requested)) {
                return res.status(403).json({ error: 'Akses tidak diizinkan' });
            }
            scope = [requested];
        }
        // IN (NULL) matches nothing, for users with no location in scope.
        const inScope = (column) => (scope === null ? '' : `AND ${column} IN (${scope.map(() => '?').join(', ') || 'NULL'})`);
        const branchClause = inScope('s.location_id');
        const branchParam = scope ?? [];
        const productBranchClause = inScope('soh.location_id');
        const productBranchParam = scope ?? [];

        // Stock rows (variant x branch) of active catalog items; see the stock_on_hand view.
        const stockFrom = `
            FROM stock_on_hand soh
            JOIN locations l ON l.id = soh.location_id AND l.type = 'branch'
            JOIN product_variants v ON v.id = soh.variant_id AND v.deleted_at IS NULL AND v.is_active = 1
            JOIN products p ON p.id = v.product_id AND p.deleted_at IS NULL AND p.is_active = 1`;

        const [todayRevenue] = await pool.execute(
            `SELECT ${NET_REVENUE} AS revenue, COUNT(*) AS count
             FROM sales s
             WHERE DATE(s.occurred_at) = CURDATE() AND s.status <> 'voided' ${branchClause}`,
            branchParam
        );

        const [monthlyStats] = await pool.execute(
            `SELECT COUNT(*) AS count, ${NET_REVENUE} AS revenue
             FROM sales s
             WHERE YEAR(s.occurred_at) = YEAR(CURDATE()) AND MONTH(s.occurred_at) = MONTH(CURDATE())
               AND s.status <> 'voided' ${branchClause}`,
            branchParam
        );

        const [lowStock] = await pool.execute(
            `SELECT COUNT(*) AS count
             ${stockFrom}
             WHERE soh.qty <= 5 AND soh.qty > 0
               ${productBranchClause}`,
            productBranchParam
        );

        const [outOfStock] = await pool.execute(
            `SELECT COUNT(*) AS count
             ${stockFrom}
             WHERE soh.qty <= 0
               ${productBranchClause}`,
            productBranchParam
        );

        const [recentTransactions] = await pool.execute(
            `SELECT s.id, s.number, s.grand_total - s.refunded_total AS final_amount,
                    CASE s.status WHEN 'voided' THEN 'voided' ELSE 'paid' END AS payment_status, s.status,
                    s.occurred_at AS created_at,
                    u.name AS user_name,
                    l.name AS branch_name,
                    (SELECT pm.name FROM sale_payments sp JOIN payment_methods pm ON pm.id = sp.payment_method_id
                     WHERE sp.sale_id = s.id ORDER BY sp.amount DESC LIMIT 1) AS payment_method,
                    (SELECT COALESCE(SUM(sl.qty), 0) FROM sale_lines sl WHERE sl.sale_id = s.id) AS item_count
             FROM sales s
             LEFT JOIN users u ON s.cashier_id = u.id
             LEFT JOIN locations l ON s.location_id = l.id
             WHERE 1=1 ${branchClause}
             ORDER BY s.occurred_at DESC
             LIMIT 10`,
            branchParam
        );

        // Stock summary for the locations where the user sees stock (warehouses included), for the
        // home screen of people who do not sell, e.g. warehouse staff. Not narrowed by location_id.
        let stock = null;
        if (req.access.can('stock.view')) {
            const stockScope = req.access.locationsFor('stock.view');
            const stockIn = (column) => (stockScope === null ? '' : `AND ${column} IN (${stockScope.map(() => '?').join(', ') || 'NULL'})`);
            const stockParam = stockScope ?? [];
            const [[levels]] = await pool.execute(
                `SELECT COALESCE(SUM(GREATEST(soh.qty, 0)), 0) AS units,
                        COALESCE(SUM(soh.qty > 0 AND soh.qty <= 5), 0) AS low,
                        COALESCE(SUM(soh.qty <= 0), 0) AS out_of_stock
                 FROM stock_on_hand soh
                 JOIN product_variants v ON v.id = soh.variant_id AND v.deleted_at IS NULL AND v.is_active = 1
                 JOIN products p ON p.id = v.product_id AND p.deleted_at IS NULL AND p.is_active = 1
                 WHERE 1=1 ${stockIn('soh.location_id')}`,
                stockParam
            );
            const [[incoming]] = await pool.execute(
                `SELECT COUNT(*) AS count FROM stock_transfers t
                 WHERE t.status IN ('sent', 'partially_received') ${stockIn('t.to_location_id')}`,
                stockParam
            );
            stock = {
                unitsOnHand: Number(levels.units),
                lowStockCount: Number(levels.low),
                outOfStockCount: Number(levels.out_of_stock),
                incomingTransfers: Number(incoming.count),
            };
        }

        res.json({
            stock,
            stats: {
                todayRevenue: parseFloat(todayRevenue[0].revenue),
                todayTransactions: parseInt(todayRevenue[0].count),
                monthlyTransactions: parseInt(monthlyStats[0].count),
                monthlyRevenue: parseFloat(monthlyStats[0].revenue),
                lowStockCount: parseInt(lowStock[0].count),
                outOfStockCount: parseInt(outOfStock[0].count),
            },
            recentTransactions: recentTransactions.map((t) => ({ ...t, item_count: Number(t.item_count) })),
        });

    } catch (error) {
        console.error('Dashboard error:', error);
        res.status(500).json({ error: 'Gagal mengambil data dashboard' });
    }
});

module.exports = router;
