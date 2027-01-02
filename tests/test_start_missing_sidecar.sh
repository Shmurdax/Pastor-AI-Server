#!/usr/bin/env bash
# start.sh must keep going when config.env has no SEARCH_SIDECAR_URL line.
# Production CPU search strips that key, and the next restart used to die
# after Qdrant because grep returned 1 under pipefail.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT/scripts/load_env.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }

grep -q 'pastor_env_file_get "$CONFIG_ENV" SEARCH_SIDECAR_URL' "$ROOT/start.sh" \
  || fail "start.sh must read SEARCH_SIDECAR_URL through pastor_env_file_get"
if grep -n "grep -E '^SEARCH_SIDECAR_URL='" "$ROOT/start.sh"; then
  fail "start.sh still greps SEARCH_SIDECAR_URL without a missing-key guard"
fi

DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
CONFIG_ENV="$DIR/config.env"
cat > "$CONFIG_ENV" <<'EOF'
DJANGO_DEBUG=false
DJANGO_ALLOWED_HOSTS=christianaiapophatictestdomain.com,localhost,127.0.0.1
EOF

# Same assignment start.sh uses after Qdrant. This must not exit.
SEARCH_SIDECAR_URL=""
_remote_sidecar="$(pastor_env_file_get "$CONFIG_ENV" SEARCH_SIDECAR_URL)"
case "$_remote_sidecar" in
  http://127.0.0.1*|http://localhost*|http://[::1]*|https://127.0.0.1*|https://localhost*|https://[::1]*)
    if [[ "${CPU_ONLY:-0}" == "1" ]]; then
      SEARCH_SIDECAR_URL="$_remote_sidecar"
    fi
    ;;
  http://*|https://*) SEARCH_SIDECAR_URL="$_remote_sidecar" ;;
esac
[[ -z "$SEARCH_SIDECAR_URL" ]] || fail "missing sidecar key should stay empty"

printf 'SEARCH_SIDECAR_URL=https://search.example.test\n' >> "$CONFIG_ENV"
_remote_sidecar="$(pastor_env_file_get "$CONFIG_ENV" SEARCH_SIDECAR_URL)"
case "$_remote_sidecar" in
  http://*|https://*) SEARCH_SIDECAR_URL="$_remote_sidecar" ;;
esac
[[ "$SEARCH_SIDECAR_URL" == "https://search.example.test" ]] \
  || fail "remote sidecar url: $SEARCH_SIDECAR_URL"

echo "OK start.sh missing SEARCH_SIDECAR_URL"
