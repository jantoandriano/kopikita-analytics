-- test: "Active customer (30d)" and the segments agree on the 30-day boundary (30 in, 31 out)
SELECT
    c.customer_id,
    c.last_paid_order_date_wib,
    s.segment
FROM analytics.customer_first_order AS c
INNER JOIN analytics.customer_segments AS s ON c.customer_id = s.customer_id
WHERE
    (c.last_paid_order_date_wib >= (now() AT TIME ZONE 'Asia/Jakarta')::date - 30)
    <> (s.days_since_last_order <= 30);
