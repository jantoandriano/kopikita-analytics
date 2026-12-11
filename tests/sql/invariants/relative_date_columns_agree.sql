-- test: days_ago, months_ago and first_paid_week_start agree with their dates in every view
-- Every date plus its days_ago must land on the same day (today), every month_start plus its
-- months_ago on the same month, and a week start is the Monday on or before the first paid order.
WITH day_anchors AS (
    SELECT order_date_wib + days_ago AS anchor
    FROM analytics.orders
    UNION
    SELECT order_date_wib + days_ago
    FROM analytics.order_items
    UNION
    SELECT order_date_wib + days_ago
    FROM analytics.daily_sales
    UNION
    SELECT order_date_wib + days_ago
    FROM analytics.daily_revenue_trend
    UNION
    SELECT first_paid_order_date_wib + days_since_first_order
    FROM analytics.customer_first_order
    WHERE first_paid_order_date_wib IS NOT NULL
),

month_anchors AS (
    SELECT (month_start + make_interval(months => months_ago))::date AS anchor
    FROM analytics.revenue_drivers_monthly
    UNION
    SELECT (month_start + make_interval(months => months_ago))::date
    FROM analytics.exec_kpis_monthly
)

SELECT
    'days_ago anchors on more than one day' AS problem,
    count(*)::text AS detail
FROM day_anchors
HAVING count(*) > 1
UNION ALL
SELECT
    'months_ago anchors on more than one month',
    count(*)::text
FROM month_anchors
HAVING count(*) > 1
UNION ALL
SELECT
    'is_last_complete_month is not months_ago = 1',
    month_start::text
FROM analytics.revenue_drivers_monthly
WHERE is_last_complete_month <> (months_ago = 1)
UNION ALL
SELECT
    'first_paid_week_start is not the Monday on or before the first paid order',
    customer_id::text
FROM analytics.customer_first_order
WHERE
    (first_paid_week_start IS NULL) <> (first_paid_order_date_wib IS NULL)
    OR extract(ISODOW FROM first_paid_week_start) <> 1
    OR first_paid_week_start > first_paid_order_date_wib
    OR first_paid_week_start <= first_paid_order_date_wib - 7;
