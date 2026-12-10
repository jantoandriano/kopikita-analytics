-- name: Customer health
-- owner: marketing
-- answers: How many customers are active, and how many come back?
-- metric: Active customer (30d), Repeat customer (METRICS.md)
SELECT
    count(*) FILTER (WHERE paid_orders >= 1) AS "Customers with a paid order",
    count(*) FILTER (
        WHERE last_paid_order_date_wib >= (now() AT TIME ZONE 'Asia/Jakarta')::date - 30
    ) AS "Active customers (30d)",
    count(*) FILTER (WHERE paid_orders >= 2) AS "Repeat customers",
    round(
        100.0 * count(*) FILTER (WHERE paid_orders >= 2)
        / nullif(count(*) FILTER (WHERE paid_orders >= 1), 0), 1
    ) AS "Repeat rate (%)"
FROM analytics.customer_first_order;
