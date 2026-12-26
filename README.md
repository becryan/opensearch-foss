# OpenSearch, demonstrated at FOSS4G Oceania 2025

OpenSearch is an open source search and analytics platform with real geospatial
capability: `geo_shape` and `geo_point` fields, spatial queries, and maps in its
dashboards.

This repo is a single-node stack demonstrating a tiled geospatial workflow:
an external application processes tiles over an area of interest and reports its
progress into OpenSearch, so you can watch completion fill in on a dashboard.

![The tile workflow dashboard during a run: a map of south-east Australia where
a grid of tiles fills with green as each completes and a few turn red, beside a
fraction-complete figure rising to 0.93, a status donut, a table of failed tiles
and the event log](images/tile-workflow.gif)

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

## Also in this repo

- [docs/README-tile-workflow.md](docs/README-tile-workflow.md) - how the tiled
  workflow is put together, what each dashboard panel means, the event log, and
  the map zoom patch.
- [docs/README-satellite-metadata.md](docs/README-satellite-metadata.md) - the
  second example: ingesting satellite metadata from four distinct public
  catalogues into one clean index. It produces the scene data that step 2
  ingests.
- [docs/links-FOSS.md](docs/links-FOSS.md) - links from the talk.
