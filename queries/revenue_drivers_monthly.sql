-- name: Revenue drivers by month
-- owner: founder-finance
-- answers: Month by month, how much of the revenue change came from customers, frequency and order value?
-- metric: Revenue drivers, Paying customers, Orders per paying customer, AOV (METRICS.md)
-- note: Last 12 complete months. Whole company unless the dashboard's City filter picks a city.
WITH candidates AS (
    -- Company rows, plus the picked city's rows when the City filter is set.
    SELECT
        d.*,
        bool_or(NOT d.is_company_total) OVER () AS city_picked
    FROM analytics.revenue_drivers_monthly AS d
    WHERE
        (d.is_company_total [[OR d.city = {{city}}]])
        AND d.is_complete_month
        AND d.month_start
        >= (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '12 months')::date
)

SELECT
    c.month_start AS "Month",
    c.revenue_idr AS "Revenue (IDR)",
    c.revenue_change_idr AS "Change vs previous month (IDR)",
    c.customers_effect_idr AS "From paying customers (IDR)",
    c.frequency_effect_idr AS "From orders per customer (IDR)",
    c.aov_effect_idr AS "From average order value (IDR)",
    c.paying_customers AS "Paying customers",
    c.orders_per_customer AS "Orders per customer",
    c.aov_idr AS "AOV (IDR)"
FROM candidates AS c
WHERE c.is_company_total = NOT c.city_picked
ORDER BY c.month_start DESC;
