-- Golden scenario "monthly": two complete months with hand-computed answers.
-- M1 = the month before last, M2 = the last complete month, both relative to today in WIB,
-- so the expected numbers in this folder's tests never go stale.

-- Timestamp for a day of the month `months_ago` months back, at a WIB clock time.
CREATE FUNCTION pg_temp.wib(months_ago int, day_of_month int, clock time) RETURNS timestamptz
LANGUAGE sql AS $$
    SELECT (
        (date_trunc('month', (now() AT TIME ZONE 'Asia/Jakarta')::date)
            - make_interval(months => months_ago))::date
        + (day_of_month - 1) + clock
    ) AT TIME ZONE 'Asia/Jakarta'
$$;

INSERT INTO customers (id, email, city, created_at) VALUES
    (1, 'c1@example.test', 'Jakarta', pg_temp.wib(3, 1, '09:00')),
    (2, 'c2@example.test', 'Jakarta', pg_temp.wib(3, 1, '09:00')),
    (3, 'c3@example.test', 'Bandung', pg_temp.wib(3, 1, '09:00')),
    (4, 'c4@example.test', 'Bandung', pg_temp.wib(3, 1, '09:00')),   -- only pending/refunded orders
    (5, 'c5@example.test', 'Surabaya', pg_temp.wib(3, 1, '09:00')),  -- never ordered
    (6, 'c6@example.test', NULL, pg_temp.wib(3, 1, '09:00'));        -- no city -> 'Unknown'

INSERT INTO orders (id, customer_id, status, total_idr, created_at) VALUES
    -- M1: revenue 300,000 from 2 paid orders by 2 customers; 1 cancelled order of 50,000
    (1, 1, 'paid', 100000, pg_temp.wib(2, 5, '10:00')),
    (2, 3, 'paid', 200000, pg_temp.wib(2, 10, '10:00')),
    (3, 1, 'cancelled', 50000, pg_temp.wib(2, 12, '10:00')),
    -- M2: revenue 700,000 from 5 paid orders by 4 customers; 1 pending, 1 refunded
    (4, 1, 'paid', 150000, pg_temp.wib(1, 3, '10:00')),
    (5, 2, 'paid', 100000, pg_temp.wib(1, 8, '10:00')),
    (6, 3, 'paid', 300000, pg_temp.wib(1, 15, '10:00')),
    (7, 3, 'paid', 100000, pg_temp.wib(1, 20, '10:00')),
    (8, 4, 'pending', 80000, pg_temp.wib(1, 21, '10:00')),
    (9, 4, 'refunded', 60000, pg_temp.wib(1, 22, '10:00')),
    -- 00:30 WIB on day 1 of M2 is still the last day of M1 in UTC: it must count in M2.
    (10, 6, 'paid', 50000, pg_temp.wib(1, 1, '00:30'));

-- Order 6 has two lines, so summing order totals across items would double count it.
INSERT INTO order_items (order_id, sku, quantity, price_idr) VALUES
    (1, 'KOPI-SUSU-250', 1, 100000),
    (2, 'ARABICA-GAYO-500', 1, 200000),
    (3, 'KOPI-HITAM-250', 1, 50000),
    (4, 'KOPI-SUSU-250', 1, 150000),
    (5, 'COLD-BREW-1L', 1, 100000),
    (6, 'ARABICA-GAYO-500', 2, 120000),
    (6, 'DRIP-BAG-10', 1, 60000),
    (7, 'KOPI-SUSU-250', 1, 100000),
    (8, 'DRIP-BAG-10', 1, 80000),
    (9, 'COLD-BREW-1L', 1, 60000),
    (10, 'KOPI-HITAM-250', 1, 50000);
