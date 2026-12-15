# Public portfolio demo

Runs the whole project on one small VM so anyone can open the dashboards from a link, without
an account: the Olist data in a local Postgres, Metabase, its own Postgres and daily backup,
and Caddy for HTTPS.

This is **not** the production design. Production reads a replica of the real app database
([team guide, "Production setup"](../../docs/team_guide.md#production-setup-one-time)). Here a local
Postgres plays the app database, built from the same seed, views and read-only role as CI.

```
visitor ──https──> caddy ──> metabase ──metabase_ro──> app-db (Olist, no public port)
                     │          └──> metabase-db ──> backup (daily, 14 days)
       sign-in only from ADMIN_IPS      cron: refresh.sh (nightly) re-shifts the dates
```

## What you need

- A VM with **2 vCPU and 4 GB RAM** (Metabase alone takes about 2 GB; smaller free tiers do
  not run it), Docker with the Compose plugin, ports 80 and 443 open. A Hetzner CX22 or
  similar costs a few euros a month; check current prices.
- A domain or subdomain with an A record pointing at the VM.
- The Olist CSV files ([Kaggle](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce),
  CC BY-NC-SA 4.0: fine for a non-commercial portfolio, credit it where you show it).

## Set up (once)

1. **Get the code and data** on the VM:
   ```bash
   git clone https://github.com/<you>/kopikita-analytics /opt/kopikita-analytics
   # copy the extracted Olist CSVs to /opt/olist
   cd /opt/kopikita-analytics/deploy/demo
   cp .env.example .env    # fill in every value; secrets: openssl rand -base64 32
   ```
   Set `ADMIN_IPS` to your own IP **before** the first start: until the Metabase setup is done,
   whoever opens the site first could create the admin account.
2. **Start** the stack and load the data (about 15 s):
   ```bash
   docker compose up -d
   ./refresh.sh
   ```
3. **Set up Metabase** at `https://<DEMO_DOMAIN>` (from an `ADMIN_IPS` address), or through an
   SSH tunnel: `ssh -L 3000:127.0.0.1:3000 <vm>`, then `http://localhost:3000`. Create your
   admin account with a strong password. Add the database: PostgreSQL, display name
   **App replica** (must match `metabase/questions.yml`), host `app-db`, port `5432`,
   database `kopikita`, user `metabase_ro`, password `METABASE_RO_PASSWORD`.
4. **Push the questions and dashboards:** create an API key (Admin > Settings >
   Authentication > API keys, group Administrators), put it in `METABASE_API_KEY` in `.env`:
   ```bash
   ./sync.sh
   ```
5. **Share:** on each dashboard, Sharing > Create a public link (public sharing is already on).
   Put the links, with screenshots, in the main README.
6. **Keep the data fresh:** the loader shifts the Olist dates once, so the newest order lands in
   the current week. Without a reload, "last 30 days" slowly empties. Run it nightly:
   ```bash
   crontab -e
   # 03:00 WIB (20:00 UTC) every night
   0 20 * * * /opt/kopikita-analytics/deploy/demo/refresh.sh >> /var/log/kopikita-refresh.log 2>&1
   ```

## Updating

- **Questions or dashboards changed in Git:** `git pull && ./sync.sh`. To do it on every merge
  instead, set `vars.METABASE_URL` (`https://<DEMO_DOMAIN>`) and `secrets.METABASE_API_KEY` in
  GitHub and uncomment the `push` trigger in [`sync.yml`](../../.github/workflows/sync.yml).
  The API key works through Caddy from anywhere; `ADMIN_IPS` limits only password sign-in.
- **Views changed:** the init scripts run only on an empty database. Apply the changed file:
  `docker compose exec -T app-db psql -U app -d kopikita -v ON_ERROR_STOP=1 < ../../db/views/02_metrics.sql`
  (each file, in name order), or rebuild: `docker compose rm -sf app-db && docker volume rm
  kopikita-demo_app-db && docker compose up -d && ./refresh.sh`.

## Security

- **Visitors** use public links only: read-only, no account, nothing to edit. Their queries
  run as `metabase_ro`, which can read only the `analytics` views (no email, phone or address),
  cannot write, and stops after 60 s with at most 10 connections. A burst of visitors makes the
  demo slow; it cannot change data or reach the raw tables.
- **Sign-in** (`POST /api/session`, `/api/setup`) is blocked by Caddy except from `ADMIN_IPS`.
  If your IP changes, update `.env` and `docker compose up -d caddy`, or sign in through the
  SSH tunnel, which bypasses Caddy. Behind a proxy such as Cloudflare, Caddy sees the proxy's
  address instead of yours: leave `ADMIN_IPS` empty there and rely on the strong password.
- **No database port** is published; Metabase listens only on `127.0.0.1:3000` for the tunnel.

## Known limitation

The link line on each dashboard ("City performance · Revenue drivers · …") points to the
signed-in dashboard, so a visitor who clicks it lands on the sign-in page. List the five public
links in the README instead.

## Try it on your own machine first

Use another project name, so your local stack is untouched:

```bash
# .env: DEMO_DOMAIN=http://localhost, MB_SITE_URL=http://localhost:8088, HTTP_PORT=8088,
# HTTPS_PORT=8443, OLIST_DIR=<your Olist folder>, plus test passwords
export COMPOSE_PROJECT_NAME=kopikita-demotest
docker compose up -d && ./refresh.sh
# set up Metabase at http://127.0.0.1:3000 (or :8088), then ./sync.sh
docker compose --profile tools down -v --rmi local    # remove everything afterwards
```

`docker compose up -d` also starts the backup, which writes to `metabase/backups/` (git-ignored).
