-- test: stock_outlook counts paid units of the last 30 days and the days stock lasts, by hand
-- SKU-A: 3 (today) + 3 (29 days ago) = 6 units; 30 days ago and the cancelled order do not count.
--        6 / 30 = 0.20 a day. JKT-1 has 4: 4 / 0.2 = 20.0 days. BDG-1 has 25: 125.0 days.
-- SKU-B: 15 units today, 0.50 a day; none on hand, so 0.0 days.
-- SKU-C: no sales, 0.00 a day; days left is empty (it does not run out at this pace).
WITH expected (warehouse_id, sku, on_hand, is_low_stock, units_sold_30d, units_per_day, days_left) AS (
    VALUES
        ('JKT-1', 'SKU-A', 4, TRUE, 6, 0.20, 20.0),
        ('BDG-1', 'SKU-A', 25, FALSE, 6, 0.20, 125.0),
        ('JKT-1', 'SKU-B', 0, TRUE, 15, 0.50, 0.0),
        ('SBY-1', 'SKU-C', 5, TRUE, 0, 0.00, NULL)
),

actual AS (
    SELECT
        warehouse_id,
        sku,
        on_hand,
        is_low_stock,
        units_sold_30d,
        units_per_day,
        days_left
    FROM analytics.stock_outlook
)

(SELECT
    'missing or different' AS problem,
    *
FROM expected
EXCEPT
SELECT
    'missing or different',
    *
FROM actual)
UNION ALL
(SELECT
    'unexpected',
    *
FROM actual
EXCEPT
SELECT
    'unexpected',
    *
FROM expected);
