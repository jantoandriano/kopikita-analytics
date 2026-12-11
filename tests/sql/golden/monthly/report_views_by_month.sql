-- test: The monthly report views match hand-computed values for M1 and M2 (status, products, customers, shares)
-- months_ago 2 = M1, 1 = M2. Worked out by hand from fixture.sql:
-- Orders created: M1 3 (2 paid, 1 cancelled), M2 7 (5 paid, 1 pending, 1 refunded; order 10 at
-- 00:30 WIB on day 1 belongs to M2). Not paid: 1/3 = 33.33%, 2/7 = 28.57%. Pending or cancelled:
-- 1/3 = 33.33%, 1/7 = 14.29%.
-- Paid item revenue M1: KOPI-SUSU 100,000, ARABICA 200,000 (order 3's KOPI-HITAM is cancelled).
-- M2: KOPI-SUSU 150,000 + 100,000, ARABICA 2 x 120,000, COLD-BREW 100,000, DRIP-BAG 60,000,
-- KOPI-HITAM 50,000 = 700,000 (pending DRIP-BAG and refunded COLD-BREW do not count).
-- Customers by month end: M1 customers 1 and 3 have paid (no second order yet); M2 adds 2 and 6,
-- and customers 1 and 3 place their second paid order. Every paying customer ordered within the
-- 30 days before that month's last day.
WITH expected (view_name, months_ago, row_key, val_1, val_2, val_3, val_4) AS (
    VALUES
        ('exec', 2, 'shares', '33.33', '33.33', NULL, NULL),
        ('exec', 1, 'shares', '28.57', '14.29', NULL, NULL),
        ('status', 2, 'paid', '2', '300000', '66.67', NULL),
        ('status', 2, 'cancelled', '1', '50000', '33.33', NULL),
        ('status', 1, 'paid', '5', '700000', '71.43', NULL),
        ('status', 1, 'pending', '1', '80000', '14.29', NULL),
        ('status', 1, 'refunded', '1', '60000', '14.29', NULL),
        -- product: units, revenue, change % vs the month before, share of product sales %
        ('product', 2, 'KOPI-SUSU-250', '1', '100000', NULL, '33.33'),
        ('product', 2, 'ARABICA-GAYO-500', '1', '200000', NULL, '66.67'),
        ('product', 1, 'KOPI-SUSU-250', '2', '250000', '150.0', '35.71'),
        ('product', 1, 'ARABICA-GAYO-500', '2', '240000', '20.0', '34.29'),
        ('product', 1, 'COLD-BREW-1L', '1', '100000', NULL, '14.29'),
        ('product', 1, 'DRIP-BAG-10', '1', '60000', NULL, '8.57'),
        ('product', 1, 'KOPI-HITAM-250', '1', '50000', NULL, '7.14'),
        -- customers: paying so far, repeat so far, repeat rate %, active (30d)
        ('customers', 2, 'company', '2', '0', '0.0', '2'),
        ('customers', 1, 'company', '4', '2', '50.0', '4')
),

actual AS (
    SELECT
        'exec' AS view_name,
        months_ago,
        'shares' AS row_key,
        not_paid_pct::text AS val_1,
        pending_or_cancelled_pct::text AS val_2,
        NULL AS val_3,
        NULL AS val_4
    FROM analytics.exec_kpis_monthly
    WHERE months_ago IN (1, 2)
    UNION ALL
    SELECT
        'status',
        months_ago,
        order_status,
        orders::text,
        value_idr::text,
        share_pct::text,
        NULL
    FROM analytics.order_status_monthly
    WHERE months_ago IN (1, 2)
    UNION ALL
    SELECT
        'product',
        months_ago,
        sku,
        units::text,
        revenue_idr::text,
        revenue_change_pct::text,
        revenue_share_pct::text
    FROM analytics.product_sales_monthly
    WHERE months_ago IN (1, 2)
    UNION ALL
    SELECT
        'customers',
        months_ago,
        'company',
        paying_customers_to_date::text,
        repeat_customers_to_date::text,
        repeat_rate_pct::text,
        active_customers_30d::text
    FROM analytics.customer_health_monthly
    WHERE months_ago IN (1, 2)
)

(SELECT
    'missing or different' AS problem,
    *
FROM expected
EXCEPT
SELECT
    'missing or different',
    *
FROM actual)
UNION ALL
(SELECT
    'unexpected',
    *
FROM actual
EXCEPT
SELECT
    'unexpected',
    *
FROM expected);
