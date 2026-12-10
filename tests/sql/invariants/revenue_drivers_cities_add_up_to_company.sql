-- test: City rows of revenue_drivers_monthly add up to the "All cities" row (revenue, orders, customers, change)
WITH cities AS (
    SELECT
        month_start,
        sum(revenue_idr) AS revenue_idr,
        sum(paid_orders) AS paid_orders,
        sum(paying_customers) AS paying_customers,
        sum(revenue_change_idr) AS revenue_change_idr
    FROM analytics.revenue_drivers_monthly
    WHERE NOT is_company_total
    GROUP BY month_start
)

SELECT
    c.month_start,
    c.revenue_idr AS cities_revenue,
    t.revenue_idr AS company_revenue,
    c.paying_customers AS cities_customers,
    t.paying_customers AS company_customers
FROM cities AS c
INNER JOIN analytics.revenue_drivers_monthly AS t
    ON c.month_start = t.month_start AND t.is_company_total
WHERE
    c.revenue_idr <> t.revenue_idr
    OR c.paid_orders <> t.paid_orders
    OR c.paying_customers <> t.paying_customers
    OR c.revenue_change_idr IS DISTINCT FROM t.revenue_change_idr;
