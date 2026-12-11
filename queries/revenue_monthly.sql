-- name: Monthly revenue and growth
-- owner: founder-finance
-- answers: How did each month do compared with the month before?
-- metric: Revenue (METRICS.md)
-- note: Reads the company rows of analytics.revenue_drivers_monthly. The current month is
-- partial, so its growth is left empty instead of showing a fake drop.
SELECT
    month_start AS "Month",
    paid_orders AS "Paid orders",
    revenue_idr AS "Revenue (IDR)",
    revenue_growth_pct AS "Growth vs previous month (%)",
    CASE WHEN is_complete_month THEN 'complete' ELSE 'month to date' END AS "Status"
FROM analytics.revenue_drivers_monthly
WHERE is_company_total
ORDER BY month_start DESC
LIMIT 12;
