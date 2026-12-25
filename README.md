# OpenSearch, demonstrated at FOSS4G Oceania 2025

OpenSearch is an open source search and analytics platform with real geospatial
capability: `geo_shape` and `geo_point` fields, spatial queries, and maps in its
dashboards.

This repo is a single-node stack demonstrating a tiled geospatial workflow:
an external application processes tiles over an area of interest and reports its
progress into OpenSearch, so you can watch completion fill in on a dashboard.

Docker is the only prerequisite. The worker is standard library Python.

## Quick start

**1. Set an admin password**, strong enough for
[zxcvbn](https://github.com/dropbox/zxcvbn).

    cp example.env .env
    # then edit .env

**2. Start the stack.** Takes a couple of minutes: it ingests the satellite
scene metadata the workflow counts against, and imports the dashboards.

    docker compose up -d
    ./demo/setup.sh

**3. Open the dashboard**, with `admin` and your `.env` password. It restores a
relative time range and auto-refreshes every 5 seconds.

    http://localhost:5601/app/dashboards#/view/tile-workflow-overview

**4. Run the tile processing workflow in a terminal as a separate process**, and
watch tiles turn green as they complete:

    ./workflow/tile_worker.py seed
    ./workflow/tile_worker.py run

If nothing appears, check `docker compose ps` and re-run `./demo/setup.sh`,
which is safe to repeat. Step 2 needs network access because the scene
catalogues are live public APIs; everything after that works offline.

## What the workflow does

`workflow/tile_worker.py` is an external application that points at OpenSearch
and does two things a real processing pipeline might do:

1. Asks OpenSearch where the work is. It lays a grid over the area of interest
   and counts, in one `filters` aggregation with a `geo_shape` filter per tile,
   how many indexed scenes intersect each tile.
2. Writes one document per tile and updates it in place as the tile moves from
   pending to running to complete or failed, so a dashboard can show the grid
   filling in while the job runs.

The default grid is 1 degree tiles over south-east Australia, which is 143
tiles. Tiles with no scenes are marked `skipped` rather than left pending
forever. A run takes a couple of minutes at the default rate.

About 8 percent of tiles fail on purpose, so the failure table, the log and the
retry path all have something in them. `--fail-rate 0` for a clean run.

    ./workflow/tile_worker.py status    # text summary
    ./workflow/tile_worker.py retry     # requeue only the failures
    ./workflow/tile_worker.py reset     # start over

Other options: `--tile-size` in degrees, `--bbox west,south,east,north`,
`--rate` tiles per second, `--run-id` to keep several runs side by side, and
`--seed-value` so a rehearsal repeats exactly.

    workflow/tile_worker.py                     the workflow itself
    templates/tile-workflow-template.json       mapping for tile progress
    templates/tile-workflow-logs-template.json  mapping for the event log
    dashboards/tile-workflow.ndjson             the dashboard, as a file

## The dashboard

Panels: tile count, fraction complete, status donut, a failed-tile table, the
completion grid, a throughput chart on `finished_at`, the tile map, a failure
causes table, and the log itself.

![The tile workflow dashboard just after a run: a grid of green tiles over
south-east Australia with two red failures, a fraction complete of 0.93 across
143 tiles, a status donut at 93% complete, tables of failed tiles and failure
causes, and the event log](images/tiled-workflow.png)

That run finished with 133 tiles complete, 10 failed and 316 log lines.

The tooltip is one tile, `E152_S34`, showing `scenes_in_tile` and `duration_ms`
straight off the document, because the map draws real `geo_shape` polygons.

`upstream_timeout` accounts for 7 of the 10 failures. The Failure causes table
aggregates `error_type`, and the log beside it shows the same events in full,
including a `tile_warning` about retrying an asset fetch after a 503.

The basemap shows through the tiles because the layer opacity is low. The grid
covers the area of interest edge to edge, so a solid fill would hide the
coastline.

If you rearrange it, `./demo/dashboards-export.sh` writes it back to
`dashboards/*.ndjson` so you can commit it.

### Two ways the same completion is drawn

The completion grid is a heat map whose axes are the tile's longitude and
latitude. It reads as a map, but because it is a plain chart it needs no basemap
tiles, always frames itself on the data, and never opens at the wrong zoom. This
is the panel to demo on venue wifi.

The tile map draws the actual tile polygons as `geo_shape`, with one layer per
status so complete is green, failed red, running amber, pending grey and
skipped pale. It opens over south-east Australia thanks to the patched image
described under [Making a map open zoomed in](#making-a-map-open-zoomed-in).

### The log

The worker writes an event log to `tile-workflow-logs`, separate from
`tile-workflow`. They hold different things. `tile-workflow` is current state,
one document per tile, updated in place. The log is append-only, one document
per thing that happened.

The dashboard shows it through a saved search, so you get the actual log lines.
Type `level: ERROR` in the dashboard query bar to cut it down to failures. A
typical run produces a few hundred lines across INFO, WARN and ERROR.

Turn it off with `--no-logs`. `reset` clears the log along with the tiles.

### Making a map open zoomed in

`Dockerfile.dashboards` patches a zoom-level constant in the built browser
bundle, which is why the maps open over south-east Australia at zoom 3. To
change it, edit the `ARG MAP_ZOOM` default or override it for one build:

    docker compose build --build-arg MAP_ZOOM=4 opensearch-dashboards
    docker compose up -d opensearch-dashboards

This is a patch of vendored code (OpenSearch Dashboards 2.18.0) and should be
checked on upgrade. To go back to stock, swap `build:` for
`image: opensearchproject/opensearch-dashboards:2.18.0` in `docker-compose.yml`.

The base map tiles come from `tiles.maps.opensearch.org` and
`maps.opensearch.org`, so the map panels need internet even though the data does
not. Without it the tiles still draw, just on a blank background.

## Resetting

    docker compose down                  # keep the indexed data
    docker compose down -v               # throw the data away too

To re-run just the workflow without touching the scene index:

    ./workflow/tile_worker.py reset
    ./workflow/tile_worker.py seed
    ./workflow/tile_worker.py run

## Also in this repo

- [README-satellite-metadata.md](README-satellite-metadata.md) - the second
  example: ingesting satellite metadata from four distinct public catalogues into
  one clean index. It produces the scene data that step 2 ingests.
- [links-FOSS.md](links-FOSS.md) - links given at my FOSS4G Oceania 2025 talk