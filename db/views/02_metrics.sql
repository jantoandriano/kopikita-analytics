-- analytics schema, layer 2 of 3: metric views. Each view implements metrics from METRICS.md,
-- reading staging views (01_staging.sql) and other metric views only, never public.*.
-- In Stage 2 these become dbt intermediate and mart models.

-- Revenue, paid orders and AOV per WIB day. The one revenue number.
CREATE OR REPLACE VIEW analytics.daily_sales AS
SELECT
    order_date_wib,
    count(*) AS paid_orders,
    sum(total_idr) AS revenue_idr,
    round(sum(total_idr) / count(*), 0) AS aov_idr,
    days_ago
FROM analytics.orders
WHERE is_paid
GROUP BY order_date_wib, days_ago;

-- Each customer's first and latest paid order, and how many they have.
-- first_paid_week_start is the Monday of the first paid order's week; days_since_first_order
-- counts from today (WIB), like days_ago on orders.
CREATE OR REPLACE VIEW analytics.customer_first_order AS
SELECT
    c.customer_id,
    c.city,
    c.signup_date_wib,
    min(o.order_date_wib) AS first_paid_order_date_wib,
    max(o.order_date_wib) AS last_paid_order_date_wib,
    count(o.order_id) AS paid_orders,
    date_trunc('week', min(o.order_date_wib))::date AS first_paid_week_start,
    max(o.days_ago) AS days_since_first_order
FROM analytics.customers AS c
LEFT JOIN analytics.orders AS o
    ON c.customer_id = o.customer_id AND o.is_paid
GROUP BY c.customer_id, c.city, c.signup_date_wib;

COMMENT ON VIEW analytics.customer_first_order IS
'No email, phone or address: personal data stays out of Metabase.';

-- Orders created per WIB day and account city, split by their current status.
-- Rates over a period are ratios of sums (e.g. sum(cancelled_orders) / sum(orders_created)).
CREATE OR REPLACE VIEW analytics.order_outcomes_daily AS
SELECT
    o.order_date_wib,
    c.city,
    count(*) AS orders_created,
    count(*) FILTER (WHERE o.is_paid) AS paid_orders,
    count(*) FILTER (WHERE o.order_status = 'pending') AS pending_orders,
    count(*) FILTER (WHERE o.order_status = 'cancelled') AS cancelled_orders,
    count(*) FILTER (WHERE o.order_status = 'refunded') AS refunded_orders,
    coalesce(sum(o.total_idr) FILTER (WHERE o.order_status = 'cancelled'), 0) AS cancelled_value_idr
FROM analytics.orders AS o
LEFT JOIN analytics.customers AS c ON o.customer_id = c.customer_id
GROUP BY o.order_date_wib, c.city;

COMMENT ON VIEW analytics.order_outcomes_daily IS
'Order outcomes by WIB day and account city. Status is current, so recent days still move.';

-- Paid revenue, paid orders and paying customers per WIB month and account city.
-- A customer has one city, so summing paying_customers over cities gives the company count.
CREATE OR REPLACE VIEW analytics.monthly_sales_by_city AS
SELECT
    date_trunc('month', o.order_date_wib)::date AS month_start,
    c.city,
    count(DISTINCT o.customer_id) AS paying_customers,
    count(*) AS paid_orders,
    sum(o.total_idr) AS revenue_idr
FROM analytics.orders AS o
LEFT JOIN analytics.customers AS c ON o.customer_id = c.customer_id
WHERE o.is_paid
GROUP BY date_trunc('month', o.order_date_wib)::date, c.city;

-- Revenue = paying customers x orders per customer x AOV, and how much of the change versus
-- the previous month each driver explains (LMDI: the three effects add up to the change).
-- One row per month for the company (city = 'All cities') and per city.
CREATE OR REPLACE VIEW analytics.revenue_drivers_monthly AS
WITH by_city AS (
    SELECT
        month_start,
        coalesce(city, 'Unknown') AS city,
        paying_customers,
        paid_orders,
        revenue_idr
    FROM analytics.monthly_sales_by_city
),

scoped AS (
    SELECT
        month_start,
        coalesce(city, 'All cities') AS city,
        grouping(city) = 1 AS is_company_total,
        sum(paying_customers) AS paying_customers,
        sum(paid_orders) AS paid_orders,
        sum(revenue_idr) AS revenue_idr
    FROM by_city
    GROUP BY GROUPING SETS ((month_start, city), (month_start))
),

scopes AS (
    SELECT DISTINCT
        city,
        is_company_total
    FROM scoped
),

months AS (
    SELECT generate_series(min(month_start), max(month_start), interval '1 month')::date AS month_start
    FROM scoped
),

-- Every scope in every month, so a month without sales still compares with the one before.
grid AS (
    SELECT
        m.month_start,
        s.city,
        s.is_company_total
    FROM scopes AS s
    CROSS JOIN months AS m
),

paired AS (
    SELECT
        g.month_start,
        g.city,
        g.is_company_total,
        coalesce(s.paying_customers, 0) AS customers_1,
        coalesce(s.paid_orders, 0) AS orders_1,
        coalesce(s.revenue_idr, 0) AS revenue_1,
        lag(coalesce(s.paying_customers, 0)) OVER w AS customers_0,
        lag(coalesce(s.paid_orders, 0)) OVER w AS orders_0,
        lag(coalesce(s.revenue_idr, 0)) OVER w AS revenue_0,
        g.month_start < date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date)::date AS is_complete
    FROM grid AS g
    LEFT JOIN scoped AS s ON g.month_start = s.month_start AND g.city = s.city
    WINDOW w AS (PARTITION BY g.city ORDER BY g.month_start)
),

effects AS (
    SELECT
        *,
        CASE
            WHEN NOT is_complete OR revenue_0 IS NULL THEN NULL
            WHEN revenue_0 = 0 OR revenue_1 = 0 THEN revenue_1 - revenue_0
            ELSE round(
                -- log-mean weight L(R1, R0); equals R when both months are equal
                CASE
                    WHEN revenue_1 = revenue_0 THEN revenue_1
                    ELSE (revenue_1 - revenue_0) / (ln(revenue_1) - ln(revenue_0))
                END
                * ln(customers_1::numeric / customers_0), 0
            )
        END AS customers_effect_idr,
        CASE
            WHEN NOT is_complete OR revenue_0 IS NULL THEN NULL
            WHEN revenue_0 = 0 OR revenue_1 = 0 THEN 0
            ELSE round(
                CASE
                    WHEN revenue_1 = revenue_0 THEN revenue_1
                    ELSE (revenue_1 - revenue_0) / (ln(revenue_1) - ln(revenue_0))
                END
                * ln((orders_1::numeric / customers_1) / (orders_0::numeric / customers_0)), 0
            )
        END AS frequency_effect_idr
    FROM paired
)

SELECT
    month_start,
    city,
    is_company_total,
    is_complete AS is_complete_month,
    customers_1 AS paying_customers,
    orders_1 AS paid_orders,
    revenue_1 AS revenue_idr,
    round(orders_1::numeric / nullif(customers_1, 0), 3) AS orders_per_customer,
    round(revenue_1 / nullif(orders_1, 0), 0) AS aov_idr,
    revenue_0 AS prev_revenue_idr,
    CASE WHEN is_complete THEN revenue_1 - revenue_0 END AS revenue_change_idr,
    customers_effect_idr,
    frequency_effect_idr,
    -- The remainder, so the three effects add up to the change exactly after rounding.
    revenue_1 - revenue_0 - customers_effect_idr - frequency_effect_idr AS aov_effect_idr,
    CASE
        WHEN is_complete THEN round(100.0 * (revenue_1 - revenue_0) / nullif(revenue_0, 0), 1)
    END AS revenue_growth_pct,
    month_start = (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '1 month')::date
        AS is_last_complete_month,
    -- 0 = the current month, 1 = the last complete month, so "last N months" is a plain filter.
    (
        (extract(YEAR FROM (now() AT TIME ZONE 'Asia/Jakarta')::date) - extract(YEAR FROM month_start)) * 12
        + extract(MONTH FROM (now() AT TIME ZONE 'Asia/Jakarta')::date) - extract(MONTH FROM month_start)
    )::int AS months_ago,
    -- Revenue pace, current month only: revenue so far / days so far (today counts) x days in
    -- the month, and how that compares with the previous month.
    CASE WHEN NOT is_complete THEN (now() AT TIME ZONE 'Asia/Jakarta')::date - month_start + 1 END AS days_elapsed,
    CASE
        WHEN NOT is_complete
            THEN round(
                revenue_1 * ((month_start + interval '1 month')::date - month_start)
                / ((now() AT TIME ZONE 'Asia/Jakarta')::date - month_start + 1), 0
            )
    END AS projected_revenue_idr,
    CASE
        WHEN NOT is_complete
            THEN round(
                100.0 * (
                    revenue_1 * ((month_start + interval '1 month')::date - month_start)
                    / ((now() AT TIME ZONE 'Asia/Jakarta')::date - month_start + 1)
                    / nullif(revenue_0, 0) - 1
                ), 1
            )
    END AS projected_growth_pct
FROM effects;

COMMENT ON VIEW analytics.revenue_drivers_monthly IS
'Monthly revenue split into customers x orders per customer x AOV, with LMDI effects. See METRICS.md.';

-- One row per customer with a paid order: recency, frequency, lifetime revenue and segment,
-- as of today (WIB). Segment rules are fixed (see METRICS.md), not quintiles.
CREATE OR REPLACE VIEW analytics.customer_segments AS
WITH lifetime AS (
    SELECT
        customer_id,
        sum(total_idr) AS lifetime_revenue_idr
    FROM analytics.orders
    WHERE is_paid
    GROUP BY customer_id
),

scored AS (
    SELECT
        c.customer_id,
        c.city,
        c.first_paid_order_date_wib,
        c.last_paid_order_date_wib,
        (now() AT TIME ZONE 'Asia/Jakarta')::date - c.last_paid_order_date_wib AS days_since_last_order,
        c.paid_orders,
        l.lifetime_revenue_idr,
        percent_rank() OVER (ORDER BY l.lifetime_revenue_idr) >= 0.8 AS is_high_value
    FROM analytics.customer_first_order AS c
    INNER JOIN lifetime AS l ON c.customer_id = l.customer_id
),

segmented AS (
    SELECT
        *,
        CASE
            WHEN days_since_last_order > 180 THEN 'Lost'
            WHEN paid_orders >= 3 AND days_since_last_order <= 30 THEN 'Champions'
            WHEN paid_orders >= 3 AND days_since_last_order <= 90 THEN 'Loyal'
            WHEN paid_orders = 2 AND days_since_last_order <= 90 THEN 'Returning'
            WHEN paid_orders = 1 AND days_since_last_order <= 30 THEN 'New'
            WHEN paid_orders = 1 AND days_since_last_order <= 90 THEN 'Needs second order'
            WHEN paid_orders >= 2 THEN 'At risk'
            ELSE 'Hibernating'
        END AS segment
    FROM scored
)

SELECT
    customer_id,
    city,
    first_paid_order_date_wib,
    last_paid_order_date_wib,
    days_since_last_order,
    paid_orders,
    lifetime_revenue_idr,
    is_high_value,
    segment,
    -- Display order, best to worst.
    CASE segment
        WHEN 'Champions' THEN 1
        WHEN 'Loyal' THEN 2
        WHEN 'Returning' THEN 3
        WHEN 'New' THEN 4
        WHEN 'Needs second order' THEN 5
        WHEN 'At risk' THEN 6
        WHEN 'Hibernating' THEN 7
        ELSE 8
    END AS segment_rank,
    -- Four groups for charts, where eight segments are too many to tell apart.
    CASE
        WHEN segment IN ('Champions', 'Loyal', 'Returning') THEN 'Engaged'
        WHEN segment = 'New' THEN 'New'
        WHEN segment = 'Lost' THEN 'Lost'
        ELSE 'Slipping'
    END AS segment_group
FROM segmented;

COMMENT ON VIEW analytics.customer_segments IS
'Customer segments as of today. customer_id only: contact details stay in the app admin.';
