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
        sum(paid_orders) AS paid_orders,
        sum(pending_orders) AS pending_orders,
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
        d.months_ago,
        round(100.0 * (o.orders_created - o.paid_orders) / nullif(o.orders_created, 0), 2) AS not_paid_pct,
        round(100.0 * (o.pending_orders + o.cancelled_orders) / nullif(o.orders_created, 0), 2)
            AS pending_or_cancelled_pct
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
    months_ago,
    -- Share of the month's orders that did not become revenue (any status but paid), and the
    -- part still recoverable or lost before payment (pending + cancelled). Same basis as the
    -- cancellation rate: orders created in the month, by their status today.
    not_paid_pct,
    pending_or_cancelled_pct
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

-- ---------------------------------------------------------------------------------------------
-- Monthly report views: everything the executive PDF (reports/build_exec_report.py) shows, so
-- the report only selects and formats. Month-grain views use revenue_drivers_monthly's company
-- rows as the month calendar (every month from the first sale to the current one).
-- ---------------------------------------------------------------------------------------------

-- Every calendar day from the first sale to today, days without sales as zero, with the trailing
-- 7-day average (the first 6 days of history average the days there are).
CREATE OR REPLACE VIEW analytics.daily_revenue_trend AS
WITH calendar AS (
    SELECT d::date AS order_date_wib
    FROM generate_series(
        (SELECT min(order_date_wib) FROM analytics.daily_sales),
        (now() AT TIME ZONE 'Asia/Jakarta')::date,
        interval '1 day'
    ) AS d
),

filled AS (
    SELECT
        c.order_date_wib,
        coalesce(s.paid_orders, 0) AS paid_orders,
        coalesce(s.revenue_idr, 0) AS revenue_idr
    FROM calendar AS c
    LEFT JOIN analytics.daily_sales AS s ON c.order_date_wib = s.order_date_wib
)

SELECT
    order_date_wib,
    date_trunc('month', order_date_wib)::date AS month_start,
    paid_orders,
    revenue_idr,
    round(avg(revenue_idr) OVER (ORDER BY order_date_wib ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 0)
        AS revenue_7d_avg_idr,
    (now() AT TIME ZONE 'Asia/Jakarta')::date - order_date_wib AS days_ago
FROM filled;

-- Average daily revenue per ISO weekday (1 = Monday) in each month, over every calendar day of
-- that weekday (days without sales count as zero), and how far above the month's weakest weekday.
CREATE OR REPLACE VIEW analytics.weekday_sales_monthly AS
WITH by_weekday AS (
    SELECT
        month_start,
        extract(ISODOW FROM order_date_wib)::int AS iso_weekday,
        count(*) AS calendar_days,
        sum(revenue_idr) AS revenue_idr
    FROM analytics.daily_revenue_trend
    GROUP BY month_start, extract(ISODOW FROM order_date_wib)::int
)

SELECT
    b.month_start,
    b.iso_weekday,
    b.calendar_days,
    b.revenue_idr,
    round(b.revenue_idr / b.calendar_days, 0) AS avg_daily_revenue_idr,
    round(
        100.0 * (
            (b.revenue_idr / b.calendar_days)
            / nullif(min(b.revenue_idr / b.calendar_days) OVER (PARTITION BY b.month_start), 0)
            - 1
        ),
        0
    ) AS pct_above_weakest_day,
    m.is_complete_month,
    m.months_ago
FROM by_weekday AS b
INNER JOIN analytics.revenue_drivers_monthly AS m
    ON b.month_start = m.month_start AND m.is_company_total;

-- Company customer health at the end of each month (the current month: today). Customers with a
-- paid order so far, repeat customers so far, and active customers: a paid order in the 30 days
-- before the as-of day, that day included (as Active customer (30d)).
CREATE OR REPLACE VIEW analytics.customer_health_monthly AS
WITH months AS (
    SELECT
        month_start,
        least(
            (month_start + interval '1 month' - interval '1 day')::date,
            (now() AT TIME ZONE 'Asia/Jakarta')::date
        ) AS as_of_date,
        is_complete_month,
        is_last_complete_month,
        months_ago
    FROM analytics.revenue_drivers_monthly
    WHERE is_company_total
),

paid AS (
    SELECT
        customer_id,
        order_date_wib,
        row_number() OVER (PARTITION BY customer_id ORDER BY order_date_wib, order_id) AS paid_order_number
    FROM analytics.orders
    WHERE is_paid
),

-- Customers whose first, and whose second, paid order fell in each month.
milestones AS (
    SELECT
        date_trunc('month', order_date_wib)::date AS month_start,
        count(*) FILTER (WHERE paid_order_number = 1) AS first_orders,
        count(*) FILTER (WHERE paid_order_number = 2) AS second_orders
    FROM paid
    WHERE paid_order_number <= 2
    GROUP BY date_trunc('month', order_date_wib)::date
),

active AS (
    SELECT
        m.month_start,
        count(DISTINCT p.customer_id) AS active_customers_30d
    FROM months AS m
    INNER JOIN paid AS p ON p.order_date_wib BETWEEN m.as_of_date - 30 AND m.as_of_date
    GROUP BY m.month_start
),

to_date AS (
    SELECT
        m.month_start,
        m.as_of_date,
        sum(coalesce(s.first_orders, 0)) OVER w AS paying_customers_to_date,
        sum(coalesce(s.second_orders, 0)) OVER w AS repeat_customers_to_date,
        coalesce(a.active_customers_30d, 0) AS active_customers_30d,
        m.is_complete_month,
        m.is_last_complete_month,
        m.months_ago
    FROM months AS m
    LEFT JOIN milestones AS s ON m.month_start = s.month_start
    LEFT JOIN active AS a ON m.month_start = a.month_start
    WINDOW w AS (ORDER BY m.month_start)
)

SELECT
    month_start,
    as_of_date,
    paying_customers_to_date,
    repeat_customers_to_date,
    round(100.0 * repeat_customers_to_date / nullif(paying_customers_to_date, 0), 1) AS repeat_rate_pct,
    active_customers_30d,
    round(100.0 * active_customers_30d / nullif(paying_customers_to_date, 0), 1) AS active_share_pct,
    is_complete_month,
    is_last_complete_month,
    months_ago
FROM to_date;

-- Orders created in each month by their status today, with each status's share of the month.
CREATE OR REPLACE VIEW analytics.order_status_monthly AS
WITH by_status AS (
    SELECT
        date_trunc('month', order_date_wib)::date AS month_start,
        order_status,
        count(*) AS orders,
        sum(total_idr) AS value_idr
    FROM analytics.orders
    GROUP BY date_trunc('month', order_date_wib)::date, order_status
)

SELECT
    b.month_start,
    b.order_status,
    b.orders,
    b.value_idr,
    round(100.0 * b.orders / sum(b.orders) OVER (PARTITION BY b.month_start), 2) AS share_pct,
    m.is_complete_month,
    m.months_ago
FROM by_status AS b
INNER JOIN analytics.revenue_drivers_monthly AS m
    ON b.month_start = m.month_start AND m.is_company_total;

-- Paid units and item revenue per SKU and month, next to the previous month (SKUs sold in only
-- one of the two months included), with the change and the share of the month's product sales.
CREATE OR REPLACE VIEW analytics.product_sales_monthly AS
WITH by_month AS (
    SELECT
        date_trunc('month', order_date_wib)::date AS month_start,
        sku,
        sum(quantity) AS units,
        sum(line_total_idr) AS revenue_idr
    FROM analytics.order_items
    WHERE is_paid
    GROUP BY date_trunc('month', order_date_wib)::date, sku
),

paired AS (
    SELECT
        coalesce(c.month_start, (p.month_start + interval '1 month')::date) AS month_start,
        coalesce(c.sku, p.sku) AS sku,
        coalesce(c.units, 0) AS units,
        coalesce(c.revenue_idr, 0) AS revenue_idr,
        coalesce(p.revenue_idr, 0) AS prev_revenue_idr
    FROM by_month AS c
    FULL OUTER JOIN by_month AS p
        ON c.sku = p.sku AND c.month_start = (p.month_start + interval '1 month')::date
)

SELECT
    s.month_start,
    s.sku,
    s.units,
    s.revenue_idr,
    s.prev_revenue_idr,
    round(100.0 * (s.revenue_idr / nullif(s.prev_revenue_idr, 0) - 1), 1) AS revenue_change_pct,
    round(100.0 * s.revenue_idr / nullif(sum(s.revenue_idr) OVER (PARTITION BY s.month_start), 0), 2)
        AS revenue_share_pct,
    m.is_complete_month,
    m.months_ago
FROM paired AS s
INNER JOIN analytics.revenue_drivers_monthly AS m
    ON s.month_start = m.month_start AND m.is_company_total;

-- Stock on hand with the sales pace: paid units over the last 30 days (today and the 29 days
-- before, all warehouses together, as orders have no warehouse) and the days that stock lasts.
CREATE OR REPLACE VIEW analytics.stock_outlook AS
WITH sold AS (
    SELECT
        sku,
        sum(quantity) AS units_sold_30d
    FROM analytics.order_items
    WHERE is_paid AND days_ago < 30
    GROUP BY sku
)

SELECT
    s.warehouse_id,
    s.sku,
    s.on_hand,
    s.is_low_stock,
    coalesce(v.units_sold_30d, 0) AS units_sold_30d,
    round(coalesce(v.units_sold_30d, 0) / 30.0, 2) AS units_per_day,
    -- Empty when the SKU sold nothing in 30 days: the stock does not run out at this pace.
    round(s.on_hand / (nullif(v.units_sold_30d, 0) / 30.0), 1) AS days_left
FROM analytics.stock_levels AS s
LEFT JOIN sold AS v ON s.sku = v.sku;
