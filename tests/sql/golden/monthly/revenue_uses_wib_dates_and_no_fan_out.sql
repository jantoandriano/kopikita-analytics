-- test: Revenue groups by WIB date (00:30 WIB on day 1 counts in that month) and is not inflated by item lines
WITH m AS (
    SELECT (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '1 month')::date AS m2_start
),

checks AS (
    SELECT
        'day 1 of last month has the 00:30 WIB order' AS check_name,
        (
            SELECT d.revenue_idr FROM analytics.daily_sales AS d, m
            WHERE d.order_date_wib = m.m2_start
        ) AS actual,
        50000::numeric AS expected
    UNION ALL
    SELECT
        'last day of the month before has no sales',
        coalesce((
            SELECT d.revenue_idr FROM analytics.daily_sales AS d, m
            WHERE d.order_date_wib = m.m2_start - 1
        ), 0),
        0
    UNION ALL
    SELECT
        'last month revenue counts order 6 once despite two item lines',
        (
            SELECT sum(d.revenue_idr) FROM analytics.daily_sales AS d, m
            WHERE d.order_date_wib >= m.m2_start AND d.order_date_wib < (m.m2_start + interval '1 month')::date
        ),
        700000
    UNION ALL
    SELECT
        'units sold last month (paid only)',
        (
            SELECT sum(i.quantity) FROM analytics.order_items AS i, m
            WHERE
                i.is_paid
                AND i.order_date_wib >= m.m2_start
                AND i.order_date_wib < (m.m2_start + interval '1 month')::date
        ),
        7
)

SELECT *
FROM checks
WHERE actual IS DISTINCT FROM expected;
