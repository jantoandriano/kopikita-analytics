-- test: Executive KPIs per month and last month's company bridge match hand-computed values
-- M1: 300,000 from 2 orders by 2 customers (both new), 1 of 3 orders cancelled.
-- M2: 700,000 from 5 orders by 4 customers (2 new), 0 of 7 cancelled.
WITH m AS (
    SELECT date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date)::date AS this_month
),

expected AS (
    SELECT
        'kpi' AS row_kind,
        (m.this_month - interval '2 months')::date AS month_start,
        'All cities' AS item,
        300000::numeric AS v1,
        2::numeric AS v2,
        150000::numeric AS v3,
        2::numeric AS v4,
        2::numeric AS v5,
        33.33::numeric AS v6
    FROM m
    UNION ALL
    SELECT
        'kpi',
        (m.this_month - interval '1 month')::date,
        'All cities',
        700000,
        5,
        140000,
        4,
        2,
        0.00
    FROM m
    UNION ALL
    SELECT
        'bridge',
        (m.this_month - interval '1 month')::date,
        'Revenue ' || to_char(m.this_month - interval '2 months', 'Mon YYYY'),
        1,
        300000,
        0,
        0,
        0,
        0
    FROM m
    UNION ALL
    SELECT
        'bridge',
        (m.this_month - interval '1 month')::date,
        'Paying customers',
        2,
        327227,
        0,
        0,
        0,
        0
    FROM m
    UNION ALL
    SELECT
        'bridge',
        (m.this_month - interval '1 month')::date,
        'Orders per customer',
        3,
        105344,
        0,
        0,
        0,
        0
    FROM m
    UNION ALL
    SELECT
        'bridge',
        (m.this_month - interval '1 month')::date,
        'Average order value',
        4,
        -32571,
        0,
        0,
        0,
        0
    FROM m
),

actual AS (
    SELECT
        'kpi' AS row_kind,
        month_start,
        'All cities' AS item,
        revenue_idr AS v1,
        paid_orders AS v2,
        aov_idr AS v3,
        paying_customers AS v4,
        new_customers AS v5,
        cancellation_rate_pct AS v6
    FROM analytics.exec_kpis_monthly
    UNION ALL
    SELECT
        'bridge',
        month_start,
        step,
        step_order,
        amount_idr,
        0,
        0,
        0,
        0
    FROM analytics.revenue_bridge_monthly
    WHERE is_company_total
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
