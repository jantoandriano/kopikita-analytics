-- name: Executive KPIs (monthly)
-- owner: founder-finance
-- answers: How did the last complete month do on the headline numbers, compared with the month before?
-- metric: Revenue, Paid order, AOV, Paying customers, New customer, Cancellation rate (METRICS.md)
-- note: Whole company, complete months only, oldest first so a Trend tile shows the latest month.
-- One card feeds every KPI tile: each dashboard tile picks its own column.
WITH new_customers AS (
    SELECT
        date_trunc('month', first_paid_order_date_wib)::date AS month_start,
        count(*) AS new_customers
    FROM analytics.customer_first_order
    WHERE first_paid_order_date_wib IS NOT NULL
    GROUP BY date_trunc('month', first_paid_order_date_wib)::date
),

outcomes AS (
    SELECT
        date_trunc('month', order_date_wib)::date AS month_start,
        sum(orders_created) AS orders_created,
        sum(cancelled_orders) AS cancelled_orders
    FROM analytics.order_outcomes_daily
    GROUP BY date_trunc('month', order_date_wib)::date
)

SELECT
    d.month_start AS "Month",
    d.revenue_idr AS "Revenue (IDR)",
    d.paid_orders AS "Paid orders",
    d.aov_idr AS "AOV (IDR)",
    d.paying_customers AS "Paying customers",
    coalesce(n.new_customers, 0) AS "New customers",
    round(100.0 * o.cancelled_orders / nullif(o.orders_created, 0), 2) AS "Cancellation rate (%)"
FROM analytics.revenue_drivers_monthly AS d
LEFT JOIN new_customers AS n ON d.month_start = n.month_start
LEFT JOIN outcomes AS o ON d.month_start = o.month_start
WHERE
    d.is_company_total
    AND d.is_complete_month
    AND d.month_start
    >= (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '13 months')::date
ORDER BY d.month_start;
