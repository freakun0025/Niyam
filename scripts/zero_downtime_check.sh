#!/usr/bin/env bash
# Proves a rolling update serves every request (PRD DR-9, AR-4 "live patching").
# Run it in one terminal, deploy a new tag in another, and expect "0 failed".
# Usage: scripts/zero_downtime_check.sh [seconds]
set -euo pipefail

host="${ZDT_HOST:-niyam.local}"
address="${ZDT_ADDRESS:-127.0.0.1}"
port="${ZDT_PORT:-80}"
duration="${1:-${ZDT_DURATION_SECONDS:-120}}"
interval="${ZDT_INTERVAL_SECONDS:-0.1}"

command -v curl >/dev/null || { echo "FAIL: curl is not installed" >&2; exit 2; }

deadline=$(( $(date +%s) + duration ))
total=0
failed=0
versions_file="$(mktemp)"
trap 'rm -f "$versions_file"' EXIT

printf 'Checking http://%s/version for %ss. Deploy now.\n' "$host" "$duration"

while [[ $(date +%s) -lt $deadline ]]; do
  total=$(( total + 1 ))
  if body="$(curl --silent --fail --max-time 5 \
      --resolve "${host}:${port}:${address}" \
      "http://${host}:${port}/version" 2>/dev/null)"; then
    # Record which release answered, so the version mix shows the roll happening.
    printf '%s\n' "$body" \
      | sed -n 's/.*"app_version":"\([^"]*\)".*/\1/p' >> "$versions_file"
  else
    failed=$(( failed + 1 ))
    printf '  request %d FAILED\n' "$total" >&2
  fi
  sleep "$interval"
done

echo
printf 'requests: %d\n' "$total"
printf 'failed:   %d\n' "$failed"
echo 'versions served:'
sort "$versions_file" | uniq -c | sed 's/^/  /'

if [[ $failed -eq 0 ]]; then
  printf '\nPASS: 0 failed requests across %d requests\n' "$total"
else
  printf '\nFAIL: %d of %d requests failed\n' "$failed" "$total" >&2
  exit 1
fi
