"""Dashboards as code: export Metabase dashboards to JSON in Git, and import them back.

Dashboards are still designed in the Metabase UI. `export` then writes each dashboard of the
dashboard collection to metabase/dashboards/<key>.json, and `import` creates or updates them
from those files, so a lost Metabase, a new environment or a review in a pull request all
work from Git.

The JSON never contains Metabase ids, so it works on any Metabase:
- a card is referenced by its query file key (`"card": "revenue_bridge"`), found through the
  `source: queries/<key>.sql` marker the question sync writes;
- a link to another dashboard is written `dashboard://<key>` and resolved on import;
- a dashboard is matched by the marker `source: metabase/dashboards/<key>.json` in its
  description (or, the first time, by its name).

Git wins on import, like the question sync: layout, filters and text are overwritten.

Usage:
    python metabase/dashboards.py export            # Metabase -> metabase/dashboards/*.json
    python metabase/dashboards.py import            # metabase/dashboards/*.json -> Metabase
    python metabase/dashboards.py import --dry-run  # validate the files, call nothing
Needs METABASE_URL and METABASE_API_KEY (except --dry-run).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys

import yaml
from sync_questions import MARKER as CARD_MARKER
from sync_questions import ROOT, Metabase

FOLDER = ROOT / "metabase" / "dashboards"
DASHBOARD_MARKER = "source: metabase/dashboards/{}.json"
CARD_KEY = re.compile(re.escape(CARD_MARKER).replace(r"\{\}", r"(\w+)"))
DASHBOARD_KEY = re.compile(re.escape(DASHBOARD_MARKER).replace(r"\{\}", r"(\w+)"))
LINK_ID = re.compile(r"\(/dashboard/(\d+)[^)]*\)")
LINK_KEY = re.compile(r"\(dashboard://(\w+)\)")
DASHCARD_FIELDS = ("row", "col", "size_x", "size_y")


def slug(name: str) -> str:
    return re.sub(r"[^a-z0-9]+", "_", name.lower()).strip("_")


def marker_key(description: str | None, pattern: re.Pattern) -> str | None:
    match = pattern.search(description or "")
    return match.group(1) if match else None


def strip_marker(description: str | None) -> str:
    lines = (description or "").splitlines()
    return "\n".join(line for line in lines if not DASHBOARD_KEY.search(line)).strip()


def to_portable(dashboard: dict, card_keys: dict[int, str], dashboard_keys: dict[int, str]) -> dict:
    """A Metabase dashboard as id-free JSON: cards by query key, links by dashboard key."""

    def link_to_key(match: re.Match) -> str:
        target = int(match.group(1))
        if target not in dashboard_keys:
            raise ValueError(
                f"{dashboard['name']!r} links to dashboard {target}, which is not exported"
            )
        return f"(dashboard://{dashboard_keys[target]})"

    def card_key(card_id: int) -> str:
        if card_id not in card_keys:
            raise ValueError(
                f"{dashboard['name']!r} uses card {card_id}, which is not a question from "
                "queries/. Add it as a .sql file first, so the dashboard can be rebuilt from Git."
            )
        return card_keys[card_id]

    parameters = []
    for param in dashboard.get("parameters") or []:
        param = json.loads(json.dumps(param))  # deep copy
        source = param.get("values_source_config") or {}
        if "card_id" in source:
            source["card"] = card_key(source.pop("card_id"))
        parameters.append(param)

    dashcards = []
    for dc in sorted(dashboard["dashcards"], key=lambda c: (c["row"], c["col"])):
        settings = dict(dc.get("visualization_settings") or {})
        if "text" in settings:
            settings["text"] = LINK_ID.sub(link_to_key, settings["text"])
        dashcards.append(
            {
                "card": card_key(dc["card_id"]) if dc.get("card_id") else None,
                **{field: dc[field] for field in DASHCARD_FIELDS},
                "parameter_mappings": [
                    {"parameter_id": m["parameter_id"], "target": m["target"]}
                    for m in dc.get("parameter_mappings") or []
                ],
                "visualization_settings": settings,
            }
        )

    return {
        "name": dashboard["name"],
        "description": strip_marker(dashboard.get("description")),
        "width": dashboard.get("width", "fixed"),
        "parameters": parameters,
        "dashcards": dashcards,
    }


def from_portable(
    key: str, spec: dict, card_ids: dict[str, int], dashboard_ids: dict[str, int]
) -> dict:
    """The PUT /api/dashboard payload for a spec, with keys resolved to this Metabase's ids."""

    def card_id(card_key: str) -> int:
        if card_key not in card_ids:
            raise ValueError(f"{key}.json uses card {card_key!r}: run the question sync first")
        return card_ids[card_key]

    def key_to_link(match: re.Match) -> str:
        target = match.group(1)
        if target not in dashboard_ids:
            raise ValueError(f"{key}.json links to unknown dashboard {target!r}")
        return f"(/dashboard/{dashboard_ids[target]})"

    parameters = []
    for param in spec.get("parameters", []):
        param = json.loads(json.dumps(param))
        source = param.get("values_source_config") or {}
        if "card" in source:
            source["card_id"] = card_id(source.pop("card"))
        parameters.append(param)

    dashcards = []
    for i, dc in enumerate(spec["dashcards"], start=1):
        settings = json.loads(json.dumps(dc.get("visualization_settings") or {}))
        if "text" in settings:
            settings["text"] = LINK_KEY.sub(key_to_link, settings["text"])
        cid = card_id(dc["card"]) if dc.get("card") else None
        dashcards.append(
            {
                "id": -i,  # negative: Metabase creates new dashcards and drops the old ones
                "card_id": cid,
                **{field: dc[field] for field in DASHCARD_FIELDS},
                "parameter_mappings": [
                    {**m, "card_id": cid} for m in dc.get("parameter_mappings", [])
                ],
                "visualization_settings": settings,
            }
        )

    description = spec.get("description") or ""
    return {
        "name": spec["name"],
        "description": f"{description}\n\n{DASHBOARD_MARKER.format(key)}".strip(),
        "width": spec.get("width", "fixed"),
        "parameters": parameters,
        "dashcards": dashcards,
    }


def load_specs() -> dict[str, dict]:
    return {
        p.stem: json.loads(p.read_text(encoding="utf-8")) for p in sorted(FOLDER.glob("*.json"))
    }


def validate(specs: dict[str, dict], question_keys: set[str]) -> list[str]:
    """Problems that would make an import fail, found without calling Metabase."""
    problems = []
    for key, spec in specs.items():
        used = {dc["card"] for dc in spec["dashcards"] if dc.get("card")}
        used |= {
            p["values_source_config"]["card"]
            for p in spec.get("parameters", [])
            if "card" in (p.get("values_source_config") or {})
        }
        problems += [f"{key}.json uses card {c!r}, not in queries/" for c in used - question_keys]
        for dc in spec["dashcards"]:
            for target in LINK_KEY.findall(
                (dc.get("visualization_settings") or {}).get("text", "")
            ):
                if target not in specs:
                    problems.append(f"{key}.json links to unknown dashboard {target!r}")
    return problems


def config() -> dict:
    return yaml.safe_load((ROOT / "metabase/questions.yml").read_text())


def card_keys_by_id(mb: Metabase, questions_collection: int) -> dict[int, str]:
    keys = {}
    for card in mb.cards_in(questions_collection):
        key = marker_key(card.get("description"), CARD_KEY)
        if key:
            keys[card["id"]] = key
    return keys


def dashboards_in(mb: Metabase, collection_id: int) -> list[dict]:
    items = mb._call("GET", f"/collection/{collection_id}/items", params={"models": "dashboard"})
    items = items["data"] if isinstance(items, dict) else items
    return [mb._call("GET", f"/dashboard/{i['id']}") for i in items]


def export(mb: Metabase, cfg: dict) -> None:
    card_keys = card_keys_by_id(mb, mb.collection_id(cfg["collection"]))
    dashboards = dashboards_in(mb, mb.collection_id(cfg["dashboard_collection"]))
    keys = {
        d["id"]: marker_key(d.get("description"), DASHBOARD_KEY) or slug(d["name"])
        for d in dashboards
    }
    FOLDER.mkdir(exist_ok=True)
    for d in dashboards:
        spec = to_portable(d, card_keys, keys)
        path = FOLDER / f"{keys[d['id']]}.json"
        path.write_text(
            json.dumps(spec, indent=2, ensure_ascii=False) + "\n", encoding="utf-8", newline="\n"
        )
        print(f"exported  {d['name']!r} -> {path.relative_to(ROOT)}")


def import_(mb: Metabase, cfg: dict, specs: dict[str, dict]) -> dict[str, int]:
    """Create or update every dashboard; returns {key: dashboard id}."""
    card_ids = {
        key: cid for cid, key in card_keys_by_id(mb, mb.collection_id(cfg["collection"])).items()
    }
    collection = mb.collection_id(cfg["dashboard_collection"])
    existing = dashboards_in(mb, collection)

    # First give every spec a dashboard id, so links between dashboards can be resolved.
    ids = {}
    for key, spec in specs.items():
        match = [d for d in existing if marker_key(d.get("description"), DASHBOARD_KEY) == key]
        match = match or [d for d in existing if d["name"] == spec["name"]]
        if match:
            ids[key] = match[0]["id"]
        else:
            created = mb._call(
                "POST", "/dashboard", json={"name": spec["name"], "collection_id": collection}
            )
            ids[key] = created["id"]
            print(f"created   {key} -> dashboard {ids[key]}")

    for key, spec in specs.items():
        mb._call("PUT", f"/dashboard/{ids[key]}", json=from_portable(key, spec, card_ids, ids))
        print(f"imported  {key} -> dashboard {ids[key]} ({len(spec['dashcards'])} cards)")
    return ids


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("action", choices=["export", "import"])
    parser.add_argument("--dry-run", action="store_true", help="import: validate files only")
    args = parser.parse_args()
    cfg = config()

    if args.action == "import":
        specs = load_specs()
        problems = validate(specs, set(cfg["questions"]))
        for problem in problems:
            print(f"FAIL  {problem}")
        if problems:
            return 1
        if args.dry_run:
            for key, spec in specs.items():
                print(f"ok  {key:<20} {spec['name']}  ({len(spec['dashcards'])} cards)")
            return 0

    mb = Metabase(os.environ["METABASE_URL"], os.environ["METABASE_API_KEY"])
    if args.action == "export":
        export(mb, cfg)
    else:
        import_(mb, cfg, specs)
    return 0


if __name__ == "__main__":
    sys.exit(main())
