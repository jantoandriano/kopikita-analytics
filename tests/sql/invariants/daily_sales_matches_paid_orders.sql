-- test: daily_sales equals the paid orders in analytics.orders, day by day (no fan-out, no lost days)
WITH from_orders AS (
    SELECT
        order_date_wib,
        count(*) AS paid_orders,
        sum(total_idr) AS revenue_idr
    FROM analytics.orders
    WHERE is_paid
    GROUP BY order_date_wib
)

SELECT
    coalesce(o.order_date_wib, d.order_date_wib) AS order_date_wib,
    o.revenue_idr AS orders_revenue,
    d.revenue_idr AS daily_sales_revenue
FROM from_orders AS o
FULL JOIN analytics.daily_sales AS d ON o.order_date_wib = d.order_date_wib
WHERE
    o.revenue_idr IS DISTINCT FROM d.revenue_idr
    OR o.paid_orders IS DISTINCT FROM d.paid_orders;
