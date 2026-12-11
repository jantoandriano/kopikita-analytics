import re
from pathlib import Path

import pytest
from sync_questions import (
    card_payload,
    find_card_id,
    load_questions,
    parse_query_file,
    template_tags,
)

ROOT = Path(__file__).resolve().parents[1]


def test_every_query_has_a_header_and_a_display():
    _, questions = load_questions()
    assert {q.key for q in questions} >= {"daily_sales", "top_products", "low_stock"}
    for q in questions:
        assert q.name and q.owner
        assert f"source: queries/{q.key}.sql" in q.description


def test_queries_read_only_analytics_views():
    for path in (ROOT / "queries").glob("*.sql"):
        sql = path.read_text().lower()
        assert "public." not in sql, f"{path.name} reads a raw table; use analytics.* views"


def test_payload_is_a_native_question():
    q = parse_query_file(ROOT / "queries/daily_sales.sql", display="line")
    payload = card_payload(q, database_id=2, collection_id=7)
    assert payload["dataset_query"] == {
        "type": "native",
        "database": 2,
        "native": {"query": q.sql, "template-tags": {}},
    }
    assert payload["display"] == "line"
    assert payload["collection_id"] == 7


def test_filters_become_optional_text_tags_with_stable_ids():
    sql = "SELECT 1 WHERE TRUE [[AND a = {{city}}]] [[AND b = {{ city }}]]"
    tags = template_tags(sql)
    assert list(tags) == ["city"]
    assert tags["city"]["type"] == "text"
    assert tags["city"]["name"] == "city"
    assert tags["city"]["display-name"] == "City"
    # Same id on every sync, so dashboard filter wiring survives.
    assert tags["city"]["id"] == template_tags(sql)["city"]["id"]


def test_city_questions_can_be_filtered_by_city():
    _, questions = load_questions()
    by_key = {q.key: q for q in questions}
    for key in (
        "city_scorecard",
        "city_revenue_monthly",
        "city_order_outcomes",
        "revenue_bridge",
        "revenue_drivers_monthly",
        "revenue_change_by_city",
        "customer_segments",
        "customer_segments_by_city",
        "win_back_list",
    ):
        assert "city" in template_tags(by_key[key].sql), key


def test_existing_card_is_found_by_marker_not_name():
    cards = [
        {"id": 11, "name": "Old name", "description": "x\nsource: queries/daily_sales.sql"},
        {"id": 12, "name": "Daily sales", "description": "made by hand in the UI"},
    ]
    assert find_card_id(cards, "daily_sales") == 11
    assert find_card_id(cards, "top_products") is None


def test_missing_header_is_rejected(tmp_path):
    bad = tmp_path / "bad.sql"
    bad.write_text("-- name: Only a name\nSELECT 1;\n")
    with pytest.raises(ValueError, match="owner"):
        parse_query_file(bad)


# Metric maths that belongs in a view, not in a question (see "Serving views" in the views file).
METRIC_MATHS = re.compile(
    r"/|\bnullif\s*\(|\blag\s*\(|\blead\s*\(|\bln\s*\(|percent_rank|\bntile\s*\(", re.I
)


def strip_comments_and_strings(sql: str) -> str:
    sql = re.sub(r"--[^\n]*", "", sql)
    sql = re.sub(r'"(?:[^"]|"")*"', '""', sql)  # column labels like "Replica lag (seconds)"
    return re.sub(r"'(?:[^']|'')*'", "''", sql)


def test_questions_are_thin_so_any_bi_tool_gets_the_same_numbers():
    """Ratios, shares, growth and period comparisons live in analytics views. A question only
    selects, filters, sorts and adds up, so Tableau or Power BI reading the same views shows
    the same numbers as Metabase."""
    for path in sorted((ROOT / "queries").glob("*.sql")):
        body = strip_comments_and_strings(path.read_text())
        found = METRIC_MATHS.findall(body)
        assert not found, f"{path.name} computes {found}: move it into a view in db/views/"


def test_thin_check_catches_a_ratio():
    sql = (
        "-- a / b in a comment is fine\n"
        "SELECT '1/2' AS label, revenue / nullif(orders, 0) AS \"Lag (days)\" FROM t"
    )
    assert METRIC_MATHS.findall(strip_comments_and_strings(sql)) == ["/", "nullif("]


# Database-specific SQL that keeps a question from moving to another engine (BigQuery, Snowflake).
# Date windows come from view columns instead: days_ago, months_ago, is_last_complete_month.
ENGINE_SPECIFIC = re.compile(
    r"\bnow\s*\(|\bcurrent_date\b|\binterval\b|\bat\s+time\s+zone\b|::|\bdate_trunc\s*\("
    r"|\bbool_(?:or|and)\s*\(|\bgenerate_series\s*\(|\bfilter\s*\(\s*where\b|=\s*not\b",
    re.I,
)
# Checks the replica itself, so it is Postgres-only by nature; replaced in Stage 2.
ENGINE_SPECIFIC_ALLOWED = {"ops_replica_lag.sql"}


def test_questions_use_no_engine_specific_sql():
    """A question filters on view columns only, so moving to a warehouse means porting the
    views, not every dashboard. Column labels in double quotes are the one known exception."""
    for path in sorted((ROOT / "queries").glob("*.sql")):
        if path.name in ENGINE_SPECIFIC_ALLOWED:
            continue
        found = ENGINE_SPECIFIC.findall(strip_comments_and_strings(path.read_text()))
        assert not found, (
            f"{path.name} uses {found}: filter on a view column such as days_ago or months_ago"
        )


def test_engine_specific_check_catches_date_maths():
    sql = "SELECT 1 FROM t WHERE d >= (now() AT TIME ZONE 'Asia/Jakarta')::date - interval '1 day'"
    found = ENGINE_SPECIFIC.findall(strip_comments_and_strings(sql))
    assert [f.lower() for f in found] == ["now(", "at time zone", "::", "interval"]


def test_only_the_staging_layer_reads_app_tables():
    """Layers as in dbt: staging reads public.*, metric and serving views read analytics.* only."""
    views = sorted((ROOT / "db" / "views").glob("*.sql"))
    assert [p.name for p in views] == ["01_staging.sql", "02_metrics.sql", "03_serving.sql"]
    for path in views:
        body = re.sub(r"--[^\n]*", "", path.read_text())
        reads_public = re.search(r"\bpublic\.", body) is not None
        assert reads_public == (path.name == "01_staging.sql"), path.name
