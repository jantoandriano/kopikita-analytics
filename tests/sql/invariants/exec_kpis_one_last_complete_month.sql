-- test: Exactly one month is flagged as the last complete month in exec_kpis_monthly (when there is history)
SELECT
    count(*) FILTER (WHERE is_last_complete_month) AS flagged_months,
    count(*) AS months
FROM analytics.exec_kpis_monthly
HAVING count(*) > 0 AND count(*) FILTER (WHERE is_last_complete_month) <> 1;
