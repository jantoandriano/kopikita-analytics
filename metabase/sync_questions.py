"""Create or update Metabase questions from the .sql files in queries/.

Git is the source of truth: a question edited in the Metabase UI is overwritten on the
next sync. Questions are matched by a marker in their description, so renaming a
question in its .sql header updates it instead of creating a copy.

Usage:
    METABASE_URL=https://metabase.kopikita.id METABASE_API_KEY=mb_... \
        python metabase/sync_questions.py [--dry-run]
"""

from __future__ import annotations

import argparse
import os
import re
import sys
import uuid
from dataclasses import dataclass
from pathlib import Path

import requests
import yaml

ROOT = Path(__file__).resolve().parents[1]
HEADER = re.compile(r"^--\s*(name|owner|answers|metric|note):\s*(.+)$")
MARKER = "source: queries/{}.sql"
TAG = re.compile(r"\{\{\s*(\w+)\s*\}\}")


@dataclass
class Question:
    key: str
    name: str
    owner: str
    description: str
    sql: str
    display: str


def parse_query_file(path: Path, display: str = "table") -> Question:
    """Read the `-- name:` / `-- owner:` / `-- answers:` header and the SQL body."""
    header: dict[str, str] = {}
    for line in path.read_text().splitlines():
        match = HEADER.match(line.strip())
        if match:
            header[match.group(1)] = match.group(2).strip()
        elif line.strip() and not line.strip().startswith("--"):
            break
    missing = {"name", "owner", "answers"} - header.keys()
    if missing:
        raise ValueError(f"{path.name}: header is missing {sorted(missing)}")

    description = "\n".join(
        [
            header["answers"],
            f"Owner: {header['owner']}",
            *([f"Metric: {header['metric']}"] if "metric" in header else []),
            MARKER.format(path.stem),
        ]
    )
    return Question(
        key=path.stem,
        name=header["name"],
        owner=header["owner"],
        description=description,
        sql=path.read_text(),
        display=display,
    )


def template_tags(sql: str) -> dict[str, dict]:
    """Each `{{name}}` in the SQL becomes a text filter a dashboard can wire to.

    Ids are derived from the name, so they are identical on every sync.
    """
    return {
        name: {
            "id": str(uuid.uuid5(uuid.NAMESPACE_URL, f"kopikita-analytics/filter/{name}")),
            "name": name,
            "display-name": name.replace("_", " ").capitalize(),
            "type": "text",
        }
        for name in dict.fromkeys(TAG.findall(sql))
    }


def card_payload(q: Question, database_id: int, collection_id: int) -> dict:
    return {
        "name": q.name,
        "description": q.description,
        "display": q.display,
        "visualization_settings": {},
        "collection_id": collection_id,
        "dataset_query": {
            "type": "native",
            "database": database_id,
            "native": {"query": q.sql, "template-tags": template_tags(q.sql)},
        },
    }


def find_card_id(existing_cards: list[dict], key: str) -> int | None:
    marker = MARKER.format(key)
    for card in existing_cards:
        if marker in (card.get("description") or ""):
            return card["id"]
    return None


class Metabase:
    def __init__(self, url: str, api_key: str):
        self.url = url.rstrip("/")
        self.http = requests.Session()
        self.http.headers.update({"X-API-KEY": api_key})

    def _call(self, method: str, path: str, **kwargs):
        resp = self.http.request(method, f"{self.url}/api{path}", timeout=30, **kwargs)
        resp.raise_for_status()
        return resp.json() if resp.content else None

    def database_id(self, name: str) -> int:
        dbs = self._call("GET", "/database")
        dbs = dbs["data"] if isinstance(dbs, dict) else dbs
        for db in dbs:
            if db["name"] == name:
                return db["id"]
        raise SystemExit(f"No Metabase database named {name!r}. Add it in Admin > Databases.")

    def collection_id(self, name: str) -> int:
        for col in self._call("GET", "/collection"):
            if col.get("name") == name and not col.get("archived"):
                return col["id"]
        return self._call("POST", "/collection", json={"name": name})["id"]

    def cards_in(self, collection_id: int) -> list[dict]:
        items = self._call("GET", f"/collection/{collection_id}/items", params={"models": "card"})
        items = items["data"] if isinstance(items, dict) else items
        return [self._call("GET", f"/card/{i['id']}") for i in items]

    def upsert(self, card_id: int | None, payload: dict) -> int:
        if card_id is None:
            return self._call("POST", "/card", json=payload)["id"]
        self._call("PUT", f"/card/{card_id}", json=payload)
        return card_id


def load_questions() -> tuple[dict, list[Question]]:
    config = yaml.safe_load((ROOT / "metabase/questions.yml").read_text())
    questions = []
    for path in sorted((ROOT / "queries").glob("*.sql")):
        settings = config["questions"].get(path.stem)
        if settings is None:
            raise ValueError(f"{path.name} is not listed in metabase/questions.yml")
        questions.append(parse_query_file(path, settings.get("display", "table")))
    return config, questions


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--dry-run", action="store_true", help="validate files, call nothing")
    args = parser.parse_args()

    config, questions = load_questions()
    if args.dry_run:
        for q in questions:
            print(f"ok  {q.key:<24} {q.name}  ({q.display}, owner {q.owner})")
        return 0

    sync(Metabase(os.environ["METABASE_URL"], os.environ["METABASE_API_KEY"]), config, questions)
    return 0


def sync(mb: Metabase, config: dict, questions: list[Question]) -> None:
    """Create or update one card per question, matched by its source marker."""
    database_id = mb.database_id(config["database"])
    collection_id = mb.collection_id(config["collection"])
    existing = mb.cards_in(collection_id)

    for q in questions:
        card_id = find_card_id(existing, q.key)
        new_id = mb.upsert(card_id, card_payload(q, database_id, collection_id))
        print(f"{'updated' if card_id else 'created'}  {q.key} -> card {new_id}")


if __name__ == "__main__":
    sys.exit(main())
