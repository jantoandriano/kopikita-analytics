-- test: order_outcomes_daily counts every order once, and its status split adds up to orders_created
WITH from_orders AS (
    SELECT
        order_date_wib,
        count(*) AS orders_created,
        count(*) FILTER (WHERE is_paid) AS paid_orders
    FROM analytics.orders
    GROUP BY order_date_wib
),

outcomes AS (
    SELECT
        order_date_wib,
        sum(orders_created) AS orders_created,
        sum(paid_orders) AS paid_orders,
        sum(paid_orders + pending_orders + cancelled_orders + refunded_orders) AS status_total
    FROM analytics.order_outcomes_daily
    GROUP BY order_date_wib
)

SELECT
    coalesce(f.order_date_wib, o.order_date_wib) AS order_date_wib,
    f.orders_created AS orders_in_orders,
    o.orders_created AS orders_in_outcomes,
    o.status_total
FROM from_orders AS f
FULL JOIN outcomes AS o ON f.order_date_wib = o.order_date_wib
WHERE
    f.orders_created IS DISTINCT FROM o.orders_created
    OR f.paid_orders IS DISTINCT FROM o.paid_orders
    OR o.orders_created IS DISTINCT FROM o.status_total;
