-- name: Customer health by city
-- owner: marketing
-- answers: Which cities have the healthiest customer base, and where are customers slipping away?
-- metric: Customer segment (METRICS.md)
-- note: Reads analytics.customer_segment_summary. As of today. Segments rolled up into Engaged,
-- New, Slipping and Lost, for a stacked bar.
SELECT
    city AS "City",
    segment_group AS "Customer group",
    sum(customers) AS "Customers"
FROM analytics.customer_segment_summary
WHERE NOT is_company_total [[AND city = {{city}}]]
GROUP BY city, segment_group
ORDER BY city, min(segment_rank);
