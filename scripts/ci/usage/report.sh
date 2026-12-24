#!/usr/bin/env bash
# Read-only check after the deploy. Output is encrypted (public repo).
set -euo pipefail
: "${SUPABASE_ACCESS_TOKEN:?}" "${SUPABASE_PROJECT_REF:?}"
here="$(cd "$(dirname "$0")" && pwd)"
api="https://api.supabase.com/v1/projects/${SUPABASE_PROJECT_REF}"
out=$(mktemp); tmp=$(mktemp -d)
call() { curl -sS --max-time 120 -H "Authorization: Bearer ${SUPABASE_ACCESS_TOKEN}" "$@" 2>/dev/null || echo '"request failed"'; }
sql() { jq -Rs '{query: .}' | call -X POST "$api/$1" -H 'Content-Type: application/json' -d @-; echo; }
awk -v d="$tmp" '/^-- name: /{f=$3; next} {print > (d "/" f ".sql")}' "$here/queries.sql"
for name in $(sed -n 's/^-- name: //p' "$here/queries.sql"); do
  { echo "## $name"; sql database/query/read-only <"$tmp/$name.sql"; } >>"$out"
done
while IFS='|' read -r name start end q; do
  [ -n "$name" ] || continue
  { echo "## $name $start"; call -G "$api/analytics/endpoints/logs" --data-urlencode "sql=$q" --data-urlencode "iso_timestamp_start=$start" --data-urlencode "iso_timestamp_end=$end"; echo; } >>"$out"
  sleep 2
done <"$here/logs.txt"
gzip -c "$out" | openssl cms -encrypt -binary -aes256 -outform PEM "$here/report-cert.pem"
