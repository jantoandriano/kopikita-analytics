-- test: Each fixture customer lands in the segment, group and high-value flag the METRICS.md rules give
-- 13 paying customers: percent_rank >= 0.8 means rank 11-13 by lifetime revenue, i.e. the top 3.
WITH expected (
    customer_id, segment, segment_group, paid_orders, days_since_last_order, lifetime_revenue_idr, is_high_value
) AS (
    VALUES
        (1, 'Champions', 'Engaged', 3, 5, 600000, TRUE),
        (2, 'Loyal', 'Engaged', 3, 50, 450000, TRUE),
        (3, 'Returning', 'Engaged', 2, 10, 200000, FALSE),
        (4, 'New', 'New', 1, 3, 50000, FALSE),
        (5, 'Needs second order', 'Slipping', 1, 60, 60000, FALSE),
        (6, 'At risk', 'Slipping', 2, 120, 500000, TRUE),
        (7, 'Hibernating', 'Slipping', 1, 100, 70000, FALSE),
        (8, 'Lost', 'Lost', 1, 200, 80000, FALSE),
        (9, 'New', 'New', 1, 30, 40000, FALSE),
        (10, 'Needs second order', 'Slipping', 1, 31, 45000, FALSE),
        (11, 'Hibernating', 'Slipping', 1, 180, 55000, FALSE),
        (12, 'Lost', 'Lost', 1, 181, 65000, FALSE),
        (14, 'Returning', 'Engaged', 2, 2, 60000, FALSE)
),

actual AS (
    SELECT
        customer_id::int AS customer_id,
        segment,
        segment_group,
        paid_orders::int AS paid_orders,
        days_since_last_order,
        lifetime_revenue_idr::int AS lifetime_revenue_idr,
        is_high_value
    FROM analytics.customer_segments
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
