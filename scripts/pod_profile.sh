#!/usr/bin/env bash
# Detect how this Pastor-AI host is set up. Source this file.
#
#   channel  development | master
#   gpu      yes | no
#   vllm     local | serverless
#   tunnel   named | quick
#
# Production is the always-on GPU pod (local vLLM, named tunnel, channel master).
# Development is the CPU pod (serverless GPU, quick tunnel, channel development).
# A split deploy keeps the named tunnel on the website pod. The model pod sets
# PUBLIC_SITE=0, or leaves it unset while vLLM runs locally, so start.sh does
# not claim the public hostname. A single GPU pod that also serves the website
# sets PUBLIC_SITE=1.

pastor_pod_ws() {
  printf '%s\n' "${1:-${WS:-${WORKSPACE_ROOT:-/workspace/pastor-ai}}}"
}

pastor_has_gpu() {
  command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1
}

pastor_named_tunnel_present() {
  local ws f
  ws="$(pastor_pod_ws "${1:-}")"
  [[ -n "${CLOUDFLARE_TUNNEL_TOKEN:-}" ]] && return 0
  for f in \
    "${CLOUDFLARE_TUNNEL_TOKEN_FILE:-}" \
    "$ws/.cloudflared/tunnel.token" \
    "$ws/.cloudflared/tunnel.token.prd-copy" \
    "${PERSIST_ROOT:-/workspace/persistent}/.cloudflared/tunnel.token" \
    "${PERSIST_ROOT:-/workspace/persistent}/.cloudflared/tunnel.token.prd-copy"
  do
    [[ -n "$f" && -s "$f" ]] && return 0
  done
  return 1
}

pastor_vllm_mode_name() {
  local mode
  mode="$(printf '%s' "${VLLM_MODE:-}" | tr '[:upper:]' '[:lower:]')"
  case "$mode" in
    serverless|remote|cpu) printf 'serverless\n'; return ;;
    local) printf 'local\n'; return ;;
  esac
  if [[ "${CPU_ONLY:-0}" == "1" ]]; then
    printf 'serverless\n'
    return
  fi
  if pastor_has_gpu; then
    printf 'local\n'
  else
    printf 'serverless\n'
  fi
}

# True when this host should publish the public website tunnel.
# A model pod that another website calls must not start cloudflared.
pastor_public_site_wanted() {
  local site
  case "${TUNNEL:-}" in
    off|none) return 1 ;;
  esac
  site="$(printf '%s' "${PUBLIC_SITE:-}" | tr '[:upper:]' '[:lower:]')"
  case "$site" in
    0|no|off|false) return 1 ;;
    1|yes|on|true) return 0 ;;
  esac
  if declare -F vllm_use_local_server >/dev/null 2>&1; then
    if vllm_use_local_server; then
      return 1
    fi
  elif [[ "$(pastor_vllm_mode_name)" == "local" ]]; then
    return 1
  fi
  return 0
}

# Model ports stay on localhost when this same pod serves the website.
# A model-only pod publishes them so the website pod can call them.
pastor_gpu_service_bind_host() {
  if pastor_public_site_wanted; then
    printf '127.0.0.1\n'
  else
    printf '0.0.0.0\n'
  fi
}

pastor_pod_profile_print() {
  local ws channel mode tunnel gpu
  ws="$(pastor_pod_ws "${1:-}")"
  # shellcheck source=/dev/null
  source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/git_channel.sh"
  channel="$(pastor_git_channel "$ws")"
  mode="$(pastor_vllm_mode_name)"
  if pastor_named_tunnel_present "$ws"; then
    tunnel=named
  else
    tunnel=quick
  fi
  if pastor_has_gpu; then
    gpu=yes
  else
    gpu=no
  fi
  printf 'channel=%s\n' "$channel"
  printf 'gpu=%s\n' "$gpu"
  printf 'vllm=%s\n' "$mode"
  printf 'tunnel=%s\n' "$tunnel"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  pastor_pod_profile_print "${1:-}"
fi
