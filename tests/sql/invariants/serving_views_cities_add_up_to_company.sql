-- test: In every serving view, the city rows add up to the 'All cities' row (counts and amounts)
WITH sums AS (
    SELECT
        'city_scorecard_30d' AS view_name,
        is_company_total,
        sum(revenue_30d_idr) AS a,
        sum(paid_orders_30d) AS b,
        sum(active_customers_30d + new_customers_30d) AS c
    FROM analytics.city_scorecard_30d
    GROUP BY is_company_total
    UNION ALL
    SELECT
        'city_order_outcomes_30d',
        is_company_total,
        sum(orders_created),
        sum(cancelled_value_idr),
        0
    FROM analytics.city_order_outcomes_30d
    GROUP BY is_company_total
    UNION ALL
    SELECT
        'customer_segment_summary',
        is_company_total,
        sum(customers),
        sum(lifetime_revenue_idr),
        sum(high_value_customers)
    FROM analytics.customer_segment_summary
    GROUP BY is_company_total
    UNION ALL
    SELECT
        'customer_health',
        is_company_total,
        sum(paying_customers),
        sum(active_customers_30d),
        sum(repeat_customers)
    FROM analytics.customer_health
    GROUP BY is_company_total
)

SELECT
    c.view_name,
    c.a AS cities_a,
    t.a AS company_a,
    c.b AS cities_b,
    t.b AS company_b,
    c.c AS cities_c,
    t.c AS company_c
FROM sums AS c
INNER JOIN sums AS t ON c.view_name = t.view_name AND NOT c.is_company_total AND t.is_company_total
WHERE c.a IS DISTINCT FROM t.a OR c.b IS DISTINCT FROM t.b OR c.c IS DISTINCT FROM t.c;
