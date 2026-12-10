-include .env
export

LOCAL_DSN ?= postgresql://metabase_ro:localdev@localhost:5432/kopikita
ADMIN_DSN ?= postgresql://app:localdev@localhost:5432/kopikita

.PHONY: install up down demo check datatest sync dashboards-export test lint report

install:
	pip install -r requirements.txt

up:
	docker compose up -d

down:
	docker compose down -v

check:
	python scripts/check_queries.py "$(LOCAL_DSN)"

# Invariants on the local data, plus golden tests in a scratch database (local data untouched)
datatest:
	python scripts/run_data_tests.py --ro-dsn "$(LOCAL_DSN)" --admin-dsn "$(ADMIN_DSN)"

# Fresh clone to full demo: stack, data, Metabase setup, questions and dashboards.
# OLIST_DIR=<folder> for the realistic Olist data; dummy data otherwise.
demo:
	docker compose up -d
	python scripts/demo.py

# Questions first (dashboards reference them), then dashboards from metabase/dashboards/
sync:
	python metabase/sync_questions.py
	python metabase/dashboards.py import

# After changing a dashboard in the Metabase UI: write it to Git, then open a PR
dashboards-export:
	python metabase/dashboards.py export

test:
	pytest -q

lint:
	sqlfluff lint queries db/01_analytics_views.sql tests/sql
	ruff check . && ruff format --check .
	python metabase/sync_questions.py --dry-run
	python metabase/dashboards.py import --dry-run

# Monthly executive PDF, e.g. `make report MONTH=2026-11` (needs reports/requirements.txt)
report:
	python reports/build_exec_report.py $(if $(MONTH),--month $(MONTH),)
