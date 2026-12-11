-- name: Customer segments
-- owner: marketing
-- answers: Who are our customers by how recently and how often they buy, and what do we do with each group?
-- metric: Customer segment, High-value customer (METRICS.md)
-- note: Reads analytics.customer_segment_summary. As of today. Whole company unless the City
-- filter picks a city; shares are then within that city.
WITH candidates AS (
    -- Company rows, plus the picked city's rows when the City filter is set.
    SELECT
        s.*,
        max(CASE WHEN s.is_company_total THEN 0 ELSE 1 END) OVER () = 1 AS city_picked
    FROM analytics.customer_segment_summary AS s
    WHERE s.is_company_total [[OR s.city = {{city}}]]
)

SELECT
    segment AS "Segment",
    customers AS "Customers",
    customers_share_pct AS "Share of customers (%)",
    revenue_share_pct AS "Share of lifetime revenue (%)",
    recommended_action AS "Recommended action",
    high_value_customers AS "High-value customers",
    avg_paid_orders AS "Avg paid orders",
    avg_days_since_last_order AS "Avg days since last order"
FROM candidates
WHERE is_company_total <> city_picked
ORDER BY segment_rank;
