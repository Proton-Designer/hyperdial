#!/usr/bin/env bash
# One-off, approved by Ayman 2026-12-24: VACUUM FULL on pg_net's reply table (removes no rows), then a read-only report.
# Refuses to run while a dial session, contact leg or inbound call is live. Output is encrypted (public repo).
set -euo pipefail
: "${SUPABASE_ACCESS_TOKEN:?}" "${SUPABASE_PROJECT_REF:?}"
here="$(cd "$(dirname "$0")" && pwd)"
api="https://api.supabase.com/v1/projects/${SUPABASE_PROJECT_REF}"
out=$(mktemp); tmp=$(mktemp -d)
call() { curl -sS --max-time 120 -H "Authorization: Bearer ${SUPABASE_ACCESS_TOKEN}" "$@" 2>/dev/null || echo '"request failed"'; }
sql() { jq -Rs '{query: .}' | call -X POST "$api/$1" -H 'Content-Type: application/json' -d @-; echo; }
if [ -f "$here/shrink" ]; then
  live=$(echo "select (select count(*) from public.dial_sessions where state not in ('stopped','completed')) + (select count(*) from public.call_legs where kind = 'contact' and state <> 'ended') + (select count(*) from public.inbound_calls where state <> 'ended') as n" | sql database/query/read-only | jq -r '.[0].n')
  echo "## live before shrink: $live" >>"$out"
  if [ "$live" = "0" ]; then
    { echo "## shrink"; echo 'vacuum full net._http_response' | sql database/query; } >>"$out"
  else
    echo "## shrink skipped" >>"$out"
  fi
fi
awk -v d="$tmp" '/^-- name: /{f=$3; next} {print > (d "/" f ".sql")}' "$here/queries.sql"
for name in $(sed -n 's/^-- name: //p' "$here/queries.sql"); do
  { echo "## $name"; sql database/query/read-only <"$tmp/$name.sql"; } >>"$out"
done
gzip -c "$out" | openssl cms -encrypt -binary -aes256 -outform PEM "$here/report-cert.pem"
