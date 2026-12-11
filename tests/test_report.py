"""The monthly PDF follows the same rules as the saved questions: it reads analytics views
only, computes no metric in SQL, and uses no database-specific SQL. Every number it shows comes
from a view, so it matches Metabase and any other BI tool."""

import re
from pathlib import Path

from test_sync_questions import ENGINE_SPECIFIC, METRIC_MATHS, strip_comments_and_strings

ROOT = Path(__file__).resolve().parents[1]
REPORT = ROOT / "reports" / "build_exec_report.py"


def report_queries() -> list[str]:
    """Every SQL string in the report: the triple-quoted literals that read a table."""
    source = REPORT.read_text(encoding="utf-8")
    strings = re.findall(r'"""(.*?)"""|"(SELECT [^"]*)"', source, re.S)
    return [a or b for a, b in strings if re.search(r"\bFROM\b", a or b)]


def test_report_has_queries_to_check():
    assert len(report_queries()) >= 10


def test_report_reads_only_analytics_views():
    for sql in report_queries():
        tables = re.findall(r"\b(?:FROM|JOIN)\s+([\w.]+)", sql)
        assert tables, sql
        for table in tables:
            assert table.startswith("analytics."), f"report reads {table}: use an analytics view"


def test_report_sql_is_thin_and_portable():
    for sql in report_queries():
        # %(name)s parameters are psycopg placeholders, not SQL.
        body = strip_comments_and_strings(re.sub(r"%\(\w+\)s", "?", sql))
        maths = METRIC_MATHS.findall(body)
        assert not maths, f"report computes {maths} in SQL: move it into a view\n{sql}"
        specific = ENGINE_SPECIFIC.findall(body)
        assert not specific, f"report uses {specific}: filter on view columns instead\n{sql}"
