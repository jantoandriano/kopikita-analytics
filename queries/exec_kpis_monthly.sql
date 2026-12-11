-- name: Executive KPIs (monthly)
-- owner: founder-finance
-- answers: How did the last complete month do on the headline numbers, compared with the month before?
-- metric: Revenue, Paid order, AOV, Paying customers, New customer, Cancellation rate (METRICS.md)
-- note: Reads analytics.exec_kpis_monthly. Last 13 complete months, oldest first, so a Trend tile
-- shows the latest month. One card feeds every KPI tile: each dashboard tile picks its column.
SELECT
    month_start AS "Month",
    revenue_idr AS "Revenue (IDR)",
    paid_orders AS "Paid orders",
    aov_idr AS "AOV (IDR)",
    paying_customers AS "Paying customers",
    new_customers AS "New customers",
    cancellation_rate_pct AS "Cancellation rate (%)"
FROM analytics.exec_kpis_monthly
WHERE month_start >= (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '13 months')::date
ORDER BY month_start;
