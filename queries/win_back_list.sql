-- name: Win-back list (high-value, slipping)
-- owner: marketing
-- answers: Which of our best customers have gone quiet and should get a personal win-back offer?
-- metric: Customer segment, High-value customer (METRICS.md)
-- note: Customer IDs only; look up contact details in the app admin. Top 200 by lifetime revenue.
SELECT
    customer_id AS "Customer ID",
    coalesce(city, 'Unknown') AS "City",
    segment AS "Segment",
    last_paid_order_date_wib AS "Last paid order (WIB)",
    days_since_last_order AS "Days since last order",
    paid_orders AS "Paid orders",
    lifetime_revenue_idr AS "Lifetime revenue (IDR)"
FROM analytics.customer_segments
WHERE
    is_high_value
    AND segment IN ('At risk', 'Hibernating')
    [[AND coalesce(city, 'Unknown') = {{city}}]]
ORDER BY lifetime_revenue_idr DESC, customer_id ASC
LIMIT 200;
