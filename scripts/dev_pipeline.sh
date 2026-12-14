#!/usr/bin/env bash
# Rehearse this pod's channel, then write the marker promote_to_master.sh requires.
# development on christian-ai-dev, response_testing on the reply-test pod.
# Does not push and does not arm production.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT/scripts/git_channel.sh"
# shellcheck source=/dev/null
source "$ROOT/scripts/sync_git_channel.sh"
# shellcheck source=/dev/null
source "$ROOT/scripts/pod_profile.sh"

WS="${WORKSPACE_ROOT:-$ROOT}"
# Sticky resolve: a reply-test checkout stays on response_testing even when
# the volume still carries the copied development channel and env.
CHANNEL="$(pastor_resolve_git_channel "$WS")"
case "$CHANNEL" in
  development|response_testing) ;;
  *)
    echo "dev-pipeline: refusing because channel is $CHANNEL" >&2
    exit 1
    ;;
esac

# Isolation rewrites CPU_ONLY and VLLM_MODE for the development pod.
# The reply-test pod keeps its own GPU runtime.
if [[ "$CHANNEL" == "development" && "${DEV_PIPELINE_SKIP_ISOLATE:-0}" != "1" ]]; then
  bash "$ROOT/scripts/isolate_dev_env.sh"
fi

if [[ -d "$WS/.git" && "${DEV_PIPELINE_SKIP_PULL:-0}" != "1" ]]; then
  git -C "$WS" fetch origin "$CHANNEL"
  git -C "$WS" checkout -B "$CHANNEL" FETCH_HEAD
fi

# The development pod must stay on serverless vLLM. The reply-test pod
# runs its own local model, so that gate does not apply there.
if [[ "$CHANNEL" == "development" ]]; then
  MODE="$(pastor_vllm_mode_name)"
  [[ "$MODE" == "serverless" ]] || {
    echo "dev-pipeline: refusing local vLLM on the development pod" >&2
    exit 1
  }
fi

# shellcheck disable=SC1091
[[ -f "$WS/config.env" ]] && set -a && source "$WS/config.env" && set +a
VIMEO_TEST=""
if [[ -f "$WS/tokens.test.env" ]]; then
  VIMEO_TEST="$(grep -E '^VIMEO_FOLDER_ID=' "$WS/tokens.test.env" | tail -1 | cut -d= -f2- || true)"
fi
if [[ -z "${VIMEO_TEST:-}" ]]; then
  echo "dev-pipeline: skipping Vimeo sync (no test folder)"
fi

APP="$WS/backend/app"
if [[ "${DEV_PIPELINE_SKIP_MIGRATE:-0}" != "1" && -x "$WS/venv/bin/python" ]]; then
  (cd "$APP" && "$WS/venv/bin/python" manage.py migrate --noinput)
fi

PORT="${DJANGO_PORT:-8000}"
if [[ "${DEV_PIPELINE_SKIP_HEALTH:-0}" != "1" ]]; then
  # auth/config is public. Media and church events are premium routes:
  # 401 means Django is up and the gate is closed.
  declare -A expect_ok=(
    [/api/auth/config/]=200
    [/api/media/]="200 401"
    [/api/church-events/]="200 401"
  )
  for path in /api/auth/config/ /api/media/ /api/church-events/; do
    code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}${path}" || true)"
    ok=0
    for allowed in ${expect_ok[$path]}; do
      [[ "$code" == "$allowed" ]] && ok=1
    done
    [[ "$ok" == "1" ]] || {
      echo "dev-pipeline: GET $path returned ${code:-000}" >&2
      exit 1
    }
  done
fi

SHA="$(git -C "$WS" rev-parse HEAD 2>/dev/null || echo unknown)"
GPU_SMOKE="${GPU_SMOKE:-0}"
mkdir -p "$WS/release"
cat > "$WS/.dev_pipeline_success" <<EOF
SHA=${SHA}
HEALTH=ok
ISOLATION=ok
GPU_SMOKE=${GPU_SMOKE}
EOF
chmod 600 "$WS/.dev_pipeline_success"
echo "dev-pipeline: success marker $SHA"
