-- test: No view in the analytics schema exposes email, phone or address columns
SELECT
    table_name,
    column_name
FROM information_schema.columns
WHERE
    table_schema = 'analytics'
    AND (column_name ILIKE '%email%' OR column_name ILIKE '%phone%' OR column_name ILIKE '%address%');
