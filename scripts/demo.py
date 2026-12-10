"""One command from nothing to the full demo: `make demo` (local only).

`make demo` starts the stack with `docker compose up -d`, then this script:

1. Waits for Postgres (seed, views and read-only role are created on first start).
2. Optionally loads realistic data: set OLIST_DIR to the folder with the Olist CSV files.
   Without it, the small dummy data from db/dev_seed.sql is used.
3. Sets up Metabase. On a fresh instance it creates the local admin account
   (DEMO_ADMIN_EMAIL / DEMO_ADMIN_PASSWORD, see .env.example), connects the app database as
   metabase_ro and creates an API key for this run. On an instance that is already set up it
   uses METABASE_API_KEY from .env instead.
4. Syncs every question from queries/ and imports every dashboard from metabase/dashboards/.

Ports follow .env: APP_DB_PORT (default 5432) and METABASE_PORT (default 3000).
"""

from __future__ import annotations

import os
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

import psycopg
import requests

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "metabase"))

import dashboards  # noqa: E402
from sync_questions import Metabase, load_questions, sync  # noqa: E402

DB_PORT = os.environ.get("APP_DB_PORT", "5432")
ADMIN_DSN = f"postgresql://app:localdev@localhost:{DB_PORT}/kopikita"
RO_DSN = f"postgresql://metabase_ro:localdev@localhost:{DB_PORT}/kopikita"
MB_URL = f"http://localhost:{os.environ.get('METABASE_PORT', '3000')}"
# Local test account for a fresh local Metabase only. Override in .env.
ADMIN_EMAIL = os.environ.get("DEMO_ADMIN_EMAIL", "admin@kopikita.local")
ADMIN_PASSWORD = os.environ.get("DEMO_ADMIN_PASSWORD", "kopikita-demo-1")


def wait_for(check, what: str, timeout: int = 300) -> None:
    print(f"waiting for {what}...", end="", flush=True)
    deadline = time.monotonic() + timeout
    while True:
        try:
            if check():
                print(" ready")
                return
        except (psycopg.Error, requests.RequestException):
            pass
        if time.monotonic() > deadline:
            raise SystemExit(f"\n{what} not ready after {timeout}s: check `docker compose logs`")
        print(".", end="", flush=True)
        time.sleep(3)


def database_ready() -> bool:
    # Docker runs the init scripts before Postgres accepts TCP connections, so this also
    # means the views and the read-only role exist.
    with psycopg.connect(RO_DSN, connect_timeout=3) as conn:
        conn.execute("SELECT 1 FROM analytics.daily_sales LIMIT 1")
    return True


def metabase_ready() -> bool:
    return requests.get(f"{MB_URL}/api/health", timeout=5).json().get("status") == "ok"


def api_key_for(http: requests.Session) -> str:
    """An admin API key: created on a fresh Metabase, taken from .env otherwise."""
    props = http.get(f"{MB_URL}/api/session/properties", timeout=30).json()
    if props.get("has-user-setup"):
        key = os.environ.get("METABASE_API_KEY")
        if not key:
            raise SystemExit(
                "Metabase is already set up. Create an admin API key (Admin > Settings > "
                "Authentication > API keys) and put it in METABASE_API_KEY in .env."
            )
        print("Metabase already set up: using METABASE_API_KEY from .env")
        return key

    session = http.post(
        f"{MB_URL}/api/setup",
        json={
            "token": props["setup-token"],
            "user": {
                "first_name": "Demo",
                "last_name": "Admin",
                "email": ADMIN_EMAIL,
                "password": ADMIN_PASSWORD,
                "site_name": "KopiKita",
            },
            "prefs": {"site_name": "KopiKita", "site_locale": "en", "allow_tracking": False},
        },
        timeout=60,
    )
    session.raise_for_status()
    http.headers["X-Metabase-Session"] = session.json()["id"]
    print(f"created the local Metabase admin {ADMIN_EMAIL} (password: DEMO_ADMIN_PASSWORD)")

    groups = http.get(f"{MB_URL}/api/permissions/group", timeout=30).json()
    admin_group = next(g["id"] for g in groups if g["name"] == "Administrators")
    key = http.post(
        f"{MB_URL}/api/api-key",
        json={"name": f"make demo {datetime.now():%Y-%m-%d %H%M%S}", "group_id": admin_group},
        timeout=30,
    )
    key.raise_for_status()
    return key.json()["unmasked_key"]


def ensure_database(mb: Metabase, name: str) -> None:
    dbs = mb._call("GET", "/database")
    dbs = dbs["data"] if isinstance(dbs, dict) else dbs
    if any(db["name"] == name for db in dbs):
        return
    mb._call(
        "POST",
        "/database",
        json={
            "engine": "postgres",
            "name": name,
            # Metabase runs in Docker and reaches Postgres by its service name.
            "details": {
                "host": "app-db",
                "port": 5432,
                "dbname": "kopikita",
                "user": "metabase_ro",
                "password": "localdev",
                "ssl": False,
            },
        },
    )
    print(f"connected Metabase to the app database as metabase_ro ({name!r})")


def main() -> int:
    wait_for(database_ready, "Postgres")
    olist = os.environ.get("OLIST_DIR")
    if olist:
        loader = [sys.executable, str(ROOT / "scripts/load_olist.py"), olist, "--dsn", ADMIN_DSN]
        subprocess.run(loader, check=True)
    else:
        print("using the dummy data (set OLIST_DIR=<folder> for the realistic Olist data)")

    wait_for(metabase_ready, "Metabase", timeout=600)
    mb = Metabase(MB_URL, api_key_for(requests.Session()))

    config, questions = load_questions()
    ensure_database(mb, config["database"])
    sync(mb, config, questions)

    specs = dashboards.load_specs()
    problems = dashboards.validate(specs, set(config["questions"]))
    if problems:
        raise SystemExit("\n".join(problems))
    ids = dashboards.import_(mb, config, specs)

    print(
        f"\nDone. Open {MB_URL}/dashboard/{ids.get('c_level_dashboard', next(iter(ids.values())))}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
