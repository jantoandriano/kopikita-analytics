-- test: Serving views agree with the views they are built on (bridge steps, KPIs, 30-day revenue)
WITH bridge AS (
    SELECT
        month_start,
        city,
        sum(amount_idr) AS steps_total
    FROM analytics.revenue_bridge_monthly
    GROUP BY month_start, city
),

new_customers AS (
    SELECT
        date_trunc('month', first_paid_order_date_wib)::date AS month_start,
        count(*) AS new_customers
    FROM analytics.customer_first_order
    WHERE first_paid_order_date_wib IS NOT NULL
    GROUP BY date_trunc('month', first_paid_order_date_wib)::date
),

checks AS (
    SELECT
        'bridge steps add up to revenue ' || b.city || ' ' || b.month_start AS check_name,
        b.steps_total AS actual,
        d.revenue_idr AS expected
    FROM bridge AS b
    INNER JOIN analytics.revenue_drivers_monthly AS d ON b.month_start = d.month_start AND b.city = d.city
    UNION ALL
    SELECT
        'exec KPI revenue ' || k.month_start,
        k.revenue_idr AS actual,
        d.revenue_idr AS expected
    FROM analytics.exec_kpis_monthly AS k
    INNER JOIN analytics.revenue_drivers_monthly AS d ON k.month_start = d.month_start AND d.is_company_total
    UNION ALL
    SELECT
        'exec KPI paying customers ' || k.month_start,
        k.paying_customers AS actual,
        d.paying_customers AS expected
    FROM analytics.exec_kpis_monthly AS k
    INNER JOIN analytics.revenue_drivers_monthly AS d ON k.month_start = d.month_start AND d.is_company_total
    UNION ALL
    SELECT
        'exec KPI new customers ' || k.month_start,
        k.new_customers,
        coalesce(n.new_customers, 0)
    FROM analytics.exec_kpis_monthly AS k
    LEFT JOIN new_customers AS n ON k.month_start = n.month_start
    UNION ALL
    SELECT
        'scorecard 30-day revenue equals daily_sales',
        (
            SELECT s.revenue_30d_idr FROM analytics.city_scorecard_30d AS s
            WHERE s.is_company_total
        ),
        (
            SELECT coalesce(sum(d.revenue_idr), 0) FROM analytics.daily_sales AS d
            WHERE d.order_date_wib >= (now() AT TIME ZONE 'Asia/Jakarta')::date - 30
        )
)

SELECT *
FROM checks
WHERE actual IS DISTINCT FROM expected;
