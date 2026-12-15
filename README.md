# KopiKita analytics: tested metrics and dashboards on a read replica

KopiKita is a pretend Indonesian coffee e-commerce company with about 10 staff and one analyst. This repo is its whole Stage 1 data setup: no warehouse and no pipelines, just Postgres views on a read replica, Metabase on top, and a monthly PDF. It answers the founders' questions with numbers that are defined once, tested in CI and the same in any BI tool.

![C Level Dashboard: six KPI tiles comparing November with October, the revenue bridge and monthly revenue](docs/images/c_level_dashboard.jpg)

> **About the data.** The numbers come from the public [Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce) Brazilian e-commerce dataset (CC BY-NC-SA 4.0), about 98k real orders, mapped onto KopiKita's schema: Brazilian states become Indonesian cities, prices are converted to rupiah and dates are shifted to end this week. The patterns are real; they are not KopiKita facts. The figures below are a snapshot from 11 December 2026: month figures use complete months, segments are as of that day.

## What this project shows

| | |
| --- | --- |
| **Questions answered, with recommendations** | Four C-level questions, each answered as question → method → result → recommendation ([below](#case-study-four-questions-from-the-c-level)) |
| **One definition per metric** | 20 metrics defined in [`METRICS.md`](METRICS.md) and implemented once as Postgres views. Every dashboard reads those views |
| **Numbers proven in CI** | 28 data tests ([`tests/sql/`](tests/sql/)): 14 invariants that must hold on any data and 14 golden tests with independently computed answers. Five bugs planted on purpose, from a timezone slip to a dropped formula term, were all caught ([proof](https://github.com/jantoandriano/kopikita-analytics/pull/5)) |
| **BI-agnostic** | Every ratio, share and growth rate lives in the views; dashboard queries only select and filter, and a test enforces it. Tableau or Power BI get the same numbers with their own read-only role ([`docs/bi_tools.md`](docs/bi_tools.md)) |
| **Everything in Git** | Queries, metric views and the five dashboards (as id-free JSON). `make demo` builds the full stack from a fresh clone in about a minute |
| **Safe by design** | Metabase reads a replica as a read-only role: views only, no personal data, 60 s query limit. CI proves the role cannot read customer emails |

## Case study: four questions from the C-level

### 1. "Revenue jumped 43% in November. Why?"

- **Method.** Revenue = paying customers × orders per customer × average order value (AOV). The month-over-month change is split into one effect per driver with the log-mean (LMDI) decomposition, so the three effects add up exactly to the change, with no unexplained remainder.
- **Result.** November revenue was Rp 3.23 B, up Rp 970 M (+42.8%) on October. **90% of the increase came from more paying customers** (+Rp 877 M), 9% from larger orders (+Rp 85 M), and orders per customer barely moved (+Rp 8 M). 97% of November's paying customers were buying for the first time. The two months before fell for different reasons: September (−24%) lost customers, October (−11%) lost order value.
- **Recommendation.** November's growth came from new customers, not loyalty. The data does not say what brought them in: there is no marketing data here, so check campaigns and promotions for that month before crediting one. Either way, the next step is to bring those first-time buyers back (see question 3).

### 2. "Which cities matter, and is the growth broad?"

![Revenue drivers dashboard filtered to Malang: most of the city's November growth came from average order value](docs/images/revenue_bridge_malang.jpg)

- **Method.** The same decomposition per city, on the account city of each customer, plus a 30-day city scorecard (revenue, growth, share, AOV, active and new customers, repeat rate).
- **Result.** Jakarta brought in 39% of November revenue; Jakarta, Bandung and Surabaya together 61%. All 13 cities grew in November (+13.5% to +122%), mostly for the company's reason: more customers. **Malang is the exception: +122%, of which 78% came from larger orders**, not more customers.
- **Recommendation.** Treat Malang's jump as a few large baskets until proven otherwise: check which products drove it before planning stock or marketing around it. Keep the city budget weighted to the three big cities, which hold most of the revenue and grow with the company.

![City performance: the 30-day scorecard for all 13 cities](docs/images/city_performance.jpg)

### 3. "Do customers come back?"

![Customer health by city: Engaged, New, Slipping and Lost shares per city, next to the segment rules](docs/images/customer_health_by_city.jpg)

- **Method.** Each paying customer gets one segment from fixed rules on days since their last paid order and paid orders ever (Champions, Loyal, Returning, New, Needs second order, At risk, Hibernating, Lost). Fixed rules instead of RFM quintiles: with 97% one-time buyers, quintiles would split identical customers at random. High value = top 20% by lifetime revenue.
- **Result.** Only **3.0% of customers have ever ordered twice** (1.6–3.4% across cities). 58% are Lost (no order in six months), 34% are Slipping, and just 0.7% are Engaged. The largest group still within reach: **10,908 customers who bought once 1–3 months ago** ("Needs second order").
- **Recommendation.** Retention, not acquisition, is the growth lever. Send the "Needs second order" group a time-limited second-order voucher, and give the 200 highest-value slipping customers (the win-back list) a personal offer. Measure success as the repeat rate, now 3.0%.

### 4. "Are we losing orders after checkout?"

- **Method.** For orders created in a period, the share now paid, pending, cancelled or refunded, per month and per city.
- **Result.** Cancellations are rare but rising: 0.38% of orders in September, 0.62% in October, 1.09% in November, about one in 90 orders.
- **Recommendation.** Not yet a revenue problem, but it nearly tripled in two months. Find the cause (payment failures, stock-outs or changes of mind need different fixes) before it grows; the Operations dashboard shows it per city.

**What the data cannot answer yet:** delivery city (only the account city is stored), ad spend and return on it (Google Ads is a manual export), margins (no product costs), and an order's status on a past date (the app overwrites it). [`docs/SCHEMA.md`](docs/SCHEMA.md) lists these limits; [`docs/runbook.md`](docs/runbook.md) says when they justify a Stage 2 warehouse.

## Run it yourself

```bash
cp .env.example .env
make install
make demo        # Postgres + Metabase, first-time setup, every question and dashboard
```

Add `OLIST_DIR=<folder with the Olist CSVs>` for the realistic data shown above; without it, a small dummy dataset is used. Requirements, daily commands and running without `make` (Windows) are in the [team guide](docs/team_guide.md#run-locally).

To put the demo online with public dashboard links (one small VM, HTTPS, nightly data refresh), see [`deploy/demo/`](deploy/demo/README.md).

## How it fits together

```
App Postgres (primary) ──streaming replication──▶ Read replica ──┬──▶ Metabase ──▶ dashboards
          ▲                                             ▲        └──▶ reports/ ──▶ monthly executive PDF
   analytics.* views                           read-only role `metabase_ro`
   (one definition per metric)                 (60 s statement timeout)
```

| Read this | For |
| --- | --- |
| [`METRICS.md`](METRICS.md) | What every number means |
| [`HOW_IT_WORKS.md`](HOW_IT_WORKS.md) | Data flow, guardrails, sync and CI internals |
| [`docs/SCHEMA.md`](docs/SCHEMA.md) | Tables, views, joins and what the data cannot answer |
| [`docs/stage2_gcp.md`](docs/stage2_gcp.md) | Design for a BigQuery warehouse: when it is worth it, cost, migration plan. Not built |
| [`docs/team_guide.md`](docs/team_guide.md) | Rules, folder map, local commands, production setup |
| [`docs/runbook.md`](docs/runbook.md) | What to do when something breaks |

## License

The code is under the [MIT License](LICENSE). The Olist data is not in this repo (download it from Kaggle) and stays under [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/); the screenshots in `docs/images/` show figures derived from it and are shared under the same licence.
