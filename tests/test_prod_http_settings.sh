#!/usr/bin/env bash
# Production HTTP settings refuse debug, wildcard hosts, and open CORS.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT/scripts/require_prod_http_settings.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }

unset DJANGO_DEBUG DJANGO_ALLOWED_HOSTS DJANGO_CORS_ALLOW_ALL_ORIGINS
unset DJANGO_CSRF_TRUSTED_ORIGINS DJANGO_SESSION_COOKIE_SECURE DJANGO_CSRF_COOKIE_SECURE

pastor_require_prod_http_settings development || fail "development must skip the production HTTP guard"

export DJANGO_DEBUG=true
export DJANGO_ALLOWED_HOSTS='*'
export DJANGO_CORS_ALLOW_ALL_ORIGINS=true
export DJANGO_CSRF_TRUSTED_ORIGINS=''
export DJANGO_SESSION_COOKIE_SECURE=false
export DJANGO_CSRF_COOKIE_SECURE=false
if pastor_require_prod_http_settings master 2>/dev/null; then
  fail "master must refuse debug, wildcard hosts, and open CORS"
fi

export DJANGO_DEBUG=false
export DJANGO_ALLOWED_HOSTS='christianaiapophatictestdomain.com,localhost,127.0.0.1'
export DJANGO_CORS_ALLOW_ALL_ORIGINS=false
export DJANGO_CSRF_TRUSTED_ORIGINS='https://christianaiapophatictestdomain.com'
export DJANGO_SESSION_COOKIE_SECURE=true
export DJANGO_CSRF_COOKIE_SECURE=true
pastor_require_prod_http_settings master || fail "master must accept explicit production HTTP settings"

echo "OK production HTTP settings"
