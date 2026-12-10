"""Run every query in queries/ against a database, as the read-only Metabase role.

CI uses this so a typo, a renamed column or a missing grant fails the pull request
instead of the founders' dashboard. Each query runs inside a read-only transaction
with the same 60 s timeout production has.

Queries with dashboard filters (`[[AND city = {{city}}]]`) run twice: once with the
filter empty, as Metabase runs them when nothing is picked, and once with it filled.

Usage:
    python scripts/check_queries.py "postgresql://metabase_ro:localdev@localhost:5432/kopikita"
"""

from __future__ import annotations

import re
import sys
import time
from pathlib import Path

import psycopg

ROOT = Path(__file__).resolve().parents[1]
SLOW_SECONDS = 5.0
OPTIONAL = re.compile(r"\[\[(.*?)\]\]", re.DOTALL)
TAG = re.compile(r"\{\{\s*\w+\s*\}\}")
SAMPLE_VALUE = "'check'"


def render(sql: str, filtered: bool) -> str:
    """Turn Metabase filter syntax into plain SQL.

    Unfiltered drops every `[[ ... ]]` clause, as Metabase does when a filter is empty.
    Filtered keeps the clauses and fills each `{{filter}}` with a sample text value.
    """
    sql = OPTIONAL.sub(lambda m: m.group(1) if filtered else "", sql)
    return TAG.sub(SAMPLE_VALUE, sql)


def check(dsn: str) -> int:
    failures = 0
    with psycopg.connect(dsn, autocommit=False) as conn:
        for path in sorted((ROOT / "queries").glob("*.sql")):
            sql = path.read_text()
            variants = [(path.name, render(sql, filtered=False))]
            if TAG.search(sql):
                variants.append((f"{path.stem} (filtered)", render(sql, filtered=True)))
            for label, query in variants:
                failures += not run(conn, label, query)
    print(f"\n{failures} failing quer{'y' if failures == 1 else 'ies'}")
    return 1 if failures else 0


def run(conn: psycopg.Connection, label: str, query: str) -> bool:
    started = time.perf_counter()
    try:
        with conn.cursor() as cur:
            cur.execute("SET TRANSACTION READ ONLY")
            cur.execute("SET LOCAL statement_timeout = '60s'")
            cur.execute(query)
            rows = cur.fetchall()
            columns = [d.name for d in cur.description]
        conn.rollback()
    except psycopg.Error as exc:
        conn.rollback()
        print(f"FAIL  {label}: {str(exc).strip().splitlines()[0]}")
        return False

    seconds = time.perf_counter() - started
    flag = "SLOW" if seconds > SLOW_SECONDS else "ok  "
    print(f"{flag}  {label:<32} {len(rows):>4} rows  {seconds:5.2f}s  {columns}")
    return True


if __name__ == "__main__":
    sys.exit(check(sys.argv[1]))
