# Manual exports

Two numbers are not in the app database yet: payment settlements (Midtrans) and ad spend (Google Ads). Until they hurt enough to automate (Stage 2), the analyst exports them by hand every **Monday before 10:00 WIB**.

| Source | Where to export | Columns to keep | Sheet tab |
| --- | --- | --- | --- |
| Midtrans | Dashboard → Transactions → filter last week, status `settlement` and `refund` → Download CSV | see `midtrans_settlements_template.csv` | `midtrans_raw` |
| Google Ads | Reports → Campaigns → Day, last 7 days → Download CSV | see `google_ads_spend_template.csv` | `ads_raw` |

## Rules

- **Name files** `<source>_<YYYY-MM-DD of Monday>.csv`, for example `google_ads_2026-12-07.csv`, and keep them in the shared Drive folder `Data / Exports`. Never edit an export after download; fix things in the Sheet.
- **Paste, don't retype.** Paste the CSV below the last row of the raw tab. The `weekly_roas` tab reads the raw tabs with formulas.
- **Personal data stays out.** Delete customer name, email and phone columns before pasting.
- **Reconcile monthly.** On the first Monday of each month, finance compares Midtrans settlements with Metabase revenue for the previous month and writes the gap (partial refunds, fees) in the `reconciliation` tab.

## Signs this has to go (Stage 2)

- The weekly export takes more than an hour, or gets skipped.
- Someone needs daily ROAS instead of weekly.
- Finance and Metabase disagree on revenue by more than they can explain each month.
