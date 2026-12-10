-- test: Last month's revenue drivers match hand-computed LMDI values (company and each city)
-- Company: 300,000 -> 700,000; customers 2 -> 4, orders 2 -> 5.
-- Effects computed independently in Python with L(R1, R0) = (R1 - R0) / ln(R1 / R0).
WITH expected (
    city, revenue_idr, paid_orders, paying_customers, prev_revenue_idr, revenue_change_idr,
    customers_effect_idr, frequency_effect_idr, aov_effect_idr
) AS (
    VALUES
        ('All cities', 700000, 5, 4, 300000, 400000, 327227, 105344, -32571),
        ('Jakarta', 250000, 2, 2, 100000, 150000, 113471, 0, 36529),
        -- Same single customer, twice the orders, same AOV: all of it is frequency.
        ('Bandung', 400000, 2, 1, 200000, 200000, 0, 200000, 0),
        -- No revenue the month before: the whole change counts as the customers effect.
        ('Unknown', 50000, 1, 1, 0, 50000, 50000, 0, 0)
),

actual AS (
    SELECT
        city,
        revenue_idr,
        paid_orders,
        paying_customers,
        prev_revenue_idr,
        revenue_change_idr,
        customers_effect_idr,
        frequency_effect_idr,
        aov_effect_idr
    FROM analytics.revenue_drivers_monthly
    WHERE
        month_start
        = (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '1 month')::date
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
