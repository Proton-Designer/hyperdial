#!/usr/bin/env bash
# Lists or applies pending migrations using only a Supabase personal access token (no database password).
# It goes through the Management API's SQL endpoint, the same way production migrations have been applied by hand.
#
#   scripts/ci/supabase-migrations.sh pending              print pending versions, one per line
#   scripts/ci/supabase-migrations.sh apply <version>...   apply those versions in order, each in one transaction
#
# Needs SUPABASE_ACCESS_TOKEN and SUPABASE_PROJECT_REF. Never prints the token.
set -euo pipefail

: "${SUPABASE_ACCESS_TOKEN:?SUPABASE_ACCESS_TOKEN is not set}"
: "${SUPABASE_PROJECT_REF:?SUPABASE_PROJECT_REF is not set}"
cd "$(dirname "$0")/../.."
dir=supabase/migrations

# Runs SQL read from stdin. Prints the JSON result; exits non-zero on an API error.
sql() {
  local body out
  body=$(jq -Rs '{query: .}')
  out=$(curl -sS -X POST "https://api.supabase.com/v1/projects/${SUPABASE_PROJECT_REF}/database/query" \
    -H "Authorization: Bearer ${SUPABASE_ACCESS_TOKEN}" -H 'Content-Type: application/json' -d "$body")
  # Success is a JSON array of rows. Anything else is an error object.
  case "$out" in '['*) printf '%s\n' "$out" ;; *) echo "SQL error: $(printf '%s' "$out" | cut -c1-500)" >&2; return 1 ;; esac
}

applied() {
  echo 'select version from supabase_migrations.schema_migrations order by version' | sql | jq -r '.[].version'
}

pending() {
  local have
  have=$(applied)
  for f in "$dir"/*.sql; do
    b=$(basename "$f" .sql)
    v=${b%%_*}
    [[ "$v" =~ ^[0-9]{14}$ ]] || continue
    grep -qx "$v" <<<"$have" || echo "$v"
  done | sort
}

apply() {
  for v in "$@"; do
    files=("$dir"/"${v}"_*.sql)
    [ "${#files[@]}" -eq 1 ] && [ -f "${files[0]}" ] || { echo "No single migration file for $v" >&2; exit 1; }
    f=${files[0]}
    name=$(basename "$f" .sql); name=${name#*_}
    echo "Applying $v ($name)"
    { echo 'begin;'; cat "$f"; echo; echo "insert into supabase_migrations.schema_migrations(version, name) values ('$v', '$name');"; echo 'commit;'; } | sql >/dev/null
    n=$(echo "select count(*)::int as c from supabase_migrations.schema_migrations where version = '$v'" | sql | jq -r '.[0].c')
    [ "$n" = "1" ] || { echo "$v is not recorded after applying it" >&2; exit 1; }
    echo "Applied and recorded $v"
  done
}

case "${1:-}" in
  pending) pending ;;
  apply) shift; [ "$#" -gt 0 ] || { echo "Name at least one version" >&2; exit 1; }; apply "$@" ;;
  *) echo "Usage: $0 pending | apply <version>..." >&2; exit 2 ;;
esac
