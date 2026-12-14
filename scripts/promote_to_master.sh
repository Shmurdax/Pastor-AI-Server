#!/usr/bin/env bash
# Push this pod's rehearsed branch to GitHub master.
# development on christian-ai-dev, response_testing on the reply-test pod.
# Does not SSH to the production pod and does not arm the 1:00am deploy.
# Refuses a force-push when master has commits the source branch lacks.
#
#   bash scripts/promote_to_master.sh --yes
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REMOTE="${REMOTE:-origin}"
YES=0
[[ "${1:-}" == "--yes" ]] && YES=1

if [[ "$YES" != "1" ]]; then
  echo "promote: refusing without --yes. The live site is unchanged." >&2
  exit 1
fi

if [[ -f "$ROOT/tokens.promote.env" ]]; then
  # shellcheck disable=SC1091
  set -a
  source "$ROOT/tokens.promote.env"
  set +a
fi

# shellcheck source=/dev/null
source "$ROOT/scripts/git_channel.sh"
# shellcheck source=/dev/null
source "$ROOT/scripts/sync_git_channel.sh"

cd "$ROOT"
# Same sticky rule as deploy: a response_testing checkout promotes that
# branch even when a copied env still names development.
SOURCE_BRANCH="$(pastor_resolve_git_channel "$ROOT")"
case "$SOURCE_BRANCH" in
  development|response_testing) ;;
  *)
    echo "promote: refusing because channel is $SOURCE_BRANCH" >&2
    exit 1
    ;;
esac

git fetch "$REMOTE" "$SOURCE_BRANCH" master

source_sha="$(git rev-parse "$REMOTE/$SOURCE_BRANCH")"
master_sha="$(git rev-parse "$REMOTE/master")"
echo "$SOURCE_BRANCH: $source_sha"
echo "master:      $master_sha"

MARKER="${PROMOTE_MARKER:-$ROOT/.dev_pipeline_success}"
[[ -f "$MARKER" ]] || { echo "promote: missing rehearsal marker $MARKER" >&2; exit 1; }
# shellcheck disable=SC1090
source "$MARKER"
[[ "${SHA:-}" == "$source_sha" ]] || { echo "promote: marker SHA ${SHA:-empty} != $source_sha" >&2; exit 1; }
[[ "${HEALTH:-}" == "ok" && "${ISOLATION:-}" == "ok" ]] || {
  echo "promote: rehearsal marker is not healthy" >&2
  exit 1
}

if [[ "${ALLOW_DESTRUCTIVE_MIGRATIONS:-0}" != "1" ]]; then
  while IFS= read -r migration; do
    [[ -n "$migration" && -f "$migration" ]] || continue
    if grep -q -E 'migrations\.(RemoveField|DeleteModel)' "$migration"; then
      echo "promote: $migration drops schema; ship that in a later night" >&2
      exit 1
    fi
  done < <(git diff --name-only "$master_sha" "$source_sha" -- 'backend/app/**/migrations/*.py' || true)
fi

mkdir -p "$ROOT/release"
MANIFEST="$ROOT/release/${source_sha}.manifest"
{
  echo "SHA=${source_sha}"
  echo "HEALTH=${HEALTH}"
  echo "ISOLATION=${ISOLATION}"
  echo "GPU_SMOKE=${GPU_SMOKE:-0}"
  echo "MIGRATIONS=$(git diff --name-only "$master_sha" "$source_sha" -- 'backend/app/**/migrations/*.py' | tr '\n' ' ')"
  if [[ -f "$ROOT/release/required-keys.txt" ]]; then
    while read -r key; do
      [[ -n "$key" && "$key" != \#* ]] && echo "REQUIRED ${key}"
    done < "$ROOT/release/required-keys.txt"
  fi
} > "$MANIFEST"
chmod 600 "$MANIFEST"

ASKPASS=""
cleanup_askpass() { [[ -n "${ASKPASS}" ]] && rm -f "$ASKPASS"; }
trap cleanup_askpass EXIT

if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  ASKPASS="$(mktemp)"
  printf '#!/bin/sh\necho "$GITHUB_TOKEN"\n' > "$ASKPASS"
  chmod 700 "$ASKPASS"
  export GIT_ASKPASS="$ASKPASS" GITHUB_TOKEN
fi

if [[ "$source_sha" == "$master_sha" ]]; then
  echo "master already matches $SOURCE_BRANCH — skipping branch push"
elif git merge-base --is-ancestor "$master_sha" "$source_sha"; then
  echo "Promoting $SOURCE_BRANCH → master"
  git push "$REMOTE" "$REMOTE/${SOURCE_BRANCH}:master"
else
  echo "promote: origin/master has commits that are not in origin/$SOURCE_BRANCH." >&2
  echo "promote: merge master into $SOURCE_BRANCH, rerun dev_pipeline.sh, then promote again." >&2
  echo "promote: refusing to force-push." >&2
  exit 1
fi

# Publish the manifest without changing the master SHA.
# The login stays active for this push. commit-tree refuses when the pod has no user.email.
export GIT_AUTHOR_NAME="${GIT_AUTHOR_NAME:-pastor-promote}"
export GIT_AUTHOR_EMAIL="${GIT_AUTHOR_EMAIL:-promote@dev.invalid}"
export GIT_COMMITTER_NAME="${GIT_COMMITTER_NAME:-pastor-promote}"
export GIT_COMMITTER_EMAIL="${GIT_COMMITTER_EMAIL:-promote@dev.invalid}"
if git check-ref-format "refs/pastor/manifests/${source_sha}" 2>/dev/null; then
  blob="$(git hash-object -w "$MANIFEST")"
  tree="$(printf '100644 blob %s\tmanifest\n' "$blob" | git mktree)"
  commit="$(git commit-tree "$tree" -m "release ${source_sha}")"
  git update-ref "refs/pastor/manifests/${source_sha}" "$commit"
  git push "$REMOTE" "refs/pastor/manifests/${source_sha}"
else
  echo "promote: bad manifest ref for ${source_sha}" >&2
  exit 1
fi

echo "Done. The production pod is unchanged."
echo "On the GPU pod, when you want the 1:00am Central window:"
echo "  bash scripts/arm_prod_deploy.sh"
