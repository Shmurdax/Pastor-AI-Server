# Production (git channel master) must not boot with debug, wildcard hosts, or open CORS.
# Source this file. Development and response_testing keep their own config.

pastor_require_prod_http_settings() {
  local channel="${1:-}"
  local debug hosts cors csrf_origins session_secure csrf_secure

  [[ "$channel" == "master" ]] || return 0

  debug="$(printf '%s' "${DJANGO_DEBUG:-}" | tr '[:upper:]' '[:lower:]')"
  hosts="${DJANGO_ALLOWED_HOSTS:-}"
  cors="$(printf '%s' "${DJANGO_CORS_ALLOW_ALL_ORIGINS:-}" | tr '[:upper:]' '[:lower:]')"
  csrf_origins="${DJANGO_CSRF_TRUSTED_ORIGINS:-}"
  session_secure="$(printf '%s' "${DJANGO_SESSION_COOKIE_SECURE:-}" | tr '[:upper:]' '[:lower:]')"
  csrf_secure="$(printf '%s' "${DJANGO_CSRF_COOKIE_SECURE:-}" | tr '[:upper:]' '[:lower:]')"

  if [[ "$debug" != "false" && "$debug" != "0" && "$debug" != "no" ]]; then
    echo "production: DJANGO_DEBUG must be false in config.env" >&2
    return 1
  fi
  if [[ -z "$hosts" || "$hosts" == *"*"* ]]; then
    echo "production: DJANGO_ALLOWED_HOSTS must list explicit hosts and must not contain *" >&2
    return 1
  fi
  if [[ "$cors" != "false" && "$cors" != "0" && "$cors" != "no" ]]; then
    echo "production: DJANGO_CORS_ALLOW_ALL_ORIGINS must be false in config.env" >&2
    return 1
  fi
  if [[ -z "$csrf_origins" ]]; then
    echo "production: DJANGO_CSRF_TRUSTED_ORIGINS must list the public https origin" >&2
    return 1
  fi
  if [[ "$session_secure" != "true" && "$session_secure" != "1" && "$session_secure" != "yes" ]]; then
    echo "production: DJANGO_SESSION_COOKIE_SECURE must be true in config.env" >&2
    return 1
  fi
  if [[ "$csrf_secure" != "true" && "$csrf_secure" != "1" && "$csrf_secure" != "yes" ]]; then
    echo "production: DJANGO_CSRF_COOKIE_SECURE must be true in config.env" >&2
    return 1
  fi
  return 0
}
