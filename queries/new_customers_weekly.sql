-- name: New customers per week
-- owner: marketing
-- answers: How many people placed their first paid order each week, by city?
-- metric: New customer (METRICS.md)
SELECT
    first_paid_week_start AS "Week starting",
    city AS "City",
    count(*) AS "New customers"
FROM analytics.customer_first_order
WHERE
    days_since_first_order <= 84
    [[AND coalesce(city, 'Unknown') = {{city}}]]
GROUP BY 1, 2
ORDER BY 1 DESC, 3 DESC;
