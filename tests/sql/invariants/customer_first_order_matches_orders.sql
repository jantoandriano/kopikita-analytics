-- test: customer_first_order paid-order count and first/last dates match analytics.orders, per customer
WITH from_orders AS (
    SELECT
        customer_id,
        count(*) AS paid_orders,
        min(order_date_wib) AS first_paid,
        max(order_date_wib) AS last_paid
    FROM analytics.orders
    WHERE is_paid
    GROUP BY customer_id
)

SELECT
    c.customer_id,
    c.paid_orders,
    coalesce(f.paid_orders, 0) AS expected_paid_orders
FROM analytics.customer_first_order AS c
LEFT JOIN from_orders AS f ON c.customer_id = f.customer_id
WHERE
    c.paid_orders <> coalesce(f.paid_orders, 0)
    OR c.first_paid_order_date_wib IS DISTINCT FROM f.first_paid
    OR c.last_paid_order_date_wib IS DISTINCT FROM f.last_paid;
