-- name: New customers per week
-- owner: marketing
-- answers: How many people placed their first paid order each week, by city?
-- metric: New customer (METRICS.md)
SELECT
    date_trunc('week', first_paid_order_date_wib)::date AS "Week starting",
    city AS "City",
    count(*) AS "New customers"
FROM analytics.customer_first_order
WHERE
    first_paid_order_date_wib >= (now() AT TIME ZONE 'Asia/Jakarta')::date - 84
    [[AND coalesce(city, 'Unknown') = {{city}}]]
GROUP BY 1, 2
ORDER BY 1 DESC, 3 DESC;
