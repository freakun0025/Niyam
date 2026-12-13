#!/usr/bin/env bash
# Drives CPU on /search so the HPA scales the API out (PRD AR-3).
# /search is used on purpose: embeddings run inside the API pod, so the load is CPU
# bound. /ask would queue on the single host LLM instead (WHAT_WILL_BREAK B9).
# Watch it work with:  kubectl --context=niyam -n niyam get hpa -w
set -euo pipefail

host="${LOAD_HOST:-niyam.local}"
address="${LOAD_ADDRESS:-127.0.0.1}"
duration="${LOAD_DURATION:-90s}"
concurrency="${LOAD_CONCURRENCY:-20}"
question="${LOAD_QUESTION:-What are the disclosure requirements for mutual funds?}"

command -v hey >/dev/null || { echo "FAIL: hey is not installed (brew install hey)" >&2; exit 2; }

payload="$(printf '{"question":%s,"top_k":6}' "$(printf '%s' "$question" | sed 's/"/\\"/g; s/^/"/; s/$/"/')")"

printf 'Load: %s at concurrency %s against http://%s/api/v1/search\n' \
  "$duration" "$concurrency" "$host"

hey -z "$duration" -c "$concurrency" -m POST \
  -host "$host" \
  -H 'content-type: application/json' \
  -d "$payload" \
  "http://${address}/api/v1/search"
