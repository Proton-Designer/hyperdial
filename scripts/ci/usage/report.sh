#!/usr/bin/env bash
# Read-only usage report: table sizes, row counts, timer history, log volume by source. No row contents.
# Uses the Management API's read-only SQL endpoint, so nothing here can change the database.
# This repository is public, so the report is printed encrypted to scripts/ci/usage/report-cert.pem.
set -euo pipefail
: "${SUPABASE_ACCESS_TOKEN:?}" "${SUPABASE_PROJECT_REF:?}"
here="$(cd "$(dirname "$0")" && pwd)"
api="https://api.supabase.com/v1/projects/${SUPABASE_PROJECT_REF}"
out=$(mktemp); tmp=$(mktemp -d)
call() { curl -sS --max-time 90 -H "Authorization: Bearer ${SUPABASE_ACCESS_TOKEN}" "$@" 2>/dev/null || echo '"request failed"'; }
awk -v d="$tmp" '/^-- name: /{f=$3; next} {print > (d "/" f ".sql")}' "$here/queries.sql"
for name in $(sed -n 's/^-- name: //p' "$here/queries.sql"); do
  jq -Rs '{query: .}' "$tmp/$name.sql" >"$tmp/body.json"
  { echo "## $name"; call -X POST "$api/database/query/read-only" -H 'Content-Type: application/json' -d @"$tmp/body.json"; echo; } >>"$out"
done
start=$(date -u -d '-23 hours' +%Y-%m-%dT%H:%M:%SZ); end=$(date -u +%Y-%m-%dT%H:%M:%SZ)
while IFS= read -r q; do
  [ -n "$q" ] || continue
  { echo "## logs: $q"; call -G "$api/analytics/endpoints/logs.all" --data-urlencode "sql=$q" --data-urlencode "iso_timestamp_start=$start" --data-urlencode "iso_timestamp_end=$end"; echo; } >>"$out"
  sleep 1
done <"$here/logs.txt"
{ echo "## project"; call "$api" | jq -c '{name, region, status, organization_id, created_at}'; } >>"$out" || true
gzip -c "$out" | openssl cms -encrypt -binary -aes256 -outform PEM "$here/report-cert.pem"
