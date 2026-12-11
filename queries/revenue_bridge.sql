-- name: Revenue bridge (last complete month)
-- owner: founder-finance
-- answers: Why did revenue change last month: more customers, more orders each, or bigger orders?
-- metric: Revenue drivers (METRICS.md)
-- note: Reads analytics.revenue_bridge_monthly. Whole company unless the City filter picks a
-- city. The last bar is this month.
WITH candidates AS (
    -- The company's steps, plus the picked city's steps when the City filter is set.
    SELECT
        b.*,
        bool_or(NOT b.is_company_total) OVER () AS city_picked
    FROM analytics.revenue_bridge_monthly AS b
    WHERE
        (b.is_company_total [[OR b.city = {{city}}]])
        AND b.month_start
        = (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '1 month')::date
)

SELECT
    step AS "Step",
    amount_idr AS "Revenue (IDR)"
FROM candidates
WHERE is_company_total = NOT city_picked
ORDER BY step_order;
