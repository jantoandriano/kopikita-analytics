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

-- Stock on hand with the agreed low-stock threshold.
CREATE OR REPLACE VIEW analytics.stock_levels AS
SELECT
    warehouse_id,
    sku,
    on_hand,
    on_hand < 20 AS is_low_stock,
    updated_at
FROM public.stock_levels;
