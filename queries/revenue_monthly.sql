-- name: Monthly revenue and growth
-- owner: founder-finance
-- answers: How did each month do compared with the month before?
-- metric: Revenue (METRICS.md)
-- note: The current month is partial, so its growth is left empty instead of showing a fake drop.
WITH monthly AS (
    SELECT
        date_trunc('month', order_date_wib)::date AS month_start,
        sum(revenue_idr) AS revenue_idr,
        sum(paid_orders) AS paid_orders
    FROM analytics.daily_sales
    GROUP BY 1
),

with_growth AS (
    SELECT
        month_start,
        paid_orders,
        revenue_idr,
        month_start = date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date)::date AS is_partial,
        round(
            100.0 * (revenue_idr / nullif(lag(revenue_idr) OVER (ORDER BY month_start), 0) - 1), 1
        ) AS growth_pct
    FROM monthly
)

SELECT
    month_start AS "Month",
    paid_orders AS "Paid orders",
    revenue_idr AS "Revenue (IDR)",
    CASE WHEN is_partial THEN NULL ELSE growth_pct END AS "Growth vs previous month (%)",
    CASE WHEN is_partial THEN 'month to date' ELSE 'complete' END AS "Status"
FROM with_growth
ORDER BY month_start DESC
LIMIT 12;
