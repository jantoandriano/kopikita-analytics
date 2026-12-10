from pathlib import Path

from check_queries import OPTIONAL, TAG, render

ROOT = Path(__file__).resolve().parents[1]

SQL = "SELECT 1 FROM t WHERE TRUE [[AND city = {{city}}]] ORDER BY 1"


def test_unfiltered_drops_optional_clauses_like_metabase():
    assert render(SQL, filtered=False) == "SELECT 1 FROM t WHERE TRUE  ORDER BY 1"


def test_filtered_keeps_clause_and_fills_a_text_value():
    assert render(SQL, filtered=True) == "SELECT 1 FROM t WHERE TRUE AND city = 'check' ORDER BY 1"


def test_plain_sql_is_unchanged():
    assert render("SELECT '[x]' AS a", filtered=True) == "SELECT '[x]' AS a"


def test_every_filter_is_optional():
    """A dashboard without a city picked must still work, so {{tags}} live inside [[ ]]."""
    for path in (ROOT / "queries").glob("*.sql"):
        outside = OPTIONAL.sub("", path.read_text())
        assert not TAG.search(outside), f"{path.name}: wrap each {{{{filter}}}} in [[ ... ]]"
