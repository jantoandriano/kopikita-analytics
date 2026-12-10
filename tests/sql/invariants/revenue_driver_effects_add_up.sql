-- test: Revenue driver effects add up exactly to the revenue change (every month, company and cities)
SELECT
    month_start,
    city,
    revenue_change_idr,
    customers_effect_idr + frequency_effect_idr + aov_effect_idr AS sum_of_effects
FROM analytics.revenue_drivers_monthly
WHERE
    revenue_change_idr IS NOT NULL
    AND customers_effect_idr + frequency_effect_idr + aov_effect_idr IS DISTINCT FROM revenue_change_idr;
