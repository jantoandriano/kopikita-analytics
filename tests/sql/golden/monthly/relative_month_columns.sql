-- test: months_ago is 2 for M1 and 1 for M2 (the last complete month) in every monthly view
-- fixture.sql has sales in exactly two months, M1 (two months ago) and M2 (last month), so the
-- earlier month must be months_ago 2 and the later one 1, for the company and every city.
WITH monthly AS (
    SELECT
        'revenue_drivers_monthly' AS view_name,
        city,
        month_start,
        months_ago,
        is_last_complete_month
    FROM analytics.revenue_drivers_monthly
    UNION ALL
    SELECT
        'exec_kpis_monthly',
        'All cities',
        month_start,
        months_ago,
        is_last_complete_month
    FROM analytics.exec_kpis_monthly
),

ranked AS (
    SELECT
        *,
        dense_rank() OVER (PARTITION BY view_name ORDER BY month_start) AS month_number
    FROM monthly
)

SELECT *
FROM ranked
WHERE
    months_ago <> CASE month_number WHEN 1 THEN 2 WHEN 2 THEN 1 END
    OR months_ago IS NULL
    OR month_number > 2
    OR is_last_complete_month <> (month_number = 2);
