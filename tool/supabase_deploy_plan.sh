#!/usr/bin/env bash
# Decides what the "Deploy Supabase" workflow should ship, by diffing the
# commit being deployed against the commit of the last successful deploy.
# Writes to $GITHUB_OUTPUT:
#   base=<sha or empty>  migrations=true|false  functions="route search ..."
#
# Env: GH_TOKEN, GITHUB_REPOSITORY (for the last-deploy lookup), MANUAL=true to
# deploy everything. For local testing: BASE=<sha> skips the lookup.
set -euo pipefail

out="${GITHUB_OUTPUT:-/dev/stdout}"
head="$(git rev-parse HEAD)"
all_functions() {
  for d in supabase/functions/*/; do
    n="$(basename "$d")"
    [[ "$n" == _* ]] && continue          # _shared is code, not a function
    if [ -f "$d/index.ts" ]; then echo "$n"; fi
  done
  return 0
}

everything() {
  echo "migrations=true" >> "$out"
  echo "functions=$(all_functions | tr '\n' ' ' | sed 's/ $//')" >> "$out"
}

if [ "${MANUAL:-false}" = "true" ]; then
  echo "Manual run: deploying every function and any pending migration."
  echo "base=" >> "$out"; everything; exit 0
fi

base="${BASE-}"
if [ -z "$base" ] && [ -n "${GITHUB_REPOSITORY:-}" ]; then
  base="$(gh api "repos/$GITHUB_REPOSITORY/actions/workflows/deploy-supabase.yml/runs?branch=main&status=success&per_page=1" \
            --jq '.workflow_runs[0].head_sha // empty' 2>/dev/null || true)"
fi

if [ -z "$base" ] || ! git cat-file -e "$base^{commit}" 2>/dev/null; then
  echo "No earlier successful deploy found: deploying everything once."
  echo "base=" >> "$out"; everything; exit 0
fi

# A new target project (PROJECT_REF changed in the workflow) starts empty, so
# it needs every migration and every function, not just what changed.
ref_at() { git show "$1:.github/workflows/deploy-supabase.yml" 2>/dev/null | sed -n 's/^ *PROJECT_REF: *//p' | head -1; }
if [ "$(ref_at "$base")" != "$(ref_at "$head")" ]; then
  echo "PROJECT_REF changed since $base ($(ref_at "$base") -> $(ref_at "$head")): deploying everything to the new project."
  echo "base=$base" >> "$out"; everything; exit 0
fi

echo "base=$base" >> "$out"
changed="$(git diff --name-only "$base" "$head" -- supabase/)"
echo "Changed under supabase/ since $base:"; echo "${changed:-  (nothing)}"

if grep -q '^supabase/migrations/' <<<"$changed"; then
  echo "migrations=true" >> "$out"
else
  echo "migrations=false" >> "$out"
fi

if grep -qE '^supabase/(functions/_shared/|config\.toml$)' <<<"$changed"; then
  fns="$(all_functions)"
else
  fns="$(grep -oE '^supabase/functions/[^/_][^/]*/' <<<"$changed" | cut -d/ -f3 | sort -u |
         while read -r n; do if [ -f "supabase/functions/$n/index.ts" ]; then echo "$n"; fi; done || true)"
fi
echo "functions=$(echo "$fns" | tr '\n' ' ' | sed 's/^ *//; s/ *$//')" >> "$out"
