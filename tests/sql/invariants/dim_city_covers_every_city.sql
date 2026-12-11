-- test: dim_city lists each city once and covers every city in the serving views, so a BI relationship never drops rows
WITH used AS (
    SELECT city FROM analytics.revenue_drivers_monthly
    UNION
    SELECT city FROM analytics.city_scorecard_30d
    UNION
    SELECT city FROM analytics.city_order_outcomes_30d
    UNION
    SELECT city FROM analytics.customer_segment_summary
    UNION
    SELECT city FROM analytics.customer_health
),

counted AS (
    SELECT
        city,
        count(*) AS row_count
    FROM analytics.dim_city
    GROUP BY city
)

SELECT
    coalesce(u.city, c.city) AS city,
    c.row_count AS rows_in_dim_city
FROM used AS u
FULL JOIN counted AS c ON u.city = c.city
WHERE c.city IS NULL OR c.row_count <> 1;
