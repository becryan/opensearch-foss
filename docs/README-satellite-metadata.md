# Ingesting messy satellite metadata

The second of the two examples in this repo. See [README.md](../README.md) for the
stack itself, the tiled workflow, and the shared Dashboards tooling.

Four live public catalogues are ingested into one clean, searchable index. The
transformation is done entirely in Logstash, so there is no application code to
deploy alongside it.

## What the catalogues disagree about

Four public Earth observation catalogues got the same question: which
Sentinel-2 and Landsat scenes cover south-east Australia in June 2024. Each one
answered in a different shape.

| Source | Format | Acquisition time | Footprint | Platform | Cloud cover |
|---|---|---|---|---|---|
| Geoscience Australia, DEA Explorer | STAC | `properties.datetime` | GeoJSON Polygon | `sentinel-2b` | float |
| Element 84 Earth Search | STAC | `properties.datetime` | GeoJSON Polygon | `sentinel-2c` | float |
| NASA CMR (HLS S30 + L30) | CMR JSON | `time_start` | latitude-first number string | **no such field** | `"2"` as a string |
| Copernicus Data Space | OData | `ContentDate.Start` | WKT string | **no such field**, only in the filename | inside a name/value array |

None of these are wrong. They are all reasonable choices made by different teams
at different times. That is exactly why a single index needs a normalisation
step, and why a `terms` aggregation on the raw values is useless: the same
satellite appears under several names, and two of the four catalogues do not
name it at all.

## How it is put together

    pipeline/pipeline.conf       four http_poller inputs, one per catalogue
    ruby/ingest.rb               adapters and normaliser, one file
    templates/satellite-metadata-template.json   the canonical mapping
    dashboards/satellite-metadata.ndjson         the dashboard, as a file

`ruby/ingest.rb` holds the whole transform. Inside it the split is still
deliberate: adapters pluck, the normaliser cleans. An `adapt_*` function
knows one catalogue's field names and nothing else, and stages what it finds
under `[raw][...]`. Adding a fifth catalogue means one more `adapt_*` function
and one more branch in `filter`, and nothing else changes.

`normalise` then does all the work in one place, for every source:

- Mission names are matched against a pattern table, so `sentinel-2b`,
  `S2B`, and `S2B_MSIL1C_...` all become `sentinel-2b`. Where the individual
  satellite is genuinely not recoverable (harmonised HLS products), it resolves
  the constellation only and says so rather than guessing.
- Four geometry encodings (GeoJSON, WKT, latitude-first pairs, bounding-box
  string) become one `geo_shape`, plus a `geo_point` centroid and a `bbox`.
- Ring winding is corrected to counterclockwise. A clockwise outer ring is
  legal GeoJSON, but OpenSearch reads it as "everywhere except here", which is
  how one scene ends up appearing to cover the planet.
- Dates are parsed from several layouts and re-emitted as UTC ISO-8601.
- Cloud cover is coerced to a float from strings, percent signs and nulls,
  and dropped if it lands outside 0 to 100.
- Every repair is recorded in `ingest_notes`, so the index carries its own
  audit trail. Anything unusable goes to `satellite-metadata-quarantine`
  instead of being dropped or indexed as garbage.

Two decisions in the mapping:

- `dynamic: false` means a field the normaliser did not explicitly map is kept
  in `_source` but never indexed. Two of these catalogues use the same property
  name for different types, so indexing source properties verbatim is how you
  earn a mapping conflict. `source_properties` is `enabled: false` for the same
  reason: retrievable per document, invisible to the mapper.
- `ignore_malformed` on `geometry` means one self-intersecting footprint cannot
  reject an entire bulk request. The trade-off is that such a document indexes
  without a footprint and is invisible to spatial queries. Finding them means
  asking for documents that have a `centroid` but no `geometry`.

## Running it

`./demo/setup.sh` already does the ingest, so if you have followed
[README.md](../README.md) the index is populated. A clean run indexes about 500
documents. Logstash fetches immediately on startup and then every 30 minutes.

Then open the dashboard:

    http://localhost:5601/app/dashboards#/view/satellite-metadata-overview

Occasionally a poller misses its very first request in the seconds after the
container starts, and logs nothing about it, which leaves one catalogue absent.
`setup.sh` checks which sources actually arrived and restarts Logstash to
re-fire the pollers if any are missing, up to three attempts. That is safe
because indexing is keyed on source plus scene id, so re-polling updates
documents in place and can never duplicate them.

## The dashboard

`dashboards/satellite-metadata.ndjson` holds the index pattern, the
visualisations, a map and the dashboard that arranges them. Import and export
are covered in [README.md](../README.md).

![The satellite metadata dashboard: a count of 638 scenes, a BEFORE donut of
platform as the catalogues sent it beside an AFTER donut of the normalised
constellation and platform, scenes per catalogue, acquisitions over time, and a
map of south-east Australia with footprints from each catalogue in its own
colour](../images/satellite-dashboard.png)

Panels:

- Scene count and mean cloud cover. The mean is only possible because one
  catalogue's string cloud cover was coerced to a float.
- Scenes per catalogue, and the geometry encodings received.
- BEFORE and AFTER side by side. The BEFORE donut aggregates `raw_platform`
  with the missing bucket switched on, so its largest slice is "no platform
  field at all". The AFTER donut aggregates `constellation` then `platform`.
- What the normaliser repaired, as a table of `ingest_notes`.
- Acquisitions over time by constellation, and cloud cover distribution.
- A map with one `geo_shape` layer per catalogue, each a different colour.

The dashboard stores its own time range (June 2024) via `timeRestore`. These
acquisitions are historical, so a dashboard without this opens on "Last 15
minutes" and looks broken. If you build new visualisations by hand, set the time
picker before you save.


## Resetting just this index

    source .env
    curl -sk -u "admin:$OPENSEARCH_INITIAL_ADMIN_PASSWORD" \
      -X DELETE "https://localhost:9200/satellite-metadata*"
    docker compose restart logstash && ./demo/setup.sh
