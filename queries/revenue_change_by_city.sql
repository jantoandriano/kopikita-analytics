-- name: Revenue change by city (last complete month)
-- owner: founder-finance
-- answers: Which cities drove last month's revenue change, and through which driver?
-- metric: Revenue drivers (METRICS.md)
-- note: City changes add up to the company change. Driver effects per city do not add up to
-- the company's effects, because moving revenue between cities with different AOVs shifts the mix.
SELECT
    city AS "City",
    revenue_idr AS "Revenue (IDR)",
    revenue_change_idr AS "Change vs previous month (IDR)",
    revenue_growth_pct AS "Change (%)",
    customers_effect_idr AS "From paying customers (IDR)",
    frequency_effect_idr AS "From orders per customer (IDR)",
    aov_effect_idr AS "From average order value (IDR)"
FROM analytics.revenue_drivers_monthly
WHERE
    NOT is_company_total
    AND month_start
    = (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '1 month')::date
    [[AND city = {{city}}]]
ORDER BY revenue_change_idr DESC;
