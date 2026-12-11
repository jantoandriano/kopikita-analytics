-- analytics schema, layer 3 of 3: serving views. The final numbers behind each dashboard, so
-- any BI tool (Metabase, Tableau, Power BI, the PDF report) only selects and filters. Reads
-- metric views (02_metrics.sql) only. No ratio, share or growth is computed outside db/views/.
-- Views with a city column have one row per city plus an 'All cities' row (is_company_total),
-- so "the company" and "one city" are both a plain filter. Two metric views are also read
-- directly by dashboards: revenue_drivers_monthly and customer_segments.
-- In Stage 2 these become dbt mart models.

-- Last 30 days per city (window includes today, like Active customer (30d)); growth compares
-- with the 31 days before. Share of revenue is of the company total.
CREATE OR REPLACE VIEW analytics.city_scorecard_30d AS
WITH bounds AS (
    SELECT (now() AT TIME ZONE 'Asia/Jakarta')::date - 30 AS window_start
),

sales AS (
    SELECT
        coalesce(c.city, 'Unknown') AS city,
        sum(o.total_idr) FILTER (WHERE o.order_date_wib >= b.window_start) AS revenue_idr,
        count(*) FILTER (WHERE o.order_date_wib >= b.window_start) AS paid_orders,
        sum(o.total_idr) FILTER (WHERE o.order_date_wib < b.window_start) AS prev_revenue_idr
    FROM analytics.orders AS o
    INNER JOIN analytics.customer_first_order AS c ON o.customer_id = c.customer_id
    CROSS JOIN bounds AS b
    WHERE o.is_paid AND o.order_date_wib >= b.window_start - 31
    GROUP BY coalesce(c.city, 'Unknown')
),

customers AS (
    SELECT
        coalesce(c.city, 'Unknown') AS city,
        count(*) FILTER (WHERE c.last_paid_order_date_wib >= b.window_start) AS active_customers,
        count(*) FILTER (WHERE c.first_paid_order_date_wib >= b.window_start) AS new_customers,
        count(*) FILTER (WHERE c.paid_orders >= 1) AS paying_customers,
        count(*) FILTER (WHERE c.paid_orders >= 2) AS repeat_customers
    FROM analytics.customer_first_order AS c
    CROSS JOIN bounds AS b
    GROUP BY coalesce(c.city, 'Unknown')
),

scoped AS (
    SELECT
        coalesce(cu.city, 'All cities') AS city,
        grouping(cu.city) = 1 AS is_company_total,
        coalesce(sum(s.revenue_idr), 0) AS revenue_idr,
        sum(s.prev_revenue_idr) AS prev_revenue_idr,
        coalesce(sum(s.paid_orders), 0) AS paid_orders,
        sum(cu.active_customers) AS active_customers,
        sum(cu.new_customers) AS new_customers,
        sum(cu.paying_customers) AS paying_customers,
        sum(cu.repeat_customers) AS repeat_customers
    FROM customers AS cu
    LEFT JOIN sales AS s ON cu.city = s.city
    GROUP BY GROUPING SETS ((cu.city), ())
)

SELECT
    city,
    is_company_total,
    revenue_idr AS revenue_30d_idr,
    round(100.0 * (revenue_idr / nullif(prev_revenue_idr, 0) - 1), 1) AS revenue_growth_pct,
    round(
        100.0 * revenue_idr / nullif(max(revenue_idr) FILTER (WHERE is_company_total) OVER (), 0), 1
    ) AS revenue_share_pct,
    paid_orders AS paid_orders_30d,
    round(revenue_idr / nullif(paid_orders, 0), 0) AS aov_30d_idr,
    active_customers AS active_customers_30d,
    new_customers AS new_customers_30d,
    round(100.0 * repeat_customers / nullif(paying_customers, 0), 1) AS repeat_rate_pct
FROM scoped;

-- Last 30 days per city: share of orders paid, cancelled, still pending and refunded.
CREATE OR REPLACE VIEW analytics.city_order_outcomes_30d AS
WITH last_30d AS (
    SELECT
        coalesce(city, 'Unknown') AS city,
        orders_created,
        paid_orders,
        pending_orders,
        cancelled_orders,
        refunded_orders,
        cancelled_value_idr
    FROM analytics.order_outcomes_daily
    WHERE order_date_wib >= (now() AT TIME ZONE 'Asia/Jakarta')::date - 30
),

scoped AS (
    SELECT
        coalesce(city, 'All cities') AS city,
        grouping(city) = 1 AS is_company_total,
        sum(orders_created) AS orders_created,
        sum(paid_orders) AS paid_orders,
        sum(pending_orders) AS pending_orders,
        sum(cancelled_orders) AS cancelled_orders,
        sum(refunded_orders) AS refunded_orders,
        sum(cancelled_value_idr) AS cancelled_value_idr
    FROM last_30d
    GROUP BY GROUPING SETS ((city), ())
)

SELECT
    city,
    is_company_total,
    orders_created,
    round(100.0 * paid_orders / orders_created, 1) AS paid_pct,
    round(100.0 * cancelled_orders / orders_created, 1) AS cancelled_pct,
    round(100.0 * pending_orders / orders_created, 1) AS pending_pct,
    round(100.0 * refunded_orders / orders_created, 1) AS refunded_pct,
    cancelled_value_idr
FROM scoped;

-- The revenue bridge as rows, ready for any waterfall chart: previous month's revenue, then one
-- step per driver. The steps of a month add up to that month's revenue. Complete months only.
CREATE OR REPLACE VIEW analytics.revenue_bridge_monthly AS
SELECT
    d.month_start,
    d.city,
    d.is_company_total,
    v.step_order,
    v.step,
    v.amount_idr,
    d.is_last_complete_month
FROM analytics.revenue_drivers_monthly AS d
CROSS JOIN
    LATERAL (
        VALUES
            (1, 'Revenue ' || to_char(d.month_start - interval '1 month', 'Mon YYYY'), d.prev_revenue_idr),
            (2, 'Paying customers', d.customers_effect_idr),
            (3, 'Orders per customer', d.frequency_effect_idr),
            (4, 'Average order value', d.aov_effect_idr)
    ) AS v (step_order, step, amount_idr)
WHERE d.customers_effect_idr IS NOT NULL;

-- Headline KPIs per complete month, whole company.
CREATE OR REPLACE VIEW analytics.exec_kpis_monthly AS
WITH new_customers AS (
    SELECT
        date_trunc('month', first_paid_order_date_wib)::date AS month_start,
        count(*) AS new_customers
    FROM analytics.customer_first_order
    WHERE first_paid_order_date_wib IS NOT NULL
    GROUP BY date_trunc('month', first_paid_order_date_wib)::date
),

outcomes AS (
    SELECT
        date_trunc('month', order_date_wib)::date AS month_start,
        sum(orders_created) AS orders_created,
        sum(cancelled_orders) AS cancelled_orders
    FROM analytics.order_outcomes_daily
    GROUP BY date_trunc('month', order_date_wib)::date
),

monthly AS (
    SELECT
        d.month_start,
        d.revenue_idr,
        d.paid_orders,
        d.aov_idr,
        d.paying_customers,
        coalesce(n.new_customers, 0) AS new_customers,
        round(100.0 * o.cancelled_orders / nullif(o.orders_created, 0), 2) AS cancellation_rate_pct,
        d.is_last_complete_month,
        d.months_ago
    FROM analytics.revenue_drivers_monthly AS d
    LEFT JOIN new_customers AS n ON d.month_start = n.month_start
    LEFT JOIN outcomes AS o ON d.month_start = o.month_start
    WHERE d.is_company_total AND d.is_complete_month
)

-- Change versus the previous month for each KPI, so no BI tool has to compute it. The
-- cancellation rate changes in percentage points (1.09% vs 0.62% is +0.47 points).
SELECT
    month_start,
    revenue_idr,
    paid_orders,
    aov_idr,
    paying_customers,
    new_customers,
    cancellation_rate_pct,
    round(100.0 * (revenue_idr / nullif(lag(revenue_idr) OVER w, 0) - 1), 1) AS revenue_change_pct,
    round(100.0 * (paid_orders::numeric / nullif(lag(paid_orders) OVER w, 0) - 1), 1) AS paid_orders_change_pct,
    round(100.0 * (aov_idr / nullif(lag(aov_idr) OVER w, 0) - 1), 1) AS aov_change_pct,
    round(100.0 * (paying_customers::numeric / nullif(lag(paying_customers) OVER w, 0) - 1), 1)
        AS paying_customers_change_pct,
    round(100.0 * (new_customers::numeric / nullif(lag(new_customers) OVER w, 0) - 1), 1)
        AS new_customers_change_pct,
    cancellation_rate_pct - lag(cancellation_rate_pct) OVER w AS cancellation_rate_change_pts,
    is_last_complete_month,
    months_ago
FROM monthly
WINDOW w AS (ORDER BY month_start);

-- Customer segments per city and for the company: size, shares within that scope, and the
-- recommended action. Shares are of the scope (a city, or 'All cities').
CREATE OR REPLACE VIEW analytics.customer_segment_summary AS
WITH base AS (
    SELECT
        coalesce(city, 'Unknown') AS city,
        segment,
        segment_rank,
        segment_group,
        is_high_value,
        lifetime_revenue_idr,
        paid_orders,
        days_since_last_order
    FROM analytics.customer_segments
),

scoped AS (
    SELECT
        coalesce(city, 'All cities') AS city,
        grouping(city) = 1 AS is_company_total,
        segment,
        segment_rank,
        segment_group,
        count(*) AS customers,
        count(*) FILTER (WHERE is_high_value) AS high_value_customers,
        sum(lifetime_revenue_idr) AS lifetime_revenue_idr,
        avg(paid_orders) AS avg_paid_orders,
        avg(days_since_last_order) AS avg_days_since_last_order
    FROM base
    GROUP BY GROUPING SETS ((city, segment, segment_rank, segment_group), (segment, segment_rank, segment_group))
)

SELECT
    city,
    is_company_total,
    segment,
    segment_rank,
    segment_group,
    customers,
    round(100.0 * customers / sum(customers) OVER (PARTITION BY city), 2) AS customers_share_pct,
    lifetime_revenue_idr,
    round(100.0 * lifetime_revenue_idr / sum(lifetime_revenue_idr) OVER (PARTITION BY city), 2)
        AS revenue_share_pct,
    high_value_customers,
    round(avg_paid_orders, 1) AS avg_paid_orders,
    round(avg_days_since_last_order, 0) AS avg_days_since_last_order,
    CASE segment
        WHEN 'Champions' THEN 'Reward them: early access to new beans, ask for referrals'
        WHEN 'Loyal' THEN 'Offer a subscription or loyalty perk before they drift'
        WHEN 'Returning' THEN 'Push the third order: bundle or subscription trial'
        WHEN 'New' THEN 'Onboard: brewing guide, second-order voucher within 30 days'
        WHEN 'Needs second order' THEN 'Time-limited second-order voucher'
        WHEN 'At risk' THEN 'Win back: personal message, restock alert on their usual beans'
        WHEN 'Hibernating' THEN 'Low-cost reactivation in seasonal campaigns only'
        ELSE 'Exclude from paid ads; newsletter only'
    END AS recommended_action
FROM scoped;

-- Customer health now, per city and for the company.
CREATE OR REPLACE VIEW analytics.customer_health AS
WITH base AS (
    SELECT
        coalesce(city, 'Unknown') AS city,
        paid_orders,
        last_paid_order_date_wib
    FROM analytics.customer_first_order
)

SELECT
    coalesce(city, 'All cities') AS city,
    grouping(city) = 1 AS is_company_total,
    count(*) FILTER (WHERE paid_orders >= 1) AS paying_customers,
    count(*) FILTER (
        WHERE last_paid_order_date_wib >= (now() AT TIME ZONE 'Asia/Jakarta')::date - 30
    ) AS active_customers_30d,
    count(*) FILTER (WHERE paid_orders >= 2) AS repeat_customers,
    round(
        100.0 * count(*) FILTER (WHERE paid_orders >= 2)
        / nullif(count(*) FILTER (WHERE paid_orders >= 1), 0), 1
    ) AS repeat_rate_pct
FROM base
GROUP BY GROUPING SETS ((city), ());

-- Every city once, plus 'All cities': the dimension a BI tool relates to each serving view's
-- city column, so one city filter drives a whole report (Power BI, Tableau relationships).
CREATE OR REPLACE VIEW analytics.dim_city AS
WITH cities AS (
    SELECT DISTINCT
        coalesce(city, 'Unknown') AS city,
        FALSE AS is_company_total
    FROM analytics.customer_first_order
    UNION ALL
    SELECT
        'All cities' AS city,
        TRUE AS is_company_total
)

SELECT
    city,
    is_company_total,
    row_number() OVER (ORDER BY is_company_total DESC, city ASC) AS sort_order
FROM cities;
