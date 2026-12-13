#!/usr/bin/env bash
# Post-deploy quality check through the ingress (PRD IR-2). A short balanced sample,
# because this runs on every release. Stdout carries one JSON eval.result event,
# which the pipeline ships to Logstash for the Kibana release panel (IR-3).
set -euo pipefail

base_url="${LIVE_BASE_URL:-http://127.0.0.1}"
host="${LIVE_HOST:-niyam.local}"
limit="${LIVE_LIMIT:-5}"
venv="${LIVE_VENV:-$HOME/.local/share/niyam-api-dev}"

# It cannot run in a container: the ingress is published on the host loopback only.
if [[ ! -x "$venv/bin/python" ]]; then
  make "$venv/.installed"
fi

exec "$venv/bin/python" eval/run_eval.py \
  --base-url "$base_url" \
  --host-header "$host" \
  --stage live \
  --subset corpus \
  --limit "$limit"
