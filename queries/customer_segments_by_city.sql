-- name: Customer health by city
-- owner: marketing
-- answers: Which cities have the healthiest customer base, and where are customers slipping away?
-- metric: Customer segment (METRICS.md)
-- note: As of today. Segments rolled up into Engaged, New, Slipping and Lost, for a stacked bar.
SELECT
    coalesce(city, 'Unknown') AS "City",
    segment_group AS "Customer group",
    count(*) AS "Customers"
FROM analytics.customer_segments
WHERE TRUE [[AND coalesce(city, 'Unknown') = {{city}}]]
GROUP BY coalesce(city, 'Unknown'), segment_group
ORDER BY
    coalesce(city, 'Unknown'),
    CASE segment_group WHEN 'Engaged' THEN 1 WHEN 'New' THEN 2 WHEN 'Slipping' THEN 3 ELSE 4 END;
