-- name: Revenue bridge (last complete month)
-- owner: founder-finance
-- answers: Why did revenue change last month: more customers, more orders each, or bigger orders?
-- metric: Revenue drivers (METRICS.md)
-- note: Whole company unless the dashboard's City filter picks a city. The last bar is this month.
WITH candidates AS (
    -- The company row, plus the picked city's row when the City filter is set.
    SELECT
        d.*,
        bool_or(NOT d.is_company_total) OVER () AS city_picked
    FROM analytics.revenue_drivers_monthly AS d
    WHERE
        (d.is_company_total [[OR d.city = {{city}}]])
        AND d.month_start
        = (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '1 month')::date
),

target AS (
    SELECT c.*
    FROM candidates AS c
    WHERE c.is_company_total = NOT c.city_picked
)

SELECT
    v.step AS "Step",
    v.amount AS "Revenue (IDR)"
FROM target AS t
CROSS JOIN
    LATERAL (
        VALUES
            (1, 'Revenue ' || to_char(t.month_start - interval '1 month', 'Mon YYYY'), t.prev_revenue_idr),
            (2, 'Paying customers', t.customers_effect_idr),
            (3, 'Orders per customer', t.frequency_effect_idr),
            (4, 'Average order value', t.aov_effect_idr)
    ) AS v (sort_order, step, amount)
ORDER BY v.sort_order;
