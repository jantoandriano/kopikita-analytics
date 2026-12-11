# Runs the repo's own scripts (Olist loader, question and dashboard sync) on the demo VM.
# The repo is mounted at /repo at run time; only the runtime packages are installed here,
# at the exact versions pinned in requirements.txt.
FROM python:3.11-slim
COPY requirements.txt /tmp/requirements.txt
RUN grep -E '^(psycopg|requests|pyyaml)' /tmp/requirements.txt > /tmp/runtime.txt \
    && pip install --no-cache-dir -r /tmp/runtime.txt
