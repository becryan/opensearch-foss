#!/usr/bin/env bash
# Writes the dashboards in OpenSearch Dashboards back into dashboards/*.ndjson.
# Rearrange anything in the browser, run this, commit the result.
#
#   ./demo/dashboards-export.sh                          # every known dashboard
#   ./demo/dashboards-export.sh tile-workflow-overview   # just one
#   ./demo/dashboards-export.sh --prune                  # drop removed panels
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f .env ] && set -a && . ./.env && set +a
: "${OPENSEARCH_INITIAL_ADMIN_PASSWORD:?Create a .env file first - see example.env}"

exec python3 demo/dashboards_export.py "$@"
