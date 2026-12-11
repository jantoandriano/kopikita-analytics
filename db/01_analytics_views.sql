-- analytics schema: the only thing Metabase may read.
-- Apply on the PRIMARY as a normal app migration; the replica receives it automatically.
-- Every view is idempotent (CREATE OR REPLACE), so the migration can be re-run safely.

CREATE SCHEMA IF NOT EXISTS analytics;

-- Orders with WIB dates and the agreed "paid" flag. Every revenue number starts here.
CREATE OR REPLACE VIEW analytics.orders AS
SELECT
    o.id AS order_id,
    o.customer_id,
    o.status AS order_status,
    o.status = 'paid' AS is_paid,
    o.total_idr,
    o.created_at AS ordered_at,
    (o.created_at AT TIME ZONE 'Asia/Jakarta')::date AS order_date_wib,
    o.updated_at
FROM public.orders AS o;

COMMENT ON VIEW analytics.orders IS
'One row per order. is_paid = status ''paid'' (see METRICS.md). Dates in WIB.';

-- Order items joined to their order, so units sold can follow the paid-order rule.
CREATE OR REPLACE VIEW analytics.order_items AS
SELECT
    i.id AS order_item_id,
    i.order_id,
    o.order_date_wib,
    o.is_paid,
    i.sku,
    i.quantity,
    i.price_idr,
    i.quantity * i.price_idr AS line_total_idr
FROM public.order_items AS i
INNER JOIN analytics.orders AS o ON i.order_id = o.order_id;

-- Revenue, paid orders and AOV per WIB day. The one revenue number.
CREATE OR REPLACE VIEW analytics.daily_sales AS
SELECT
    order_date_wib,
    count(*) AS paid_orders,
    sum(total_idr) AS revenue_idr,
    round(sum(total_idr) / count(*), 0) AS aov_idr
FROM analytics.orders
WHERE is_paid
GROUP BY order_date_wib;

-- Each customer's first and latest paid order, and how many they have.
CREATE OR REPLACE VIEW analytics.customer_first_order AS
SELECT
    c.id AS customer_id,
    c.city,
    (c.created_at AT TIME ZONE 'Asia/Jakarta')::date AS signup_date_wib,
    min(o.order_date_wib) AS first_paid_order_date_wib,
    max(o.order_date_wib) AS last_paid_order_date_wib,
    count(o.order_id) AS paid_orders
FROM public.customers AS c
LEFT JOIN analytics.orders AS o
    ON c.id = o.customer_id AND o.is_paid
GROUP BY c.id, c.city, c.created_at;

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
LEFT JOIN public.customers AS c ON o.customer_id = c.id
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
LEFT JOIN public.customers AS c ON o.customer_id = c.id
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
    month_start = (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date) - interval '1 month')::date AS is_last_complete_month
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

-- ---------------------------------------------------------------------------------------------
-- Serving views: the final numbers behind each dashboard, so any BI tool (Metabase, Tableau,
-- Power BI, the PDF report) only selects and filters. No ratio, share or growth is computed
-- outside this file. Views with a city column have one row per city plus an 'All cities' row
-- (is_company_total), so "the company" and "one city" are both a plain filter.
-- ---------------------------------------------------------------------------------------------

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
        d.is_last_complete_month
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
    is_last_complete_month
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
    row_number() OVER (ORDER BY is_company_total DESC, city) AS sort_order
FROM cities;

-- Stock on hand with the agreed low-stock threshold.
CREATE OR REPLACE VIEW analytics.stock_levels AS
SELECT
    warehouse_id,
    sku,
    on_hand,
    on_hand < 20 AS is_low_stock,
    updated_at
FROM public.stock_levels;
