FROM julia:1.10

RUN apt-get update && \
    apt-get install -y --no-install-recommends zip ca-certificates && \
    rm -rf /var/lib/apt/lists/*

# Hugging Face Spaces runs containers as UID 1000.
RUN useradd -m -u 1000 user
USER user
ENV HOME=/home/user \
    JULIA_DEPOT_PATH=/home/user/.julia \
    DELIJN_GTFS_DIR=/home/user/app/gtfs_parquet \
    DELIJN_OSM_EXPORT=/home/user/app/export.osm \
    DELIJN_OSM_GEOPARQUET=/home/user/app/export.parquet \
    DELIJN_OVERPASS_CACHE_DIR=/tmp/delijn-overpass

WORKDIR /home/user/app

# Pre-install PlutoSliderServer and the notebook dependencies into the image depot.
RUN julia -e 'using Pkg; \
    Pkg.activate("/home/user/pluto_server"); \
    Pkg.add(["PlutoSliderServer"]); \
    Pkg.precompile()'

RUN julia -e 'using Pkg; \
    Pkg.activate("/home/user/nb_cache"); \
    Pkg.add(["DataFrames", "EzXML", "GeoInterface", "GeoParquet", "JSON", "Parquet2", "PlutoUI"]); \
    Pkg.precompile()'

COPY --chown=user:user . /home/user/app

EXPOSE 7860

CMD ["julia", "--project=/home/user/pluto_server", "-e", "import PlutoSliderServer; PlutoSliderServer.run_notebook(\"GTFS_to_OSM.jl\"; SliderServer_host=\"0.0.0.0\", SliderServer_port=7860, Export_offer_binder=false)"]
