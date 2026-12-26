#!/usr/bin/env bash
# Installs the canonical mapping, then waits for the first documents to land.
# Run this once after "docker compose up -d".
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f .env ] && set -a && . ./.env && set +a
: "${OPENSEARCH_INITIAL_ADMIN_PASSWORD:?Create a .env file first - see example.env}"

OS="https://localhost:9200"
CURL=(curl -sk -u "admin:${OPENSEARCH_INITIAL_ADMIN_PASSWORD}")

printf 'Waiting for OpenSearch'
for _ in $(seq 1 60); do
  if "${CURL[@]}" "$OS/_cluster/health" >/dev/null 2>&1; then echo ' ready'; break; fi
  printf '.'; sleep 3
done
"${CURL[@]}" "$OS/_cluster/health" >/dev/null || { echo; echo "OpenSearch did not come up. Try: docker compose logs opensearch-node"; exit 1; }

echo
echo '--- Installing index template satellite-metadata ---'
"${CURL[@]}" -X PUT "$OS/_index_template/satellite-metadata" \
  -H 'Content-Type: application/json' \
  --data-binary @templates/satellite-metadata-template.json
echo

echo
echo '--- Creating both indices now, so an empty quarantine still answers queries ---'
for idx in satellite-metadata satellite-metadata-quarantine; do
  code=$("${CURL[@]}" -o /dev/null -w '%{http_code}' -X PUT "$OS/$idx")
  case "$code" in
    200) echo "  created $idx" ;;
    400) echo "  $idx already exists" ;;
    *)   echo "  $idx -> HTTP $code" ;;
  esac
done

echo
echo '--- Mapping that will be applied ---'
"${CURL[@]}" "$OS/_index_template/satellite-metadata" \
  | python3 -c 'import json,sys; t=json.load(sys.stdin)["index_templates"][0]["index_template"]["template"]["mappings"]; print(json.dumps({k:v.get("type",v) for k,v in t["properties"].items()}, indent=2))'

EXPECTED="ga-dea-stac element84-earth-search nasa-cmr copernicus-dataspace"

count_docs() {
  "${CURL[@]}" "$OS/satellite-metadata/_count" 2>/dev/null \
    | python3 -c 'import json,sys;print(json.load(sys.stdin).get("count",0))' 2>/dev/null || echo 0
}

present_sources() {
  "${CURL[@]}" "$OS/satellite-metadata/_search" -H 'Content-Type: application/json' -d '{
    "size": 0, "aggs": { "s": { "terms": { "field": "source", "size": 20 } } }
  }' 2>/dev/null | python3 -c 'import json,sys
try:
    b=json.load(sys.stdin).get("aggregations",{}).get("s",{}).get("buckets",[])
    print(" ".join(x["key"] for x in b))
except Exception:
    print("")'
}

# Waits for the document count to stop rising, rather than merely to become
# non-zero. The four catalogues answer at different speeds.
wait_for_settle() {
  local prev=-1 stable=0 n
  for _ in $(seq 1 50); do
    n=$(count_docs); n=${n:-0}
    if [ "$n" -gt 0 ] && [ "$n" -eq "$prev" ]; then
      stable=$((stable + 1))
      [ "$stable" -ge 4 ] && { echo; return 0; }
    else
      stable=0
    fi
    prev=$n
    printf '.'
    sleep 3
  done
  echo
}

echo
echo '--- Waiting for Logstash to poll the four catalogues ---'

# Occasionally a poller misses its very first request, moments after the
# container starts, and logs nothing about it. Rather than leave a source
# missing, check what actually arrived and restart Logstash to re-fire the
# pollers. Indexing is keyed on source plus scene id, so re-polling updates
# documents in place and can never duplicate them.
for attempt in 1 2 3; do
  wait_for_settle
  got=$(present_sources)
  missing=""
  for src in $EXPECTED; do
    case " $got " in *" $src "*) ;; *) missing="$missing $src" ;; esac
  done

  if [ -z "$missing" ]; then
    echo "  all four catalogues present, $(count_docs) documents"
    break
  fi

  echo "  attempt ${attempt}: missing ->${missing}"
  if [ "$attempt" -lt 3 ]; then
    echo '  restarting Logstash to re-fire the pollers'
    docker compose restart logstash >/dev/null 2>&1
    sleep 15
  else
    echo
    echo "  Gave up after 3 attempts. Still missing:${missing}"
    echo '  These are live public APIs - check network access, then:'
    echo '    docker compose logs --tail 50 logstash'
    echo '    docker compose restart logstash && ./demo/setup.sh'
  fi
done

echo
echo '--- Documents per source ---'
"${CURL[@]}" "$OS/satellite-metadata/_search" -H 'Content-Type: application/json' -d '{
  "size": 0, "aggs": { "s": { "terms": { "field": "source", "size": 10 } } }
}' | python3 -c 'import json,sys
b=json.load(sys.stdin).get("aggregations",{}).get("s",{}).get("buckets",[])
for x in b: print("    {:<26} {:>5}".format(x["key"], x["doc_count"]))'

# --- Dashboards saved objects -------------------------------------------
D="${DASHBOARDS_URL:-http://localhost:5601}"

printf 'Waiting for Dashboards'
for _ in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w '%{http_code}' \
         -u "admin:${OPENSEARCH_INITIAL_ADMIN_PASSWORD}" "$D/api/status" || true)
  [ "$code" = "200" ] && { echo ' ready'; break; }
  printf '.'; sleep 3
done

# Every file in dashboards/, so the tile-workflow dashboard comes along too.
# overwrite=true plus fixed object ids means this is safe to re-run.
for f in dashboards/*.ndjson; do
  [ -f "$f" ] || continue
  echo
  echo "--- Importing $f ---"
  curl -s -u "admin:${OPENSEARCH_INITIAL_ADMIN_PASSWORD}" -H 'osd-xsrf: true' \
    -X POST "$D/api/saved_objects/_import?overwrite=true" --form "file=@${f}" \
  | python3 -c 'import json,sys
d = json.load(sys.stdin)
if d.get("statusCode", 200) >= 400:
    print("  import failed:", d.get("message")); sys.exit(0)
print("  success:", d.get("success"), " imported:", d.get("successCount"))
for e in d.get("errors") or []:
    print("    {} {}: {}".format(e.get("type"), e.get("id"),
                                 json.dumps(e.get("error"))[:160]))'
done

# Makes Discover open on this index pattern instead of asking which one.
curl -s -o /dev/null -u "admin:${OPENSEARCH_INITIAL_ADMIN_PASSWORD}" -H 'osd-xsrf: true' \
  -H 'Content-Type: application/json' \
  -X POST "$D/api/opensearch-dashboards/settings/defaultIndex" \
  -d '{"value":"satellite-metadata"}'

echo
echo 'Setup done.'
echo '  dashboards :'
echo '    scenes : http://localhost:5601/app/dashboards#/view/satellite-metadata-overview'
echo '    tiles  : http://localhost:5601/app/dashboards#/view/tile-workflow-overview'
echo '  tile workflow: ./workflow/tile_worker.py seed && ./workflow/tile_worker.py run'
