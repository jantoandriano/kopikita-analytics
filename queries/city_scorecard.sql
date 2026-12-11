-- name: City scorecard (last 30 days)
-- owner: founder-finance
-- answers: How is each city doing on sales and customers, and is it growing?
-- metric: Revenue, Paid orders, AOV, Active customer (30d), New customer, Repeat customer (METRICS.md)
-- note: Reads analytics.city_scorecard_30d, where every number is computed.
-- City is the customer's account city. Share of revenue is of the company total.
SELECT
    city AS "City",
    revenue_30d_idr AS "Revenue last 30d (IDR)",
    revenue_growth_pct AS "Growth vs previous 30d (%)",
    revenue_share_pct AS "Share of revenue (%)",
    paid_orders_30d AS "Paid orders last 30d",
    aov_30d_idr AS "AOV last 30d (IDR)",
    active_customers_30d AS "Active customers (30d)",
    new_customers_30d AS "New customers (30d)",
    repeat_rate_pct AS "Repeat rate (%)"
FROM analytics.city_scorecard_30d
WHERE NOT is_company_total [[AND city = {{city}}]]
ORDER BY revenue_30d_idr DESC;
