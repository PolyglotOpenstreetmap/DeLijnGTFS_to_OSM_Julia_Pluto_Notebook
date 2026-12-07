# De Lijn GTFS to OSM Pluto notebook

A Pluto notebook for exploring De Lijn GTFS routes, matching stops and route relations in OpenStreetMap, exporting GPX tracks and OSM XML, and opening the exports in JOSM.

## Requirements

- Julia 1.10 or later
- Pluto.jl
- The packages listed in the notebook's embedded Pluto project
- A MobilityTwin bearer token, if you want the notebook to download the De Lijn GTFS Parquet ZIP
- `zip` and a Java Web Start launcher for the optional ZIP and JOSM actions

## Run

Start Pluto with the notebook:

```sh
julia -e 'using Pluto; Pluto.run(notebook="/path/to/GTFS_to_OSM.jl")'
```

The notebook downloads the De Lijn GTFS Parquet ZIP when its `gtfs_parquet` directory is missing. Enter your own MobilityTwin bearer token in the notebook prompt. The token is sent with the download request and is not written to a file. The archive is extracted locally with `7z` or `unzip`. Set `DELIJN_GTFS_DIR` to use another Parquet directory. The notebook reads a local OSM export from `../export.osm` by default, configurable with `DELIJN_OSM_EXPORT`. Overpass requests can be enabled in the notebook when needed.

The `export.geojson` cache and downloaded GTFS data are local inputs and are not included in this repository. Provide a suitable GeoJSON cache next to the notebook if you want to use its local stop data source.

## Local configuration and secrets

The bearer token is entered into the Pluto notebook when needed. It is not stored in `.env`, source code, or repository files. The `.gitignore` excludes local exports, archives, Parquet data, and local secret files.
