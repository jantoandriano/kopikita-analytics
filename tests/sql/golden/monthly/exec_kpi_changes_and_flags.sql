-- test: KPI change columns vs the previous month and the last-complete-month flags match hand-computed values
-- M2 vs M1: revenue 700,000 vs 300,000 = +133.3%; orders 5 vs 2 = +150.0%; AOV 140,000 vs 150,000
-- = -6.7%; paying customers 4 vs 2 = +100.0%; new customers 2 vs 2 = 0.0%; cancellation rate 0.00%
-- vs 33.33% = -33.33 points. M1 is the first month: no previous month, so no change.
WITH expected (
    months_ago, revenue_change_pct, paid_orders_change_pct, aov_change_pct,
    paying_customers_change_pct, new_customers_change_pct, cancellation_rate_change_pts, is_last_complete_month
) AS (
    VALUES
        (1, 133.3, 150.0, -6.7, 100.0, 0.0, -33.33, TRUE),
        (2, NULL, NULL, NULL, NULL, NULL, NULL, FALSE)
),

actual AS (
    SELECT
        (
            extract(YEAR FROM age(date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date), month_start)) * 12
            + extract(MONTH FROM age(date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date), month_start))
        )::int AS months_ago,
        revenue_change_pct,
        paid_orders_change_pct,
        aov_change_pct,
        paying_customers_change_pct,
        new_customers_change_pct,
        cancellation_rate_change_pts,
        is_last_complete_month
    FROM analytics.exec_kpis_monthly
),

flags AS (
    SELECT
        'bridge rows flagged as last complete month' AS check_name,
        count(*) FILTER (WHERE is_last_complete_month) AS actual,
        -- 4 scopes in M2 (All cities, Jakarta, Bandung, Unknown) x 4 steps
        16 AS expected
    FROM analytics.revenue_bridge_monthly
)

(
    SELECT
        'missing or different' AS problem,
        e.*::text AS detail
    FROM expected AS e
    EXCEPT
    SELECT
        'missing or different',
        a.*::text
    FROM actual AS a
)
UNION ALL
(
    SELECT
        'unexpected',
        a.*::text
    FROM actual AS a
    EXCEPT
    SELECT
        'unexpected',
        e.*::text
    FROM expected AS e
)
UNION ALL
SELECT
    f.check_name,
    f.actual::text
FROM flags AS f
WHERE f.actual <> f.expected;
