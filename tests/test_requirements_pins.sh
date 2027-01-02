#!/usr/bin/env bash
# Production installs must stay on supported, patched web-framework versions.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REQ="$ROOT/backend/app/requirements.txt"

fail() { echo "FAIL: $*" >&2; exit 1; }

grep -qx 'django==5.2.20' "$REQ" || fail "django must be pinned to 5.2.20 LTS"
grep -qx 'djangorestframework==3.18.3' "$REQ" || fail "djangorestframework must be pinned to 3.18.3"
grep -qx 'pypdf==7.4.2' "$REQ" || fail "pypdf must be pinned to the latest published 7.4.2"
if grep -Eq '^django>=4\.2,<5\.0$' "$REQ"; then
  fail "requirements.txt still allows unsupported Django 4.2"
fi
if grep -Eq '^djangorestframework$' "$REQ"; then
  fail "djangorestframework must not be unpinned"
fi

echo "OK requirements pins"
