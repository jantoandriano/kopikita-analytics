-- Golden scenario "segments": one customer per segment, plus the rule boundaries.
-- Order dates are N days before today (WIB) at noon, so the expected segments never go stale.

CREATE FUNCTION pg_temp.days_ago(n int) RETURNS timestamptz
LANGUAGE sql AS $$
    SELECT (((now() AT TIME ZONE 'Asia/Jakarta')::date - n) + time '12:00') AT TIME ZONE 'Asia/Jakarta'
$$;

INSERT INTO customers (id, email, city, created_at)
SELECT
    g,
    's' || g || '@example.test',
    'Jakarta',
    pg_temp.days_ago(400)
FROM generate_series(1, 14) AS g;

INSERT INTO orders (customer_id, status, total_idr, created_at) VALUES
    -- 1 Champions: 3 paid, last 5 days ago. Lifetime 600,000 (rank 1, high value)
    (1, 'paid', 200000, pg_temp.days_ago(5)),
    (1, 'paid', 200000, pg_temp.days_ago(20)),
    (1, 'paid', 200000, pg_temp.days_ago(25)),
    -- 2 Loyal: 3 paid, last 50 days ago. Lifetime 450,000 (rank 3, high value)
    (2, 'paid', 150000, pg_temp.days_ago(50)),
    (2, 'paid', 150000, pg_temp.days_ago(60)),
    (2, 'paid', 150000, pg_temp.days_ago(70)),
    -- 3 Returning: 2 paid, last 10 days ago. Lifetime 200,000 (rank 4, not high value)
    (3, 'paid', 100000, pg_temp.days_ago(10)),
    (3, 'paid', 100000, pg_temp.days_ago(45)),
    -- 4 New: 1 paid, 3 days ago
    (4, 'paid', 50000, pg_temp.days_ago(3)),
    -- 5 Needs second order: 1 paid, 60 days ago
    (5, 'paid', 60000, pg_temp.days_ago(60)),
    -- 6 At risk: 2 paid, last 120 days ago. Lifetime 500,000 (rank 2, high value)
    (6, 'paid', 250000, pg_temp.days_ago(120)),
    (6, 'paid', 250000, pg_temp.days_ago(150)),
    -- 7 Hibernating: 1 paid, 100 days ago
    (7, 'paid', 70000, pg_temp.days_ago(100)),
    -- 8 Lost: 1 paid, 200 days ago
    (8, 'paid', 80000, pg_temp.days_ago(200)),
    -- Boundaries: 30 days is still New, 31 is not; 180 is still Hibernating, 181 is Lost
    (9, 'paid', 40000, pg_temp.days_ago(30)),
    (10, 'paid', 45000, pg_temp.days_ago(31)),
    (11, 'paid', 55000, pg_temp.days_ago(180)),
    (12, 'paid', 65000, pg_temp.days_ago(181)),
    -- 13 has only a cancelled order: not a paying customer, so no segment
    (13, 'cancelled', 90000, pg_temp.days_ago(10)),
    -- 14: 2 paid + 1 refunded. The refund does not count: Returning, not Champions
    (14, 'paid', 30000, pg_temp.days_ago(2)),
    (14, 'paid', 30000, pg_temp.days_ago(8)),
    (14, 'refunded', 30000, pg_temp.days_ago(9));
