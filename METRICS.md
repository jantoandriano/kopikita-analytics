# Metric definitions

These are the definitions everyone uses: founders, marketing, finance and ops. Each metric is implemented once, as a view in the `analytics` schema (`db/01_analytics_views.sql`). To change a definition, change this file and the view in the same pull request, and tag the metric's owner.

All dates are in **WIB (Asia/Jakarta)**. All money is in **IDR**, including tax, excluding shipping.

| Metric | Definition | View | Owner |
| --- | --- | --- | --- |
| **Paid order** | An order whose status is `paid`. Pending, cancelled and refunded orders are not paid orders. | `analytics.orders` (`is_paid`) | Founder (ops) |
| **Revenue** | Sum of `total_idr` of paid orders, by the date the order was created. Fully refunded orders have status `refunded`, so they drop out automatically. | `analytics.daily_sales` | Founder (finance) |
| **Average order value (AOV)** | Revenue ÷ paid orders, for the same period. | `analytics.daily_sales` | Founder (finance) |
| **New customer** | A customer whose first paid order falls in the period. Sign-ups without a paid order do not count. | `analytics.customer_first_order` | Marketing |
| **Active customer (30d)** | A customer with at least one paid order in the last 30 days. | `analytics.customer_first_order` + `analytics.orders` | Marketing |
| **Repeat customer** | A customer with 2 or more paid orders, ever. | `analytics.customer_first_order` | Marketing |
| **Paying customers** | Distinct customers with at least one paid order in the period. Each customer has one account city, so city counts add up to the company count. | `analytics.monthly_sales_by_city` | Founder (finance) |
| **Orders per paying customer** | Paid orders ÷ paying customers, for the same period. | `analytics.revenue_drivers_monthly` | Founder (finance) |
| **Revenue drivers** | Revenue = Paying customers × Orders per paying customer × AOV. The change versus the previous month is split into one effect per driver with the log-mean (LMDI) method, so the three effects add up exactly to the change. Effects are rounded to whole rupiah; the AOV effect absorbs the rounding (under Rp 1). When a city had no revenue in one of the two months, the whole change counts as the paying-customers effect. Complete months only: the current month has no effects. | `analytics.revenue_drivers_monthly` | Founder (finance) |
| **Customer segment** | Every customer with a paid order, as of today (WIB), by days since their last paid order and paid orders ever, checked in this order: **Lost** over 180 days; **Champions** 3+ orders and ≤ 30 days; **Loyal** 3+ orders and ≤ 90 days; **Returning** 2 orders and ≤ 90 days; **New** 1 order and ≤ 30 days; **Needs second order** 1 order and ≤ 90 days; **At risk** 2+ orders and ≤ 180 days; **Hibernating** 1 order and ≤ 180 days. Fixed rules, not quintiles, so a customer only moves when their behaviour does. For charts, segments roll up into four groups: **Engaged** (Champions, Loyal, Returning), **New**, **Slipping** (Needs second order, At risk, Hibernating), **Lost**. | `analytics.customer_segments` | Marketing |
| **High-value customer** | A customer in the top 20% of paying customers by lifetime revenue (`percent_rank` ≥ 0.8; ties share the flag). | `analytics.customer_segments` | Marketing |
| **Cancellation rate** | Orders created in the period whose status is now `cancelled` ÷ all orders created in the period (any status). Pending and refunded shares are computed the same way. Status is current, so the latest days still move as pending orders get paid or cancelled. | `analytics.order_outcomes_daily` | Founder (ops) |
| **Units sold** | Sum of `quantity` on order items of paid orders. | `analytics.order_items` | Ops |
| **Low stock** | A SKU in a warehouse with fewer than 20 units on hand. | `analytics.stock_levels` | Ops |

## Known limits (accepted for now)

- **Partial refunds** happen in Midtrans and are not in the app database. Revenue here is before partial refunds. Finance reconciles them monthly from the Midtrans export.
- **History:** the app overwrites an order's status. We can see what an order looks like now, not what it looked like last week.
- **Ad spend** is not in the database. ROAS is calculated weekly in Google Sheets from the manual export.

When any of these becomes a weekly problem, it is a Stage 2 signal (see `docs/runbook.md`).
