-- test: customer_health_monthly as of today counts a paid order 30 days ago as active, 31 not
-- Customers with a paid order: 1 (today, 29 and 30 days ago), 2 (30 days ago), 3 (31 days ago) = 3.
-- Repeat: only customer 1 = 1, so 33.3%. Active (30d): customers 1 and 2 = 2, so 66.7%.
-- customer_health (as of today) must say the same.
WITH expected (view_name, paying_customers, repeat_customers, repeat_rate_pct, active_customers, active_share_pct) AS (
    VALUES
        ('customer_health_monthly', 3, 1, 33.3, 2, 66.7),
        ('customer_health', 3, 1, 33.3, 2, NULL)
),

actual AS (
    SELECT
        'customer_health_monthly' AS view_name,
        paying_customers_to_date AS paying_customers,
        repeat_customers_to_date AS repeat_customers,
        repeat_rate_pct,
        active_customers_30d AS active_customers,
        active_share_pct
    FROM analytics.customer_health_monthly
    WHERE months_ago = 0
    UNION ALL
    SELECT
        'customer_health',
        paying_customers,
        repeat_customers,
        repeat_rate_pct,
        active_customers_30d,
        NULL
    FROM analytics.customer_health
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
