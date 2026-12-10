-- name: Customer segments
-- owner: marketing
-- answers: Who are our customers by how recently and how often they buy, and what do we do with each group?
-- metric: Customer segment, High-value customer (METRICS.md)
-- note: As of today. With a City picked, shares are within that city.
WITH picked AS (
    SELECT *
    FROM analytics.customer_segments
    WHERE TRUE [[AND coalesce(city, 'Unknown') = {{city}}]]
),

by_segment AS (
    SELECT
        segment,
        segment_rank,
        count(*) AS customers,
        count(*) FILTER (WHERE is_high_value) AS high_value_customers,
        sum(lifetime_revenue_idr) AS lifetime_revenue_idr,
        avg(paid_orders) AS avg_paid_orders,
        avg(days_since_last_order) AS avg_days_since_last_order
    FROM picked
    GROUP BY segment, segment_rank
)

SELECT
    segment AS "Segment",
    customers AS "Customers",
    round(100.0 * customers / sum(customers) OVER (), 2) AS "Share of customers (%)",
    round(100.0 * lifetime_revenue_idr / sum(lifetime_revenue_idr) OVER (), 2) AS "Share of lifetime revenue (%)",
    CASE segment
        WHEN 'Champions' THEN 'Reward them: early access to new beans, ask for referrals'
        WHEN 'Loyal' THEN 'Offer a subscription or loyalty perk before they drift'
        WHEN 'Returning' THEN 'Push the third order: bundle or subscription trial'
        WHEN 'New' THEN 'Onboard: brewing guide, second-order voucher within 30 days'
        WHEN 'Needs second order' THEN 'Time-limited second-order voucher'
        WHEN 'At risk' THEN 'Win back: personal message, restock alert on their usual beans'
        WHEN 'Hibernating' THEN 'Low-cost reactivation in seasonal campaigns only'
        ELSE 'Exclude from paid ads; newsletter only'
    END AS "Recommended action",
    high_value_customers AS "High-value customers",
    round(avg_paid_orders, 1) AS "Avg paid orders",
    round(avg_days_since_last_order, 0) AS "Avg days since last order"
FROM by_segment
ORDER BY segment_rank;
