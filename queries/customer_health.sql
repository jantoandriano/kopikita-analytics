-- name: Customer health
-- owner: marketing
-- answers: How many customers are active, and how many come back?
-- metric: Active customer (30d), Repeat customer (METRICS.md)
-- note: Reads the company row of analytics.customer_health.
SELECT
    paying_customers AS "Customers with a paid order",
    active_customers_30d AS "Active customers (30d)",
    repeat_customers AS "Repeat customers",
    repeat_rate_pct AS "Repeat rate (%)"
FROM analytics.customer_health
WHERE is_company_total;
