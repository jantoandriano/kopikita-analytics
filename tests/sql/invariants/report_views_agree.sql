-- test: The monthly report views add up to their sources and agree with each other
-- Status counts, product sales and weekday revenue add up to the month; the current month's
-- customer health equals customer_health; the trend has every day; pace is current-month only.
WITH outcomes_by_month AS (
    SELECT
        date_trunc('month', order_date_wib)::date AS month_start,
        sum(orders_created) AS orders_created
    FROM analytics.order_outcomes_daily
    GROUP BY date_trunc('month', order_date_wib)::date
),

items_by_month AS (
    SELECT
        date_trunc('month', order_date_wib)::date AS month_start,
        sum(line_total_idr) AS revenue_idr
    FROM analytics.order_items
    WHERE is_paid
    GROUP BY date_trunc('month', order_date_wib)::date
),

sales_total AS (
    SELECT sum(revenue_idr) AS revenue_idr
    FROM analytics.daily_sales
),

first_weekday_month AS (
    SELECT min(month_start) AS month_start
    FROM analytics.weekday_sales_monthly
),

status_check AS (
    SELECT
        s.month_start,
        sum(s.orders) AS orders,
        sum(s.share_pct) AS share_total,
        max(o.orders_created) AS orders_created
    FROM analytics.order_status_monthly AS s
    LEFT JOIN outcomes_by_month AS o ON s.month_start = o.month_start
    GROUP BY s.month_start
),

product_check AS (
    SELECT
        p.month_start,
        sum(p.revenue_idr) AS revenue_idr,
        max(i.revenue_idr) AS items_revenue_idr
    FROM analytics.product_sales_monthly AS p
    LEFT JOIN items_by_month AS i ON p.month_start = i.month_start
    GROUP BY p.month_start
),

weekday_check AS (
    SELECT
        w.month_start,
        sum(w.revenue_idr) AS revenue_idr,
        sum(w.calendar_days) AS calendar_days,
        min(w.pct_above_weakest_day) AS min_pct_above,
        max(d.revenue_idr) AS month_revenue_idr,
        w.month_start = max(f.month_start) AS is_first_month,
        bool_and(w.is_complete_month) AS is_complete_month
    FROM analytics.weekday_sales_monthly AS w
    INNER JOIN analytics.revenue_drivers_monthly AS d
        ON w.month_start = d.month_start AND d.is_company_total
    CROSS JOIN first_weekday_month AS f
    GROUP BY w.month_start
)

SELECT
    'order_status_monthly does not add up to orders created' AS problem,
    month_start::text AS detail
FROM status_check
WHERE orders IS DISTINCT FROM orders_created OR abs(share_total - 100) > 0.05
UNION ALL
SELECT
    'product_sales_monthly revenue differs from paid item lines',
    month_start::text
FROM product_check
WHERE revenue_idr IS DISTINCT FROM coalesce(items_revenue_idr, 0)
UNION ALL
SELECT
    'product_sales_monthly prev_revenue_idr is not the previous month''s revenue',
    c.month_start::text || ' ' || c.sku
FROM analytics.product_sales_monthly AS c
LEFT JOIN analytics.product_sales_monthly AS p
    ON c.sku = p.sku AND p.month_start = (c.month_start - interval '1 month')::date
WHERE p.month_start IS NOT NULL AND c.prev_revenue_idr <> p.revenue_idr
UNION ALL
SELECT
    'weekday_sales_monthly does not add up to the month',
    month_start::text
FROM weekday_check
WHERE
    revenue_idr <> month_revenue_idr
    OR min_pct_above <> 0
    -- Every calendar day of a complete month counts once (history starts mid-month).
    OR (
        is_complete_month AND NOT is_first_month
        AND calendar_days <> ((month_start + interval '1 month')::date - month_start)
    )
UNION ALL
SELECT
    'customer_health_monthly (current month) differs from customer_health',
    m.month_start::text
FROM analytics.customer_health_monthly AS m
INNER JOIN analytics.customer_health AS h ON h.is_company_total
WHERE
    NOT m.is_complete_month
    AND (
        m.paying_customers_to_date <> h.paying_customers
        OR m.repeat_customers_to_date <> h.repeat_customers
        OR m.active_customers_30d <> h.active_customers_30d
    )
UNION ALL
SELECT
    'daily_revenue_trend misses days or revenue',
    count(*)::text
FROM analytics.daily_revenue_trend AS t
CROSS JOIN sales_total AS st
HAVING
    count(*) <> max(t.order_date_wib) - min(t.order_date_wib) + 1
    OR sum(t.revenue_idr) <> max(st.revenue_idr)
UNION ALL
SELECT
    'stock_outlook is not one row per stock row',
    count(*)::text
FROM analytics.stock_outlook
HAVING count(*) <> (SELECT count(*) FROM analytics.stock_levels)
UNION ALL
SELECT
    'revenue pace is not current-month only, or is below revenue so far',
    month_start::text || ' ' || city
FROM analytics.revenue_drivers_monthly
WHERE
    (projected_revenue_idr IS NULL) <> is_complete_month
    OR (days_elapsed IS NULL) <> is_complete_month
    OR days_elapsed NOT BETWEEN 1 AND 31
    OR projected_revenue_idr < revenue_idr
UNION ALL
SELECT
    'exec_kpis_monthly order shares out of order',
    month_start::text
FROM analytics.exec_kpis_monthly
WHERE
    not_paid_pct < pending_or_cancelled_pct
    OR pending_or_cancelled_pct < cancellation_rate_pct;
