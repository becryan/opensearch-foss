#!/usr/bin/env bash
# The talk, as a sequence of OpenSearch queries.
# Set PAUSE=1 to stop between sections:   PAUSE=1 ./demo/queries.sh
set -uo pipefail
cd "$(dirname "$0")/.."

[ -f .env ] && set -a && . ./.env && set +a
: "${OPENSEARCH_INITIAL_ADMIN_PASSWORD:?Create a .env file first - see example.env}"

OS="https://localhost:9200"
IDX="satellite-metadata"
FMT="python3 demo/fmt.py"

Q()     { curl -sk -u "admin:${OPENSEARCH_INITIAL_ADMIN_PASSWORD}" -H 'Content-Type: application/json' "$@"; }
hdr()   { echo; echo "==============================================================="; echo "$1"; echo "==============================================================="; }
pause() { [ "${PAUSE:-0}" = "1" ] && { echo; read -rp '   [enter to continue] '; }; return 0; }

# ---------------------------------------------------------------------------
hdr '1. What came in, and from where'
Q "$OS/$IDX/_search" -d '{
  "size": 0,
  "aggs": {
    "by_source": {
      "terms": { "field": "source", "size": 20 },
      "aggs":  { "formats": { "terms": { "field": "source_format" } } }
    }
  }
}' | $FMT by_source
echo "  quarantined:           $(Q "$OS/$IDX-quarantine/_count" | $FMT count)"
pause

# ---------------------------------------------------------------------------
hdr '2. One document, before and after'
Q "$OS/$IDX/_search" -d '{
  "size": 1,
  "query": { "term": { "source": "nasa-cmr" } }
}' | $FMT compare
Q "$OS/$IDX/_search" -d '{
  "size": 1,
  "query": { "term": { "source": "copernicus-dataspace" } }
}' | $FMT compare
pause

# ---------------------------------------------------------------------------
hdr '3. THE POINT. Ask the same question of the raw field, then the clean one.'
echo
echo '  BEFORE - terms agg on raw_platform, exactly as the catalogues said it:'
Q "$OS/$IDX/_search" -d '{
  "size": 0,
  "aggs": {
    "p": {
      "terms": {
        "field": "raw_platform",
        "size": 30,
        "missing": "(no platform field at all)"
      }
    }
  }
}' | $FMT terms 40
echo
echo '  AFTER - the same question, asked of the normalised fields:'
Q "$OS/$IDX/_search" -d '{
  "size": 0,
  "aggs": {
    "c": {
      "terms": { "field": "constellation", "size": 20 },
      "aggs":  { "p": { "terms": { "field": "platform", "size": 20 } } }
    }
  }
}' | $FMT nested_platform
pause

# ---------------------------------------------------------------------------
hdr '4. Four geometry encodings went in. One geo_shape came out.'
Q "$OS/$IDX/_search" -d '{
  "size": 0,
  "aggs": {
    "g": {
      "terms": { "field": "raw_geometry_encoding", "size": 10 },
      "aggs":  { "src": { "terms": { "field": "source", "size": 10 } } }
    }
  }
}' | $FMT encodings
pause

# ---------------------------------------------------------------------------
hdr '5. Everything the normaliser had to repair, counted'
Q "$OS/$IDX/_search" -d '{
  "size": 0,
  "aggs": { "n": { "terms": { "field": "ingest_notes", "size": 30 } } }
}' | $FMT terms 48
pause

# ---------------------------------------------------------------------------
hdr '6. One spatial query, answered across all four catalogues at once'
echo '   Footprints intersecting a box over south-east NSW:'
Q "$OS/$IDX/_search" -d '{
  "size": 5,
  "_source": ["scene_id","source","platform","datetime","cloud_cover"],
  "sort": [{ "datetime": "desc" }],
  "query": {
    "bool": {
      "filter": [
        { "geo_shape": {
            "geometry": {
              "shape": {
                "type": "envelope",
                "coordinates": [[147.0, -33.0], [151.0, -36.0]]
              },
              "relation": "intersects"
        } } }
      ]
    }
  },
  "aggs": { "by_source": { "terms": { "field": "source", "size": 10 } } }
}' | $FMT geo
pause

# ---------------------------------------------------------------------------
hdr '7. Numeric stats on cloud cover - impossible while it was a string'
Q "$OS/$IDX/_search" -d '{
  "size": 0,
  "aggs": {
    "by_constellation": {
      "terms": { "field": "constellation", "size": 10 },
      "aggs": {
        "cloud": { "stats":  { "field": "cloud_cover" } },
        "clear": { "filter": { "range": { "cloud_cover": { "lte": 10 } } } }
      }
    }
  }
}' | $FMT cloud_stats
pause

# ---------------------------------------------------------------------------
hdr '8. Footprints OpenSearch itself refused'
echo '   The mapping sets ignore_malformed on geometry, so one invalid polygon'
echo '   cannot fail a whole bulk request. These documents indexed, but their'
echo '   geometry did not - they are invisible to every spatial query:'
Q "$OS/$IDX/_search" -d '{
  "size": 3,
  "_source": ["scene_id","source","raw_geometry_encoding","bbox"],
  "query": {
    "bool": {
      "must":     [{ "exists": { "field": "centroid" } }],
      "must_not": [{ "exists": { "field": "geometry" } }]
    }
  }
}' | $FMT rejected
pause

# ---------------------------------------------------------------------------
hdr '9. The quarantine index - what the normaliser refused, and why'
Q "$OS/$IDX-quarantine/_search" -d '{
  "size": 5,
  "_source": ["source","scene_id","quarantine_reasons","raw_datetime","raw_geometry_encoding"],
  "aggs": { "why": { "terms": { "field": "quarantine_reasons", "size": 20 } } }
}' | $FMT quarantine

echo
echo '==============================================================='
echo 'Dashboards: http://localhost:5601   (admin / your .env password)'
echo '  index pattern : satellite-metadata'
echo '  time field    : datetime'
echo '  Maps layer on "geometry" puts all four catalogues on one map.'
echo '==============================================================='
