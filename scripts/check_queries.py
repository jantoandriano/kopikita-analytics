"""Run every query in queries/ against a database, as the read-only Metabase role.

CI uses this so a typo, a renamed column or a missing grant fails the pull request
instead of the founders' dashboard. Each query runs inside a read-only transaction
with the same 60 s timeout production has.

Usage:
    python scripts/check_queries.py "postgresql://metabase_ro:localdev@localhost:5432/kopikita"
"""

from __future__ import annotations

import sys
import time
from pathlib import Path

import psycopg

ROOT = Path(__file__).resolve().parents[1]
SLOW_SECONDS = 5.0


def check(dsn: str) -> int:
    failures = 0
    with psycopg.connect(dsn, autocommit=False) as conn:
        for path in sorted((ROOT / "queries").glob("*.sql")):
            started = time.perf_counter()
            try:
                with conn.cursor() as cur:
                    cur.execute("SET TRANSACTION READ ONLY")
                    cur.execute("SET LOCAL statement_timeout = '60s'")
                    cur.execute(path.read_text())
                    rows = cur.fetchall()
                    columns = [d.name for d in cur.description]
                conn.rollback()
            except psycopg.Error as exc:
                conn.rollback()
                failures += 1
                print(f"FAIL  {path.name}: {str(exc).strip().splitlines()[0]}")
                continue

            seconds = time.perf_counter() - started
            flag = "SLOW" if seconds > SLOW_SECONDS else "ok  "
            print(f"{flag}  {path.name:<28} {len(rows):>4} rows  {seconds:5.2f}s  {columns}")

    print(f"\n{failures} failing quer{'y' if failures == 1 else 'ies'}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(check(sys.argv[1]))
