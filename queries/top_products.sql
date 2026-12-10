-- name: Top products (last 30 days)
-- owner: ops
-- answers: Which SKUs sell the most, by units and by revenue?
-- metric: Units sold (METRICS.md)
SELECT
    sku AS "SKU",
    sum(quantity) AS "Units sold",
    sum(line_total_idr) AS "Item revenue (IDR)",
    count(DISTINCT order_id) AS "Orders"
FROM analytics.order_items
WHERE
    is_paid
    AND order_date_wib >= (now() AT TIME ZONE 'Asia/Jakarta')::date - 30
GROUP BY sku
ORDER BY "Units sold" DESC
LIMIT 20;
