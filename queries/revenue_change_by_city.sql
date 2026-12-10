-- name: Revenue change by city (last complete month)
-- owner: founder-finance
-- answers: Which cities drove last month's revenue change, and through which driver?
-- metric: Revenue drivers (METRICS.md)
-- note: City changes add up to the company change. Driver effects per city do not add up to
-- the company's effects, because moving revenue between cities with different AOVs shifts the mix.
SELECT
    d.city AS "City",
    d.revenue_idr AS "Revenue (IDR)",
    d.revenue_change_idr AS "Change vs previous month (IDR)",
    round(100.0 * d.revenue_change_idr / nullif(d.prev_revenue_idr, 0), 1) AS "Change (%)",
    d.customers_effect_idr AS "From paying customers (IDR)",
    d.frequency_effect_idr AS "From orders per customer (IDR)",
    d.aov_effect_idr AS "From average order value (IDR)"
FROM analytics.revenue_drivers_monthly AS d
WHERE
    NOT d.is_company_total
    AND d.month_start
    = (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '1 month')::date
    [[AND d.city = {{city}}]]
ORDER BY d.revenue_change_idr DESC;
