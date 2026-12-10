-- test: Order outcome counts per month match the fixture (paid, pending, cancelled, refunded, cancelled value)
WITH expected_raw (months_ago, orders_created, paid, pending, cancelled, refunded, cancelled_value_idr) AS (
    VALUES
        (2, 3, 2, 0, 1, 0, 50000),
        (1, 7, 5, 1, 0, 1, 0)
),

expected AS (
    SELECT
        (
            date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date)
            - make_interval(months => months_ago)
        )::date AS month_start,
        orders_created,
        paid,
        pending,
        cancelled,
        refunded,
        cancelled_value_idr
    FROM expected_raw
),

actual AS (
    SELECT
        date_trunc('month', order_date_wib)::date AS month_start,
        sum(orders_created) AS orders_created,
        sum(paid_orders) AS paid,
        sum(pending_orders) AS pending,
        sum(cancelled_orders) AS cancelled,
        sum(refunded_orders) AS refunded,
        sum(cancelled_value_idr) AS cancelled_value_idr
    FROM analytics.order_outcomes_daily
    GROUP BY date_trunc('month', order_date_wib)::date
)

(SELECT
    'missing or different' AS problem,
    *
FROM expected
EXCEPT
SELECT
    'missing or different',
    *
FROM actual)
UNION ALL
(SELECT
    'unexpected',
    *
FROM actual
EXCEPT
SELECT
    'unexpected',
    *
FROM expected);
