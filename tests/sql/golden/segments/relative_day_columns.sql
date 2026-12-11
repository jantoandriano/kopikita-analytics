-- test: days_ago on daily_sales and days_since_first_order match the fixture's "N days before today"
-- Expected values are the N used in fixture.sql: paid orders only, two paid orders 60 days ago
-- (customers 2 and 5), customer 13 never paid, customer 14's refund 9 days ago does not count.
WITH expected_days (days_ago, paid_orders) AS (
    VALUES
        (2, 1), (3, 1), (5, 1), (8, 1), (10, 1), (20, 1), (25, 1), (30, 1), (31, 1), (45, 1),
        (50, 1), (60, 2), (70, 1), (100, 1), (120, 1), (150, 1), (180, 1), (181, 1), (200, 1)
),

actual_days AS (
    SELECT
        days_ago,
        paid_orders
    FROM analytics.daily_sales
),

expected_customers (customer_id, days_since_first_order) AS (
    VALUES
        (1, 25), (2, 70), (3, 45), (4, 3), (5, 60), (6, 150), (7, 100), (8, 200), (9, 30),
        (10, 31), (11, 180), (12, 181), (13, NULL), (14, 8)
),

actual_customers AS (
    SELECT
        customer_id,
        days_since_first_order
    FROM analytics.customer_first_order
)

(SELECT
    'day missing or different' AS problem,
    days_ago::text AS row_key,
    paid_orders::text AS detail
FROM expected_days
EXCEPT
SELECT
    'day missing or different',
    days_ago::text,
    paid_orders::text
FROM actual_days)
UNION ALL
(SELECT
    'unexpected day',
    days_ago::text,
    paid_orders::text
FROM actual_days
EXCEPT
SELECT
    'unexpected day',
    days_ago::text,
    paid_orders::text
FROM expected_days)
UNION ALL
(SELECT
    'customer missing or different',
    customer_id::text,
    coalesce(days_since_first_order::text, 'NULL')
FROM expected_customers
EXCEPT
SELECT
    'customer missing or different',
    customer_id::text,
    coalesce(days_since_first_order::text, 'NULL')
FROM actual_customers)
UNION ALL
(SELECT
    'unexpected customer',
    customer_id::text,
    coalesce(days_since_first_order::text, 'NULL')
FROM actual_customers
EXCEPT
SELECT
    'unexpected customer',
    customer_id::text,
    coalesce(days_since_first_order::text, 'NULL')
FROM expected_customers);
