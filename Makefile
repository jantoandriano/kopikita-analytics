-include .env
export

LOCAL_DSN ?= postgresql://metabase_ro:localdev@localhost:5432/kopikita

.PHONY: install up down check sync test lint report

install:
	pip install -r requirements.txt

up:
	docker compose up -d

down:
	docker compose down -v

check:
	python scripts/check_queries.py "$(LOCAL_DSN)"

sync:
	python metabase/sync_questions.py

test:
	pytest -q

lint:
	sqlfluff lint queries db/01_analytics_views.sql
	ruff check . && ruff format --check .
	python metabase/sync_questions.py --dry-run

# Monthly executive PDF, e.g. `make report MONTH=2026-11` (needs reports/requirements.txt)
report:
	python reports/build_exec_report.py $(if $(MONTH),--month $(MONTH),)
