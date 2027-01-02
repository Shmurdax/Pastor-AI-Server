#!/usr/bin/env bash
# Internal GPU services stay on localhost, and Postgres dumps stay private.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() { echo "FAIL: $*" >&2; exit 1; }

grep -q "run_search_sidecar --host 127.0.0.1" "$ROOT/start.sh" \
  || fail "search sidecar must bind 127.0.0.1"
grep -q "GPU_API_PROXY_HOST='127.0.0.1'" "$ROOT/start.sh" \
  || fail "GPU API proxy must bind 127.0.0.1"
grep -q 'QDRANT__SERVICE__HOST=127.0.0.1' "$ROOT/start.sh" \
  || fail "Qdrant must bind 127.0.0.1"
grep -q 'gunicorn pastor_ai.wsgi:application --bind 0.0.0.0:' "$ROOT/start.sh" \
  || fail "Gunicorn must stay on 0.0.0.0 for the RunPod HTTP proxy"

if grep -n 'chmod a+r "$PERSIST_PG_DUMP"' "$ROOT/persist_runtime.sh"; then
  fail "persist dump must not be world-readable"
fi
grep -q 'chmod 600 "$PERSIST_PG_DUMP"' "$ROOT/persist_runtime.sh" \
  || fail "persist dump must be chmod 600"
grep -q 'dest.chmod(0o600)' "$ROOT/backend/app/core/persist_db.py" \
  || fail "persist_db.py must write dumps as 0600"

echo "OK internal bind and dump mode"
