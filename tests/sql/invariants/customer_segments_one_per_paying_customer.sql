-- test: customer_segments has exactly one row per paying customer, with a known segment and group
WITH paying AS (
    SELECT customer_id
    FROM analytics.customer_first_order
    WHERE paid_orders > 0
),

counted AS (
    SELECT
        customer_id,
        count(*) AS row_count,
        bool_and(
            segment IN (
                'Champions', 'Loyal', 'Returning', 'New',
                'Needs second order', 'At risk', 'Hibernating', 'Lost'
            )
            AND segment_group IN ('Engaged', 'New', 'Slipping', 'Lost')
        ) AS known_labels
    FROM analytics.customer_segments
    GROUP BY customer_id
)

SELECT
    coalesce(p.customer_id, c.customer_id) AS customer_id,
    c.row_count,
    c.known_labels,
    p.customer_id IS NOT NULL AS is_paying
FROM paying AS p
FULL JOIN counted AS c ON p.customer_id = c.customer_id
WHERE
    p.customer_id IS NULL
    OR c.customer_id IS NULL
    OR c.row_count <> 1
    OR NOT c.known_labels;
