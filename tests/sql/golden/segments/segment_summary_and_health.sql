-- test: Company segment summary (sizes, shares, high value) and customer health match the fixture
-- 13 paying customers: 1/13 = 7.69%, 2/13 = 15.38%. Active (<= 30 days): customers 1, 3, 4, 9, 14.
-- Repeat (2+ paid): 1, 2, 3, 6, 14, so the repeat rate is 5/13 = 38.5%.
WITH expected (row_kind, item, customers, share_pct, high_value) AS (
    VALUES
        ('segment', 'Champions', 1, 7.69, 1),
        ('segment', 'Loyal', 1, 7.69, 1),
        ('segment', 'Returning', 2, 15.38, 0),
        ('segment', 'New', 2, 15.38, 0),
        ('segment', 'Needs second order', 2, 15.38, 0),
        ('segment', 'At risk', 1, 7.69, 1),
        ('segment', 'Hibernating', 2, 15.38, 0),
        ('segment', 'Lost', 2, 15.38, 0),
        -- health: paying customers, repeat rate, active customers
        ('health', 'All cities', 13, 38.5, 5)
),

actual AS (
    SELECT
        'segment' AS row_kind,
        segment AS item,
        customers::int AS customers,
        customers_share_pct AS share_pct,
        high_value_customers::int AS high_value
    FROM analytics.customer_segment_summary
    WHERE is_company_total
    UNION ALL
    SELECT
        'health',
        city,
        paying_customers::int,
        repeat_rate_pct,
        active_customers_30d::int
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
