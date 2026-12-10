from pathlib import Path

import pytest
from run_data_tests import TESTS, data_test_files, describe


def test_every_data_test_says_what_it_checks():
    paths = list(TESTS.rglob("*.sql"))
    tests = [p for p in paths if p.name != "fixture.sql"]
    assert len(tests) >= 10
    for path in tests:
        assert describe(path), path


def test_every_golden_scenario_has_a_fixture_and_tests():
    scenarios = [p for p in (TESTS / "golden").iterdir() if p.is_dir()]
    assert {s.name for s in scenarios} >= {"monthly", "segments"}
    for scenario in scenarios:
        assert (scenario / "fixture.sql").is_file(), scenario
        assert data_test_files(scenario), f"{scenario} has no tests"


def test_data_tests_read_only_analytics_views():
    for path in TESTS.rglob("*.sql"):
        if path.name == "fixture.sql":
            continue  # fixtures are loaded as admin into a scratch database
        assert "public." not in path.read_text().lower(), path


def test_missing_description_is_rejected(tmp_path: Path):
    bad = tmp_path / "bad.sql"
    bad.write_text("SELECT 1;\n")
    with pytest.raises(ValueError, match="-- test:"):
        describe(bad)
