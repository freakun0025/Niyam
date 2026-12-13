#!/usr/bin/env bash
# Pre-release quality gate (PRD IR-1, the innovation claim). Brings up the freshly
# built image with an empty Qdrant, indexes the fixture corpus, and evaluates it.
# Exit codes come from eval/run_eval.py: 0 met thresholds, 1 a threshold failed,
# 2 setup or service error.
set -euo pipefail

: "${IMAGE_TAG:?IMAGE_TAG must be set}"
: "${DOCKERHUB_NS:?DOCKERHUB_NS must be set}"
export IMAGE_TAG DOCKERHUB_NS
export COMPOSE_PROJECT_NAME=niyam-ci

readiness_attempts="${CI_EVAL_READY_ATTEMPTS:-60}"

dc() { docker compose -f docker-compose.ci.yml "$@"; }
cleanup() { dc down -v --remove-orphans >/dev/null 2>&1 || true; }
trap cleanup EXIT

# A build killed mid-gate can leave the stack behind.
cleanup

dc up -d qdrant
dc run --rm --no-deps api python -m app.ingest.cli --manifest /data/fixtures/manifest.yaml
dc up -d api

ready=0
for _ in $(seq 1 "$readiness_attempts"); do
  if dc exec -T api python -c \
      "import urllib.request as u; u.urlopen('http://127.0.0.1:8000/readyz', timeout=3)" \
      >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 2
done
if [[ "$ready" -ne 1 ]]; then
  echo "FAIL: the api never became ready" >&2
  dc logs --tail=50 api >&2
  exit 2
fi

# The runner writes its report as uid 10001 from inside the container.
mkdir -p eval/results
chmod o+w eval/results

docker run --rm \
  --network "${COMPOSE_PROJECT_NAME}_default" \
  --volume "$PWD/eval:/eval" \
  "${DOCKERHUB_NS}/niyam-api:${IMAGE_TAG}" \
  python /eval/run_eval.py \
    --base-url http://api:8000 \
    --stage ci \
    --subset fixture \
    --out "/eval/results/${IMAGE_TAG}.json"
