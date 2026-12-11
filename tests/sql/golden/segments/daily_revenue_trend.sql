-- test: daily_revenue_trend fills days without sales and its 7-day average matches hand-computed values
-- Paid revenue by days ago (fixture.sql): 2: 30,000; 3: 50,000; 5: 200,000; 8: 30,000; 10: 100,000;
-- 60: 150,000 + 60,000 (two orders); 200: 80,000, the first sale. Cancelled and refunded orders
-- do not count. The average is over the 7 calendar days ending on the day:
--   today (0):  days 0-6  = 30,000 + 50,000 + 200,000            = 280,000 / 7 = 40,000
--   2 days ago: days 2-8  = 30,000 + 50,000 + 200,000 + 30,000   = 310,000 / 7 = 44,286
--   4 days ago: days 4-10 = 200,000 + 30,000 + 100,000           = 330,000 / 7 = 47,143
--   60 days ago: days 60-66 = 210,000                                     / 7 = 30,000
--   200 days ago is the first day of history, so its average is over that one day.
WITH expected (days_ago, paid_orders, revenue_idr, revenue_7d_avg_idr) AS (
    VALUES
        (0, 0, 0, 40000),
        (2, 1, 30000, 44286),
        (4, 0, 0, 47143),
        (60, 2, 210000, 30000),
        (200, 1, 80000, 80000)
),

actual AS (
    SELECT
        days_ago,
        paid_orders,
        revenue_idr,
        revenue_7d_avg_idr
    FROM analytics.daily_revenue_trend
    WHERE days_ago IN (0, 2, 4, 60, 200)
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
FROM expected)
UNION ALL
SELECT
    'history does not start at the first sale, or has gaps',
    count(*),
    min(days_ago),
    max(days_ago),
    NULL
FROM analytics.daily_revenue_trend
HAVING count(*) <> 201 OR min(days_ago) <> 0 OR max(days_ago) <> 200;
