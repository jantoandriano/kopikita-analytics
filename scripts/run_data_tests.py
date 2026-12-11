"""Data tests: SQL files that return no rows when the numbers are right.

Two kinds, both in tests/sql/:

- invariants/*.sql: rules that hold on any data (effects add up to the change, cities add
  up to the company, one segment per paying customer...). They run against the database
  you point at: the dummy seed in CI, Olist or the dummy data locally.
- golden/<scenario>/: a tiny fixture.sql with hand-computed answers, and tests that compare
  the views with those answers. They catch a wrong formula, which invariants cannot. They
  run in a scratch database `<db>_golden` that is created and dropped here, so local data
  is never touched. Needs --admin-dsn (a user allowed to create databases).

Every test starts with `-- test: <what it checks>` and runs as the read-only role, in a
read-only transaction. A test fails if it returns any row; the first rows are printed.

Usage (or `make datatest`):
    python scripts/run_data_tests.py \
        --ro-dsn "postgresql://metabase_ro:localdev@localhost:5432/kopikita" \
        [--admin-dsn "postgresql://app:localdev@localhost:5432/kopikita"]
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

import psycopg
from psycopg import sql
from psycopg.conninfo import conninfo_to_dict, make_conninfo

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT / "tests" / "sql"
APP_TABLES = ("order_items", "orders", "stock_levels", "customers")
SHOW_ROWS = 5


def describe(path: Path) -> str:
    """The `-- test:` line of a test file."""
    lines = path.read_text().splitlines()
    first = lines[0] if lines else ""
    if not first.startswith("-- test:"):
        raise ValueError(f"{path.name}: first line must be `-- test: <what it checks>`")
    return first.removeprefix("-- test:").strip()


def data_test_files(folder: Path) -> list[Path]:
    return sorted(p for p in folder.glob("*.sql") if p.name != "fixture.sql")


def run_tests(conn: psycopg.Connection, paths: list[Path], label: str) -> int:
    failures = 0
    for path in paths:
        description = describe(path)
        try:
            with conn.cursor() as cur:
                cur.execute("SET TRANSACTION READ ONLY")
                cur.execute(path.read_text())
                rows = cur.fetchmany(SHOW_ROWS + 1)
                columns = [d.name for d in cur.description]
            conn.rollback()
        except psycopg.Error as exc:
            conn.rollback()
            failures += 1
            print(f"ERROR {label}/{path.stem}: {str(exc).strip().splitlines()[0]}")
            continue
        if rows:
            failures += 1
            print(f"FAIL  {label}/{path.stem}: {description}")
            print(f"      {columns}")
            for row in rows[:SHOW_ROWS]:
                print(f"      {row}")
            if len(rows) > SHOW_ROWS:
                print("      ...")
        else:
            print(f"ok    {label}/{path.stem}")
    return failures


def run_invariants(ro_dsn: str) -> int:
    with psycopg.connect(ro_dsn) as conn:
        return run_tests(conn, data_test_files(TESTS / "invariants"), "invariants")


def recreate_database(admin_dsn: str, name: str, create: bool) -> None:
    """Drop the scratch database (kicking out leftover sessions), and create it again if asked."""
    db = sql.Identifier(name)
    with psycopg.connect(admin_dsn, autocommit=True) as admin:
        admin.execute(sql.SQL("DROP DATABASE IF EXISTS {} WITH (FORCE)").format(db))
        if create:
            admin.execute(sql.SQL("CREATE DATABASE {}").format(db))


def run_golden(admin_dsn: str, ro_dsn: str) -> int:
    scratch = f"{conninfo_to_dict(admin_dsn).get('dbname', 'kopikita')}_golden"
    role = sql.Identifier(conninfo_to_dict(ro_dsn)["user"])
    failures = 0

    scratch_admin = make_conninfo(admin_dsn, dbname=scratch)
    recreate_database(admin_dsn, scratch, create=True)
    try:
        with psycopg.connect(scratch_admin, autocommit=True) as db:
            # The app schema comes from the CI seed, so fixtures follow the same contract.
            db.execute((ROOT / "db/dev_seed.sql").read_text())
            for views in sorted((ROOT / "db" / "views").glob("*.sql")):
                db.execute(views.read_text())
            grants = [
                "GRANT CONNECT ON DATABASE {db} TO {role}",
                "GRANT USAGE ON SCHEMA analytics TO {role}",
                "GRANT SELECT ON ALL TABLES IN SCHEMA analytics TO {role}",
            ]
            for grant in grants:
                db.execute(sql.SQL(grant).format(db=sql.Identifier(scratch), role=role))

        for scenario in sorted(p for p in (TESTS / "golden").iterdir() if p.is_dir()):
            # A fresh session per fixture, so its temporary helpers (pg_temp) cannot clash with
            # another scenario's.
            with psycopg.connect(scratch_admin, autocommit=True) as db:
                db.execute(f"TRUNCATE {', '.join(APP_TABLES)} RESTART IDENTITY CASCADE")
                db.execute((scenario / "fixture.sql").read_text())
            with psycopg.connect(make_conninfo(ro_dsn, dbname=scratch)) as ro:
                failures += run_tests(ro, data_test_files(scenario), f"golden/{scenario.name}")
    finally:
        recreate_database(admin_dsn, scratch, create=False)
    return failures


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--ro-dsn", required=True, help="read-only role; invariants run here")
    parser.add_argument("--admin-dsn", help="admin user; enables the golden tests in a scratch DB")
    args = parser.parse_args()

    failures = run_invariants(args.ro_dsn)
    if args.admin_dsn:
        failures += run_golden(args.admin_dsn, args.ro_dsn)
    else:
        print("(golden tests skipped: pass --admin-dsn to run them)")
    print(f"\n{failures} failing data test{'' if failures == 1 else 's'}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
