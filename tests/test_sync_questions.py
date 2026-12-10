from pathlib import Path

import pytest
from sync_questions import card_payload, find_card_id, load_questions, parse_query_file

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
        "native": {"query": q.sql},
    }
    assert payload["display"] == "line"
    assert payload["collection_id"] == 7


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
