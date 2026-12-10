-- name: City scorecard (last 30 days)
-- owner: founder-finance
-- answers: How is each city doing on sales and customers, and is it growing?
-- metric: Revenue, Paid orders, AOV, Active customer (30d), New customer, Repeat customer (METRICS.md)
-- note: City is the customer's account city, not the delivery city.
-- The 30-day window includes today, same as Daily sales and Customer health, so city
-- revenue adds up to the company total. Growth compares it with the 31 days before.
WITH bounds AS (
    SELECT (now() AT TIME ZONE 'Asia/Jakarta')::date - 30 AS window_start
),

sales AS (
    SELECT
        c.city,
        sum(o.total_idr) FILTER (WHERE o.order_date_wib >= b.window_start) AS revenue_idr,
        count(*) FILTER (WHERE o.order_date_wib >= b.window_start) AS paid_orders,
        sum(o.total_idr) FILTER (WHERE o.order_date_wib < b.window_start) AS prev_revenue_idr
    FROM analytics.orders AS o
    INNER JOIN analytics.customer_first_order AS c ON o.customer_id = c.customer_id
    CROSS JOIN bounds AS b
    WHERE o.is_paid AND o.order_date_wib >= b.window_start - 31
    GROUP BY c.city
),

customers AS (
    SELECT
        c.city,
        count(*) FILTER (WHERE c.last_paid_order_date_wib >= b.window_start) AS active_customers,
        count(*) FILTER (WHERE c.first_paid_order_date_wib >= b.window_start) AS new_customers,
        count(*) FILTER (WHERE c.paid_orders >= 1) AS paying_customers,
        count(*) FILTER (WHERE c.paid_orders >= 2) AS repeat_customers
    FROM analytics.customer_first_order AS c
    CROSS JOIN bounds AS b
    GROUP BY c.city
),

-- Share of revenue is computed over all cities before the dashboard's city filter applies.
scorecard AS (
    SELECT
        coalesce(cu.city, 'Unknown') AS "City",
        coalesce(s.revenue_idr, 0) AS "Revenue last 30d (IDR)",
        round(100.0 * (s.revenue_idr / nullif(s.prev_revenue_idr, 0) - 1), 1) AS "Growth vs previous 30d (%)",
        round(100.0 * s.revenue_idr / nullif(sum(s.revenue_idr) OVER (), 0), 1) AS "Share of revenue (%)",
        coalesce(s.paid_orders, 0) AS "Paid orders last 30d",
        round(s.revenue_idr / nullif(s.paid_orders, 0), 0) AS "AOV last 30d (IDR)",
        cu.active_customers AS "Active customers (30d)",
        cu.new_customers AS "New customers (30d)",
        round(100.0 * cu.repeat_customers / nullif(cu.paying_customers, 0), 1) AS "Repeat rate (%)"
    FROM customers AS cu
    LEFT JOIN sales AS s ON cu.city IS NOT DISTINCT FROM s.city
)

SELECT *
FROM scorecard
WHERE TRUE [[AND "City" = {{city}}]]
ORDER BY "Revenue last 30d (IDR)" DESC;
