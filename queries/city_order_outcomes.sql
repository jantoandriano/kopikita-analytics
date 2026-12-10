-- name: City order outcomes (last 30 days)
-- owner: ops
-- answers: In each city, how many orders get paid, cancelled or stay pending?
-- metric: Cancellation rate, Paid order (METRICS.md)
-- note: City is the account city. Status is current, so recent pending orders may still be paid.
-- The "All cities" row stays visible when the dashboard filters one city, for comparison.
WITH last_30d AS (
    SELECT
        coalesce(city, 'Unknown') AS city,
        orders_created,
        paid_orders,
        pending_orders,
        cancelled_orders,
        refunded_orders,
        cancelled_value_idr
    FROM analytics.order_outcomes_daily
    WHERE order_date_wib >= (now() AT TIME ZONE 'Asia/Jakarta')::date - 30
),

-- One row per city plus an "All cities" total row.
by_city AS (
    SELECT
        coalesce(city, 'All cities') AS city_label,
        grouping(city) = 1 AS is_total,
        sum(orders_created) AS orders_created,
        sum(paid_orders) AS paid_orders,
        sum(pending_orders) AS pending_orders,
        sum(cancelled_orders) AS cancelled_orders,
        sum(refunded_orders) AS refunded_orders,
        sum(cancelled_value_idr) AS cancelled_value_idr
    FROM last_30d
    GROUP BY GROUPING SETS ((city), ())
)

SELECT
    city_label AS "City",
    orders_created AS "Orders placed",
    round(100.0 * paid_orders / orders_created, 1) AS "Paid (%)",
    round(100.0 * cancelled_orders / orders_created, 1) AS "Cancelled (%)",
    round(100.0 * pending_orders / orders_created, 1) AS "Still pending (%)",
    round(100.0 * refunded_orders / orders_created, 1) AS "Refunded (%)",
    cancelled_value_idr AS "Value of cancelled orders (IDR)"
FROM by_city
WHERE TRUE [[AND (is_total OR city_label = {{city}})]]
ORDER BY is_total DESC, orders_created DESC;
