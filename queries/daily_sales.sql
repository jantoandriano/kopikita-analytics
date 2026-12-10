-- name: Daily sales (last 30 days)
-- owner: founder-finance
-- answers: How much did we sell each day, and is it going up?
-- metric: Revenue, Paid orders, AOV (METRICS.md)
SELECT
    order_date_wib AS "Date (WIB)",
    paid_orders AS "Paid orders",
    revenue_idr AS "Revenue (IDR)",
    aov_idr AS "AOV (IDR)"
FROM analytics.daily_sales
WHERE order_date_wib >= (now() AT TIME ZONE 'Asia/Jakarta')::date - 30
ORDER BY order_date_wib;
