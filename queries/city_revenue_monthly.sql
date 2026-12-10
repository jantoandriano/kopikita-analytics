-- name: Monthly revenue by city
-- owner: founder-finance
-- answers: How has each city's revenue moved over the last 12 months?
-- metric: Revenue (METRICS.md)
-- note: City is the customer's account city, not the delivery city. The current month is partial.
SELECT
    date_trunc('month', o.order_date_wib)::date AS "Month",
    coalesce(c.city, 'Unknown') AS "City",
    sum(o.total_idr) AS "Revenue (IDR)"
FROM analytics.orders AS o
INNER JOIN analytics.customer_first_order AS c ON o.customer_id = c.customer_id
WHERE
    o.is_paid
    AND o.order_date_wib
    >= (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '11 months')::date
    [[AND coalesce(c.city, 'Unknown') = {{city}}]]
GROUP BY 1, 2
ORDER BY 1, 2;
