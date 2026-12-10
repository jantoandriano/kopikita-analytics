-- test: Monthly revenue and paid orders (revenue_drivers_monthly, monthly_sales_by_city) match daily_sales
WITH daily AS (
    SELECT
        date_trunc('month', order_date_wib)::date AS month_start,
        sum(revenue_idr) AS revenue_idr,
        sum(paid_orders) AS paid_orders
    FROM analytics.daily_sales
    GROUP BY date_trunc('month', order_date_wib)::date
),

company AS (
    SELECT
        month_start,
        revenue_idr,
        paid_orders
    FROM analytics.revenue_drivers_monthly
    WHERE is_company_total
),

by_city AS (
    SELECT
        month_start,
        sum(revenue_idr) AS revenue_idr,
        sum(paid_orders) AS paid_orders
    FROM analytics.monthly_sales_by_city
    GROUP BY month_start
)

SELECT
    d.month_start,
    d.revenue_idr AS daily_sales_revenue,
    r.revenue_idr AS drivers_revenue,
    b.revenue_idr AS by_city_revenue
FROM daily AS d
FULL JOIN company AS r ON d.month_start = r.month_start
FULL JOIN by_city AS b ON coalesce(d.month_start, r.month_start) = b.month_start
WHERE
    -- A month without sales has a zero row in revenue_drivers_monthly and no row elsewhere: fine.
    NOT (coalesce(r.revenue_idr, 0) = 0 AND d.revenue_idr IS NULL AND b.revenue_idr IS NULL)
    AND (
        d.revenue_idr IS DISTINCT FROM r.revenue_idr
        OR d.paid_orders IS DISTINCT FROM r.paid_orders
        OR b.revenue_idr IS DISTINCT FROM r.revenue_idr
    );
