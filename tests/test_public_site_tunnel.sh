#!/usr/bin/env bash
# A model pod must not claim the public hostname, and the website pod must.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT/vllm_runtime.sh"
# shellcheck source=/dev/null
source "$ROOT/scripts/pod_profile.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }

unset TUNNEL PUBLIC_SITE CPU_ONLY VLLM_MODE RUNPOD_VLLM_ENDPOINT_ID VLLM_URL || true

VLLM_URL="https://gpu.example.test/v1"
pastor_public_site_wanted || fail "website pod with remote vLLM should publish the site"
[[ "$(pastor_gpu_service_bind_host)" == "127.0.0.1" ]] \
  || fail "website pod should keep GPU services on localhost"

VLLM_URL="http://127.0.0.1:8010/v1"
pastor_public_site_wanted && fail "model pod must not publish the public site" || true
[[ "$(pastor_gpu_service_bind_host)" == "0.0.0.0" ]] \
  || fail "model pod must publish GPU services for the website pod"

PUBLIC_SITE=1
pastor_public_site_wanted || fail "PUBLIC_SITE=1 should keep the tunnel on a single GPU website pod"
[[ "$(pastor_gpu_service_bind_host)" == "127.0.0.1" ]] \
  || fail "single GPU website pod should keep GPU services on localhost"
unset PUBLIC_SITE

PUBLIC_SITE=0
VLLM_URL="https://gpu.example.test/v1"
pastor_public_site_wanted && fail "PUBLIC_SITE=0 must leave the tunnel off" || true
unset PUBLIC_SITE

TUNNEL=off
pastor_public_site_wanted && fail "TUNNEL=off must leave the tunnel off" || true
unset TUNNEL

grep -q 'pastor_public_site_wanted' "$ROOT/start.sh" \
  || fail "start.sh must decide the public tunnel with pastor_public_site_wanted"
grep -q 'this pod does not serve the public site' "$ROOT/start.sh" \
  || fail "start.sh must say when the public tunnel stays off"
grep -q "GPU_API_PROXY_HOST='\${GPU_SERVICE_HOST}'" "$ROOT/start.sh" \
  || fail "GPU API proxy must use the role bind host"
grep -q 'run_search_sidecar --host ${GPU_SERVICE_HOST:-127.0.0.1}' "$ROOT/start.sh" \
  || fail "search sidecar must use the role bind host"

echo "OK public site tunnel stays on the website pod"
