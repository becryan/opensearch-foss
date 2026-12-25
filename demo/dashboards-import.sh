#!/usr/bin/env bash
# Imports the saved objects in dashboards/*.ndjson into OpenSearch Dashboards.
# Safe to re-run: overwrite=true replaces objects with the same id.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f .env ] && set -a && . ./.env && set +a
: "${OPENSEARCH_INITIAL_ADMIN_PASSWORD:?Create a .env file first - see example.env}"

D="${DASHBOARDS_URL:-http://localhost:5601}"
FILE="${1:-dashboards/satellite-metadata.ndjson}"
# docker-compose.yml turns multi-tenancy off, so no tenant header is sent and
# there is a single saved-object store. If you re-enable tenancy, set
# TENANT=global (or __user__ for your private tenant) to target one.
TENANT="${TENANT:-}"
# Built as a non-empty array: bash 3.2 on macOS errors on expanding an empty
# array while set -u is on.
HDRS=(-H "osd-xsrf: true")
[ -n "$TENANT" ] && HDRS+=(-H "securitytenant: ${TENANT}")

[ -f "$FILE" ] || { echo "No such file: $FILE"; exit 1; }

printf 'Waiting for Dashboards'
for _ in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w '%{http_code}' -u "admin:${OPENSEARCH_INITIAL_ADMIN_PASSWORD}" \
         "$D/api/status" || true)
  [ "$code" = "200" ] && { echo ' ready'; break; }
  printf '.'; sleep 3
done

echo
echo "--- Importing $FILE ---"
resp=$(curl -s -u "admin:${OPENSEARCH_INITIAL_ADMIN_PASSWORD}" "${HDRS[@]}" \
  -X POST "$D/api/saved_objects/_import?overwrite=true" \
  --form "file=@${FILE}")

echo "$resp" | python3 -c '
import json, sys
d = json.load(sys.stdin)
if "statusCode" in d and d.get("statusCode", 200) >= 400:
    print("  import failed:", d.get("message")); sys.exit(1)
print("  success:", d.get("success"), " imported:", d.get("successCount"))
for o in d.get("successResults", []) or []:
    print("    {:<14} {}".format(o.get("type"), o.get("id")))
errs = d.get("errors") or []
if errs:
    print("  errors:")
    for e in errs:
        print("    {} {}: {}".format(e.get("type"), e.get("id"),
                                     json.dumps(e.get("error"))[:200]))
    sys.exit(1)
'

# Makes Discover open on this index pattern instead of asking which one.
curl -s -o /dev/null -u "admin:${OPENSEARCH_INITIAL_ADMIN_PASSWORD}" "${HDRS[@]}" \
  -H 'Content-Type: application/json' \
  -X POST "$D/api/opensearch-dashboards/settings/defaultIndex" \
  -d '{"value":"satellite-metadata"}'
echo "  default index pattern set to satellite-metadata"

echo
echo "Open the dashboard:"
echo "  $D/app/dashboards#/view/satellite-metadata-overview"
echo "The time range (June 2024) is stored with the dashboard, so it opens with data."
