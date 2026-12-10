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
    revenue_1 - revenue_0 - customers_effect_idr - frequency_effect_idr AS aov_effect_idr
FROM effects;

COMMENT ON VIEW analytics.revenue_drivers_monthly IS
'Monthly revenue split into customers x orders per customer x AOV, with LMDI effects. See METRICS.md.';

-- Stock on hand with the agreed low-stock threshold.
CREATE OR REPLACE VIEW analytics.stock_levels AS
SELECT
    warehouse_id,
    sku,
    on_hand,
    on_hand < 20 AS is_low_stock,
    updated_at
FROM public.stock_levels;
