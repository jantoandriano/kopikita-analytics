-- name: Low stock now
-- owner: ops
-- answers: Which SKUs need restocking, in which warehouse?
-- metric: Low stock (METRICS.md)
SELECT
    warehouse_id AS "Warehouse",
    sku AS "SKU",
    on_hand AS "Units on hand",
    (updated_at AT TIME ZONE 'Asia/Jakarta')::timestamp(0) AS "Last updated (WIB)"
FROM analytics.stock_levels
WHERE is_low_stock
ORDER BY on_hand, warehouse_id;
