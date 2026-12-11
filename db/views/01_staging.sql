-- analytics schema, layer 1 of 3: staging. The only file that reads the app's public.* tables.
-- One view per app table: rename, cast, convert UTC to WIB, add agreed flags. No joins to
-- other app tables and no aggregates (order_items joins analytics.orders for its date only).
-- In Stage 2 each view here becomes a dbt staging model over the warehouse's raw tables.
--
-- Apply the three files in db/views/ in name order, on the PRIMARY, as a normal app migration;
-- the replica receives them automatically. Every view is CREATE OR REPLACE, so re-running is
-- safe. New columns go at the end of a view: CREATE OR REPLACE cannot reorder or rename columns.

CREATE SCHEMA IF NOT EXISTS analytics;

-- Orders with WIB dates and the agreed "paid" flag. Every revenue number starts here.
-- days_ago (0 = today in WIB) lets questions and BI tools filter "last N days" without
-- database-specific date maths.
CREATE OR REPLACE VIEW analytics.orders AS
SELECT
    o.id AS order_id,
    o.customer_id,
    o.status AS order_status,
    o.status = 'paid' AS is_paid,
    o.total_idr,
    o.created_at AS ordered_at,
    (o.created_at AT TIME ZONE 'Asia/Jakarta')::date AS order_date_wib,
    o.updated_at,
    (now() AT TIME ZONE 'Asia/Jakarta')::date - (o.created_at AT TIME ZONE 'Asia/Jakarta')::date AS days_ago
FROM public.orders AS o;

COMMENT ON VIEW analytics.orders IS
'One row per order. is_paid = status ''paid'' (see METRICS.md). Dates in WIB.';

-- Customers without personal data: the account city and sign-up day only.
CREATE OR REPLACE VIEW analytics.customers AS
SELECT
    c.id AS customer_id,
    c.city,
    (c.created_at AT TIME ZONE 'Asia/Jakarta')::date AS signup_date_wib
FROM public.customers AS c;

COMMENT ON VIEW analytics.customers IS
'One row per customer account. No email, phone or address: personal data stays out of BI tools.';

-- Order items with their order's date and paid flag, so units sold follow the paid-order rule.
CREATE OR REPLACE VIEW analytics.order_items AS
SELECT
    i.id AS order_item_id,
    i.order_id,
    o.order_date_wib,
    o.is_paid,
    i.sku,
    i.quantity,
    i.price_idr,
    i.quantity * i.price_idr AS line_total_idr,
    o.days_ago
FROM public.order_items AS i
INNER JOIN analytics.orders AS o ON i.order_id = o.order_id;

-- Stock on hand with the agreed low-stock threshold.
CREATE OR REPLACE VIEW analytics.stock_levels AS
SELECT
    warehouse_id,
    sku,
    on_hand,
    on_hand < 20 AS is_low_stock,
    updated_at,
    (updated_at AT TIME ZONE 'Asia/Jakarta')::timestamp(0) AS updated_at_wib
FROM public.stock_levels;
