-- Golden scenario "recent": windows counted back from today. Sales pace and days of stock
-- left, and the 30-day active-customer boundary. Order dates are N days before today (WIB) at
-- noon, so the expected numbers never go stale. Order 1 is today, so the current month exists.

CREATE FUNCTION pg_temp.days_ago(n int) RETURNS timestamptz
LANGUAGE sql AS $$
    SELECT (((now() AT TIME ZONE 'Asia/Jakarta')::date - n) + time '12:00') AT TIME ZONE 'Asia/Jakarta'
$$;

INSERT INTO customers (id, email, city, created_at) VALUES
    (1, 'k1@example.test', 'Jakarta', pg_temp.days_ago(100)),
    (2, 'k2@example.test', 'Jakarta', pg_temp.days_ago(100)),  -- last paid order 30 days ago
    (3, 'k3@example.test', 'Jakarta', pg_temp.days_ago(100));  -- last paid order 31 days ago

INSERT INTO orders (id, customer_id, status, total_idr, created_at) VALUES
    (1, 1, 'paid', 100000, pg_temp.days_ago(0)),       -- today: inside the 30-day window
    (2, 1, 'paid', 100000, pg_temp.days_ago(29)),      -- oldest day inside the window
    (3, 1, 'paid', 100000, pg_temp.days_ago(30)),      -- one day too old: not counted
    (4, 1, 'cancelled', 100000, pg_temp.days_ago(1)),  -- not paid: not counted
    (5, 2, 'paid', 100000, pg_temp.days_ago(30)),      -- still active (30 days is inside)
    (6, 3, 'paid', 100000, pg_temp.days_ago(31));      -- no longer active

INSERT INTO order_items (order_id, sku, quantity, price_idr) VALUES
    (1, 'SKU-A', 3, 10000),
    (1, 'SKU-B', 15, 1000),
    (2, 'SKU-A', 3, 10000),
    (3, 'SKU-A', 30, 1000),
    (4, 'SKU-A', 9, 1000);

INSERT INTO stock_levels (warehouse_id, sku, on_hand) VALUES
    ('JKT-1', 'SKU-A', 4),   -- low stock, sells
    ('BDG-1', 'SKU-A', 25),  -- not low stock (20 or more)
    ('JKT-1', 'SKU-B', 0),   -- out of stock, sells
    ('SBY-1', 'SKU-C', 5);   -- low stock, no sales in 30 days
