-- name: Monthly revenue by city
-- owner: founder-finance
-- answers: How has each city's revenue moved over the last 12 months?
-- metric: Revenue (METRICS.md)
-- note: Reads the city rows of analytics.revenue_drivers_monthly. City is the customer's account
-- city, not the delivery city. The current month is partial.
SELECT
    month_start AS "Month",
    city AS "City",
    revenue_idr AS "Revenue (IDR)"
FROM analytics.revenue_drivers_monthly
WHERE
    NOT is_company_total
    AND revenue_idr > 0
    AND month_start
    >= (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '11 months')::date
    [[AND city = {{city}}]]
ORDER BY month_start, city;
