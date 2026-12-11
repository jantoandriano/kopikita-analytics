-- name: City order outcomes (last 30 days)
-- owner: ops
-- answers: In each city, how many orders get paid, cancelled or stay pending?
-- metric: Cancellation rate, Paid order (METRICS.md)
-- note: Reads analytics.city_order_outcomes_30d. Status is current, so recent pending orders may
-- still be paid. The "All cities" row stays visible when a city is picked, for comparison.
SELECT
    city AS "City",
    orders_created AS "Orders placed",
    paid_pct AS "Paid (%)",
    cancelled_pct AS "Cancelled (%)",
    pending_pct AS "Still pending (%)",
    refunded_pct AS "Refunded (%)",
    cancelled_value_idr AS "Value of cancelled orders (IDR)"
FROM analytics.city_order_outcomes_30d
WHERE TRUE [[AND (is_company_total OR city = {{city}})]]
ORDER BY is_company_total DESC, orders_created DESC;
