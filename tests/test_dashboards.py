import json

import pytest
from dashboards import FOLDER, config, from_portable, load_specs, to_portable, validate

DASHBOARD = {
    "id": 7,
    "name": "City view",
    "description": "Per city.\n\nsource: metabase/dashboards/city_view.json",
    "width": "fixed",
    "parameters": [
        {
            "id": "city",
            "slug": "city",
            "type": "string/=",
            "values_source_type": "card",
            "values_source_config": {"card_id": 46, "value_field": ["field", "City", {}]},
        }
    ],
    "dashcards": [
        {
            "card_id": 46,
            "row": 2,
            "col": 0,
            "size_x": 24,
            "size_y": 8,
            "parameter_mappings": [
                {
                    "parameter_id": "city",
                    "card_id": 46,
                    "target": ["variable", ["template-tag", "city"]],
                }
            ],
            "visualization_settings": {"card.title": "Scorecard"},
        },
        {
            "card_id": None,
            "row": 0,
            "col": 0,
            "size_x": 24,
            "size_y": 2,
            "parameter_mappings": [],
            "visualization_settings": {"text": "See [Drivers](/dashboard/9) · ≤ 30 days"},
        },
    ],
}


def test_export_has_no_metabase_ids():
    spec = to_portable(
        DASHBOARD, card_keys={46: "city_scorecard"}, dashboard_keys={7: "city_view", 9: "drivers"}
    )
    text = json.dumps(spec)
    assert "card_id" not in text and "/dashboard/9" not in text
    assert spec["description"] == "Per city."  # marker is added back on import
    assert [dc["row"] for dc in spec["dashcards"]] == [0, 2]  # stable order: top to bottom
    assert spec["dashcards"][1]["card"] == "city_scorecard"
    assert (
        spec["dashcards"][0]["visualization_settings"]["text"]
        == "See [Drivers](dashboard://drivers) · ≤ 30 days"
    )
    assert spec["parameters"][0]["values_source_config"]["card"] == "city_scorecard"


def test_import_resolves_keys_to_this_metabases_ids():
    spec = to_portable(DASHBOARD, {46: "city_scorecard"}, {7: "city_view", 9: "drivers"})
    payload = from_portable(
        "city_view", spec, card_ids={"city_scorecard": 501}, dashboard_ids={"drivers": 12}
    )
    card = payload["dashcards"][1]
    assert card["card_id"] == 501 and card["id"] < 0
    assert card["parameter_mappings"][0]["card_id"] == 501
    assert payload["parameters"][0]["values_source_config"]["card_id"] == 501
    assert "(/dashboard/12)" in payload["dashcards"][0]["visualization_settings"]["text"]
    assert payload["description"].endswith("source: metabase/dashboards/city_view.json")


def test_hand_made_cards_are_refused_on_export():
    with pytest.raises(ValueError, match="not a question from queries/"):
        to_portable(DASHBOARD, card_keys={}, dashboard_keys={7: "city_view", 9: "drivers"})


def test_validate_finds_unknown_cards_and_links():
    spec = to_portable(DASHBOARD, {46: "city_scorecard"}, {7: "city_view", 9: "drivers"})
    problems = validate({"city_view": spec}, question_keys=set())
    assert any("city_scorecard" in p for p in problems)
    assert any("unknown dashboard 'drivers'" in p for p in problems)


def test_committed_dashboards_are_valid_and_id_free():
    specs = load_specs()
    assert {"c_level_dashboard", "city_performance", "revenue_drivers"} <= set(specs)
    assert validate(specs, set(config()["questions"])) == []
    for path in FOLDER.glob("*.json"):
        text = path.read_text(encoding="utf-8")
        assert '"card_id"' not in text and "/dashboard/" not in text, path
