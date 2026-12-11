-- Small copy of the app schema with fake data. Used by docker compose and CI.
-- Keep the table definitions in sync with the app's migrations.

CREATE TABLE IF NOT EXISTS customers (
    id           BIGSERIAL PRIMARY KEY,
    email        TEXT NOT NULL,
    phone        TEXT,
    address_line TEXT,
    city         TEXT,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS orders (
    id          BIGSERIAL PRIMARY KEY,
    customer_id BIGINT NOT NULL REFERENCES customers (id),
    status      TEXT NOT NULL CHECK (status IN ('pending', 'paid', 'refunded', 'cancelled')),
    total_idr   NUMERIC(14, 0) NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS order_items (
    id         BIGSERIAL PRIMARY KEY,
    order_id   BIGINT NOT NULL REFERENCES orders (id),
    sku        TEXT NOT NULL,
    quantity   INT NOT NULL,
    price_idr  NUMERIC(14, 0) NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS stock_levels (
    warehouse_id TEXT NOT NULL,
    sku          TEXT NOT NULL,
    on_hand      INT NOT NULL,
    updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (warehouse_id, sku)
);

-- 400 customers across 4 cities, signed up over the last 420 days.
INSERT INTO customers (email, city, created_at)
SELECT
    'customer' || g || '@example.com',
    (ARRAY['Jakarta', 'Bandung', 'Surabaya', 'Yogyakarta'])[1 + g % 4],
    now() - make_interval(days => 420 - (g % 420))
FROM generate_series(1, 400) AS g;

-- 6,000 orders over the last 400 days, mostly paid. Over a year, so CI always crosses a year
-- end (months_ago, year-over-year) and the 12- and 13-month questions get full data.
INSERT INTO orders (customer_id, status, total_idr, created_at)
SELECT
    1 + (g * 7) % 400,
    CASE WHEN g % 20 = 0 THEN 'refunded'
         WHEN g % 13 = 0 THEN 'cancelled'
         WHEN g % 11 = 0 THEN 'pending'
         ELSE 'paid' END,
    0,
    now() - make_interval(days => g % 400, hours => g % 24)
FROM generate_series(1, 6000) AS g;

-- 2-3 items per order from 6 SKUs, then set each order's total from its items.
INSERT INTO order_items (order_id, sku, quantity, price_idr)
SELECT
    o.id,
    (ARRAY['KOPI-SUSU-250', 'KOPI-HITAM-250', 'ARABICA-GAYO-500',
           'ROBUSTA-LAMPUNG-500', 'COLD-BREW-1L', 'DRIP-BAG-10'])[1 + (o.id + n) % 6],
    1 + (o.id + n) % 3,
    (ARRAY[45000, 38000, 120000, 95000, 65000, 55000])[1 + (o.id + n) % 6]
FROM orders AS o
CROSS JOIN generate_series(1, 2) AS n
UNION ALL
SELECT o.id, 'DRIP-BAG-10', 1, 55000 FROM orders AS o WHERE o.id % 3 = 0;

UPDATE orders AS o
SET total_idr = t.total
FROM (SELECT order_id, sum(quantity * price_idr) AS total FROM order_items GROUP BY order_id) AS t
WHERE t.order_id = o.id;

INSERT INTO stock_levels (warehouse_id, sku, on_hand) VALUES
    ('JKT-1', 'KOPI-SUSU-250', 120), ('JKT-1', 'KOPI-HITAM-250', 15),
    ('JKT-1', 'ARABICA-GAYO-500', 64), ('BDG-1', 'KOPI-SUSU-250', 40),
    ('BDG-1', 'COLD-BREW-1L', 8), ('SBY-1', 'DRIP-BAG-10', 210)
ON CONFLICT DO NOTHING;
