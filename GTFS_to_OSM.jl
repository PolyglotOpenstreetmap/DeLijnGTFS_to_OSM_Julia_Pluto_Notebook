### A Pluto.jl notebook ###
# v1.1.0

using Markdown
using InteractiveUtils

# This Pluto notebook uses @bind for interactivity. When running this notebook outside of Pluto, the following 'mock version' of @bind gives bound variables a default value (instead of an error).
macro bind(def, element)
    #! format: off
    return quote
        local iv = try Base.loaded_modules[Base.PkgId(Base.UUID("6e696c72-6542-2067-7265-42206c756150"), "AbstractPlutoDingetjes")].Bonds.initial_value catch; b -> missing; end
        local el = $(esc(element))
        global $(esc(def)) = Core.applicable(Base.get, el) ? Base.get(el) : iv(el)
        el
    end
    #! format: on
end

# ╔═╡ 6b1f2527-45f2-4caa-a9e1-9c2c129f4442
begin
    using DataFrames, Dates, Downloads, EzXML, GeoInterface, GeoParquet, JSON, Parquet2, PlutoUI
    include(joinpath(@__DIR__, "DelijnRoutes.jl"))
    using .DelijnRoutes.DelijnNames: nameconversion, omitlargercitynames, xmlsafe, urlsafe
end

# ╔═╡ bbda8234-c473-4a56-88b6-092d99e7551a
md"""
# De Lijn routes

Select an entiteit and line to download GTFS route variants linked to OpenStreetMap and their GPX tracks.
"""

# ╔═╡ 6d9615f5-829e-4666-b015-e6fd7e5d9430
begin
    default_gtfs_dir = isfile(joinpath(@__DIR__, "gtfs_parquet", "routes.parquet")) ?
        joinpath(@__DIR__, "gtfs_parquet") : joinpath(dirname(@__DIR__), "gtfs_parquet")
    gtfs_directory = get(ENV, "DELIJN_GTFS_DIR", default_gtfs_dir)
    gtfs_archive = joinpath(@__DIR__, "de-lijn-gtfs.parquet.zip")
end;

# ╔═╡ 97c1479d-29e4-4af0-969b-6d3d35015393
@bind gtfs_token TextField(60; placeholder="MobilityTwin bearer token")

# ╔═╡ 13ad0394-43e6-40da-a5d8-61dcaa55d4f1
@bind download_gtfs_click CounterButton("Download and extract GTFS")

# ╔═╡ d2dfc9c4-5c45-4816-a7cb-1c949a75c2f0
md"""Enter your MobilityTwin bearer token above, then click **Download and extract GTFS** if GTFS Parquet data is missing. The token is used only for the request and is not saved."""

# ╔═╡ 194ab0fb-b3d5-4db4-b579-8862c7dc5052
begin
    gtfs_setup_message = if isfile(joinpath(gtfs_directory, "routes.parquet"))
        "GTFS data is ready at `$(gtfs_directory)`."
    elseif download_gtfs_click > 0 && !isempty(gtfs_token)
        DelijnRoutes.download_gtfs(gtfs_token, gtfs_archive, gtfs_directory)
        "Downloaded and extracted GTFS data to `$(gtfs_directory)`."
    elseif isfile(gtfs_archive)
        DelijnRoutes.extract_gtfs(gtfs_archive, gtfs_directory)
        "Extracted GTFS data to `$(gtfs_directory)`."
    else
        "GTFS Parquet data is missing. Enter your bearer token and select Download and extract GTFS. The token is not saved."
    end
    gtfs_ready = isfile(joinpath(gtfs_directory, "routes.parquet"))
    routes = gtfs_ready ? DelijnRoutes.route_catalog(gtfs_directory) : DataFrame()
end;

# ╔═╡ 81e9fc44-6115-4b79-9c79-8df9b051bc1c
md"""$(gtfs_setup_message)"""

# ╔═╡ ecb87886-33a3-4f34-814e-9b9316782753
md"""**Entiteit** $(@bind entity Select(["" => "Select an entiteit"; DelijnRoutes.ENTITIES]))"""

# ╔═╡ b6c558e2-e766-49c7-8ce5-f184aebc8d66
begin
    options = isempty(entity) ? Pair{String, String}[] : DelijnRoutes.line_options(routes, entity)
    placeholder = isempty(entity) ? "Select an entiteit first" : "Select a line"
    md"""**Line** $(@bind line_id Select(["" => placeholder; options]))"""
end

# ╔═╡ 58df7349-f6c7-453d-9a28-cf428795631c
selected_routes = if !isempty(entity) && startswith(line_id, entity)
    filter(row -> row.line_id == line_id, routes)
else
    routes[1:0, :]
end;

# ╔═╡ a21241ee-f807-48ed-899f-4d4ef07646ee
patterns = isempty(selected_routes) ? nothing : DelijnRoutes.stop_patterns(gtfs_directory, selected_routes);

# ╔═╡ 8b7b1f68-0e22-4a2d-b95d-4c968c42a95e
stops = isnothing(patterns) ? nothing : DelijnRoutes.gtfs_stops(gtfs_directory, patterns);

# ╔═╡ 586f4009-42d2-406f-ac70-509ee0bd7492
platforms_query = gtfs_ready ? DelijnRoutes.platform_query(gtfs_directory) : "";

# ╔═╡ 42d58251-681b-46c0-a478-d97b6ffabf15
begin
    local_osm_export = get(ENV, "DELIJN_OSM_EXPORT", joinpath(dirname(@__DIR__), "export.osm"))
    local_geoparquet_export = get(ENV, "DELIJN_OSM_GEOPARQUET", joinpath(@__DIR__, "export.parquet"))
    overpass_control = @bind allow_live_overpass CheckBox(default=false)
    if DelijnRoutes.fresh_osm_file(local_osm_export)
        md"""Using local **$(basename(local_osm_export))** for OpenStreetMap data."""
    else
        md"""$(overpass_control) Allow Overpass downloads before the local GeoParquet expires"""
    end
end

# ╔═╡ c8e2a1d4-7f3b-4e92-a51c-6d8f0b234e19
begin
    uploadbox = @bind upload_false CheckBox(default=true)
    relationsbox = @bind include_new_relations CheckBox(default=true)
    stopsbox = @bind include_new_stops CheckBox(default=true)
    uncommonbox = @bind exclude_uncommon CheckBox(default=false)
    PlutoUI.ExperimentalLayout.vbox([
        md"""**OSM export options**""",
        md"""$(uploadbox) Set `upload="false"`""",
        md"""$(relationsbox) Include new relations""",
        md"""$(stopsbox) Include new stops""",
        md"""$(uncommonbox) Exclude uncommon / event routes (e.g. feest; keeps weekly single-day/markt routes)""",
    ])
end

# ╔═╡ f1a9b2c3-4d5e-4f6a-8b7c-9d0e1f2a3b4c
osm_snapshot = if !isnothing(patterns) && !isempty(patterns)
    DelijnRoutes.line_osm_data(selected_routes, stops, platforms_query;
        local_osm=local_osm_export, local_geoparquet=local_geoparquet_export, allow_live=allow_live_overpass)
end;

# ╔═╡ 90848c6a-0888-4be6-aeab-c391a37cca38
begin
    josm_launcher = get(ENV, "DELIJN_JAVAWS", "/usr/share/icedtea-web/bin/javaws.sh")
    josm_btn = @bind josm_click CounterButton("Open in JOSM")
    isfile(josm_launcher) ? josm_btn : nothing
end

# ╔═╡ 27a8ceb2-5960-45a2-a3ae-43f860513de5
last_josm_click = Ref(0);

# ╔═╡ a7c3d9e1-5b2f-4a8c-9e1d-3f6b8c4a2d5e
schedules = isnothing(patterns) || isempty(patterns) ? nothing :
    DelijnRoutes.variant_schedules(gtfs_directory, selected_routes, patterns, stops);

# ╔═╡ e3b4c5d6-7f8a-4b9c-a1d2-3e4f5a6b7c8d
begin
    active_mask = if isnothing(patterns)
        nothing
    elseif exclude_uncommon && !isnothing(schedules) && length(schedules.variants) == nrow(patterns)
        [v.category != :uncommon for v in schedules.variants]
    else
        trues(nrow(patterns))
    end
    active_patterns = isnothing(active_mask) ? nothing : patterns[active_mask, :]
    active_schedules = if isnothing(active_mask) || isnothing(schedules) || length(schedules.variants) != length(active_mask)
        nothing
    else
        schedules.variants[active_mask]
    end
end;

# ╔═╡ 693159ef-6f9e-4916-a25a-edd0b0127d04
gpx_exports = if !isnothing(active_patterns) && !isempty(active_patterns)
    shapes = DelijnRoutes.gtfs_shapes(gtfs_directory, active_patterns)
    gpx_elements = isnothing(osm_snapshot) ? nothing : osm_snapshot.elements
    DelijnRoutes.gpx_files(shapes, active_patterns, selected_routes, stops;
        schedules=active_schedules, elements=gpx_elements)
end;

# ╔═╡ af43d1b3-0d8a-40ee-bfc9-052300095e00
if !isnothing(gpx_exports)
    if isempty(gpx_exports)
        md"""No GTFS shapes are available for this line."""
    else
        track_count = length(gpx_exports)
        gpx_summary = md"""**GTFS tracks** · $track_count GPX files"""
        downloads = [DownloadButton(gpx, filename) for (filename, gpx) in gpx_exports]
        archive = DelijnRoutes.gpx_zip(gpx_exports)
        if !isnothing(archive)
            pushfirst!(downloads, DownloadButton(archive, "De_Lijn_$(line_id)_GPX.zip"))
        end
        PlutoUI.ExperimentalLayout.vbox([gpx_summary; downloads])
    end
end

# ╔═╡ b6b5c976-f3b4-4aeb-97d7-117b159fa777
osm_export = if !isnothing(osm_snapshot) && !isnothing(active_patterns) && !isempty(active_patterns)
    export_data = DelijnRoutes.build_osm(selected_routes, active_patterns, stops, osm_snapshot.elements;
        include_new_relations=include_new_relations, include_new_stops=include_new_stops,
        schedules=active_schedules, gpx_filenames=DelijnRoutes.gpx_filenames_by_index(gpx_exports))
    (filename="De_Lijn_$(line_id)_OSM.osm",
        xml=DelijnRoutes.osm_xml(export_data.relations, export_data.nodes; upload_false=upload_false),
        matched=export_data.matched, exported_routes=export_data.exported_routes,
        new_platforms=length(export_data.nodes), source=osm_snapshot.source, timestamp=osm_snapshot.timestamp)
end;

# ╔═╡ c2aeb919-e5af-4758-9d69-b8a49b4faccc
if josm_click == 0
    last_josm_click[] = 0
    nothing
elseif josm_click > last_josm_click[]
    last_josm_click[] = josm_click
    if isnothing(osm_export) || isnothing(gpx_exports)
        md"""Select a line with an available JOSM export."""
    else
        DelijnRoutes.launch_josm(osm_export.filename, osm_export.xml, gpx_exports)
        md"""Opening JOSM with the OSM layer and $(length(gpx_exports)) GPX tracks."""
    end
end

# ╔═╡ 0674137b-8ec2-4dea-b579-81e250d59eb3
if !isnothing(patterns)
    if isempty(patterns)
        md"""No GTFS stop sequences are available for this line."""
    elseif !isnothing(active_patterns) && isempty(active_patterns)
        md"""All route variants for this line are flagged as uncommon / event routes. Uncheck the option above to include them."""
    elseif isnothing(osm_export)
        md"""The local GeoParquet supplies stops. This line still needs its ordered OSM relation members. Enable Overpass downloads above to fetch them now."""
    else
        osm_file = DownloadButton(osm_export.xml, osm_export.filename)
        snapshot_date = isempty(osm_export.timestamp) ? "" : " ($(osm_export.timestamp))"
        snapshot_label = " · $(osm_export.source)$snapshot_date"
        exported = osm_export.exported_routes
        total = length(active_patterns.stops)
        matched = osm_export.matched
        platforms = osm_export.new_platforms
        summary = md"""**JOSM export** · $exported of $total route variants ($matched matched to existing relations), $platforms new platform nodes to verify"""
        attribution = md"""Data © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright)$(snapshot_label)"""
        PlutoUI.ExperimentalLayout.vbox([summary, osm_file, attribution])
    end
end

# ╔═╡ b4e8f2a6-1c9d-4e7b-8a3f-5d2c9e1b7a4f
if !isnothing(schedules) && (!isempty(schedules.variants) || !isempty(schedules.diagnostic))
    PlutoUI.ExperimentalLayout.vbox([
        md"""### GTFS schedules & `opening_hours`""",
        HTML(DelijnRoutes.schedule_html(schedules)),
    ])
end

# ╔═╡ d5f1a3c7-9e2b-4d8a-b6c4-2a7e9f1b3d5c
if !isnothing(active_patterns) && !isempty(active_patterns)
    stop_elements = isnothing(osm_snapshot) ? nothing : osm_snapshot.elements
    PlutoUI.ExperimentalLayout.vbox([
        md"""### Stop sequences (GTFS variants & OSM route relations)""",
        HTML(DelijnRoutes.stop_sequence_html(selected_routes, active_patterns, stops, stop_elements)),
    ])
end

# ╔═╡ 00000000-0000-0000-0000-000000000001
PLUTO_PROJECT_TOML_CONTENTS = """
[deps]
DataFrames = "a93c6f00-e57d-5684-b7b6-d8193f3e46c0"
Dates = "ade2ca70-3891-5945-98fb-dc099432e06a"
EzXML = "8f5d6c58-4d21-5cfd-889c-e3ad7ee6a615"
GeoInterface = "cf35fbd7-0cd7-5166-be24-54bfbe79505f"
GeoParquet = "e99870d8-ce00-4fdd-aeee-e09192881159"
JSON = "682c06a0-de6a-54ab-a142-c8b1cf79cde6"
Parquet2 = "98572fba-bba0-415d-956f-fa77e587d26d"
PlutoUI = "7f904dfe-b85e-4ff6-b463-dae2292396a8"

[compat]
DataFrames = "~1.8.3"
EzXML = "~1.2.3"
GeoInterface = "~1.6.2"
GeoParquet = "~0.4.1"
JSON = "~1.13.4"
Parquet2 = "~0.2.37"
PlutoUI = "~0.7.78"
"""

# ╔═╡ 00000000-0000-0000-0000-000000000002
PLUTO_MANIFEST_TOML_CONTENTS = """
# This file is machine-generated - editing it directly is not advised

julia_version = "1.10.7"
manifest_format = "2.0"
project_hash = "76d18a765894e5d1ae6e69931ff353b279e9e26b"

[[deps.AbstractPlutoDingetjes]]
deps = ["Pkg"]
git-tree-sha1 = "6e1d2a35f2f90a4bc7c2ed98079b2ba09c35b83a"
uuid = "6e696c72-6542-2067-7265-42206c756150"
version = "1.3.2"

[[deps.AbstractTrees]]
git-tree-sha1 = "2d9c9a55f9c93e8887ad391fbae72f8ef55e1177"
uuid = "1520ce14-60c1-5f80-bbc7-55ef81b5835c"
version = "0.4.5"

[[deps.Accessors]]
deps = ["CompositionsBase", "ConstructionBase", "Dates", "InverseFunctions", "MacroTools"]
git-tree-sha1 = "8c0bc12397dabf5d2dfc4b5763ec463854cc44d3"
uuid = "7d9f7c33-5ae7-4f3b-8dc6-eff91059b697"
version = "0.1.46"

    [deps.Accessors.extensions]
    AxisKeysExt = "AxisKeys"
    IntervalSetsExt = "IntervalSets"
    LinearAlgebraExt = "LinearAlgebra"
    StaticArraysExt = "StaticArrays"
    StructArraysExt = "StructArrays"
    TestExt = "Test"
    UnitfulExt = "Unitful"

    [deps.Accessors.weakdeps]
    AxisKeys = "94b1ba4f-4ee9-5380-92f1-94cde586c3c5"
    IntervalSets = "8197267c-284f-5f27-9208-e0e47529a953"
    LinearAlgebra = "37e2e46d-f89d-539d-b4ee-838fcccc9c8e"
    StaticArrays = "90137ffa-7385-5640-81b9-e52037218182"
    StructArrays = "09ab397b-f2b6-538f-b94a-2f83cf4a842a"
    Test = "8dfed614-e22c-5e08-85e1-65c5234f0b40"
    Unitful = "1986cc42-f94f-5a68-af5c-568840ba703d"

[[deps.ArgCheck]]
git-tree-sha1 = "f9e9a66c9b7be1ad7372bbd9b062d9230c30c5ce"
uuid = "dce04be8-c92d-5529-be00-80e4d2c0e197"
version = "2.5.0"

[[deps.ArgTools]]
uuid = "0dad84c5-d112-42e6-8d28-ef12dabb789f"
version = "1.1.1"

[[deps.ArrayLayouts]]
deps = ["FillArrays", "LinearAlgebra", "StaticArrays"]
git-tree-sha1 = "1e73ed09dfb0df4de9b3e41e7ce92d39a51f69cb"
uuid = "4c555306-a7a7-4459-81d9-ec55ddd5c99a"
version = "1.16.1"
weakdeps = ["SparseArrays"]

    [deps.ArrayLayouts.extensions]
    ArrayLayoutsSparseArraysExt = "SparseArrays"

[[deps.Artifacts]]
uuid = "56f22d72-fd6d-98f1-02f0-08ddc0907c33"

[[deps.BangBang]]
deps = ["Accessors", "ConstructionBase", "InitialValues", "LinearAlgebra"]
git-tree-sha1 = "cceb62468025be98d42a5dc581b163c20896b040"
uuid = "198e06fe-97b7-11e9-32a5-e1d131e6ad66"
version = "0.4.9"

    [deps.BangBang.extensions]
    BangBangChainRulesCoreExt = "ChainRulesCore"
    BangBangDataFramesExt = "DataFrames"
    BangBangStaticArraysExt = "StaticArrays"
    BangBangStructArraysExt = "StructArrays"
    BangBangTablesExt = "Tables"
    BangBangTypedTablesExt = "TypedTables"

    [deps.BangBang.weakdeps]
    ChainRulesCore = "d360d2e6-b24c-11e9-a2a3-2a2ae2dbcce4"
    DataFrames = "a93c6f00-e57d-5684-b7b6-d8193f3e46c0"
    StaticArrays = "90137ffa-7385-5640-81b9-e52037218182"
    StructArrays = "09ab397b-f2b6-538f-b94a-2f83cf4a842a"
    Tables = "bd369af6-aec1-5ad0-b16a-f7cc5008161c"
    TypedTables = "9d95f2ec-7b3d-5a63-8d20-e2491e220bb9"

[[deps.Base64]]
uuid = "2a0f44e3-6c83-55bd-87e4-b1978d98bd5f"

[[deps.Baselet]]
git-tree-sha1 = "aebf55e6d7795e02ca500a689d326ac979aaf89e"
uuid = "9718e550-a3fa-408a-8086-8db961cd8217"
version = "0.1.1"

[[deps.BitIntegers]]
deps = ["Random"]
git-tree-sha1 = "091d591a060e43df1dd35faab3ca284925c48e46"
uuid = "c3b6d118-76ef-56ca-8cc7-ebb389d030a1"
version = "0.3.7"

[[deps.ChunkCodecCore]]
git-tree-sha1 = "3496e2b359c27793d12bec54ec94be7983a6ceb2"
uuid = "0b6fb165-00bc-4d37-ab8b-79f91016dbe1"
version = "1.0.2"

[[deps.ChunkCodecLibBrotli]]
deps = ["ChunkCodecCore", "brotli_jll"]
git-tree-sha1 = "45709ad3ba09bdff5e6481d2c1727b1499989997"
uuid = "653b0ff7-85b5-4442-93c1-dcc330d3ec7d"
version = "1.0.0"

[[deps.ChunkCodecLibLz4]]
deps = ["ChunkCodecCore", "Lz4_jll"]
git-tree-sha1 = "0a4d7695ef98ab714efe5aef26fc35c3b0b4c1ee"
uuid = "7e9cc85e-5614-42a3-ad86-b78f920b38a5"
version = "1.0.0"

[[deps.ChunkCodecLibSnappy]]
deps = ["ChunkCodecCore", "snappy_jll"]
git-tree-sha1 = "a9e98b8cc7ccdcfcb406773a6c58987daa6eda05"
uuid = "eac87354-86d5-4a5b-ab5f-a6ee56b239b3"
version = "1.0.0"

[[deps.ChunkCodecLibZlib]]
deps = ["ChunkCodecCore", "Zlib_jll"]
git-tree-sha1 = "d4101e848e8d3f585d61d244c2fe0c80a70e6b3b"
uuid = "4c0bbee4-addc-4d73-81a0-b6caacae83c8"
version = "1.1.0"

[[deps.ChunkCodecLibZstd]]
deps = ["ChunkCodecCore", "Zstd_jll"]
git-tree-sha1 = "34d9873079e4cb3d0c62926a225136824677073f"
uuid = "55437552-ac27-4d47-9aa3-63184e8fd398"
version = "1.0.0"

[[deps.ColorTypes]]
deps = ["FixedPointNumbers", "Random"]
git-tree-sha1 = "67e11ee83a43eb71ddc950302c53bf33f0690dfe"
uuid = "3da002f7-5984-5a60-b8a6-cbb66c0b333f"
version = "0.12.1"
weakdeps = ["StyledStrings"]

    [deps.ColorTypes.extensions]
    StyledStringsExt = "StyledStrings"

[[deps.Compat]]
deps = ["TOML", "UUIDs"]
git-tree-sha1 = "9d8a54ce4b17aa5bdce0ea5c34bc5e7c340d16ad"
uuid = "34da2185-b29b-5c13-b0c7-acf172513d20"
version = "4.18.1"
weakdeps = ["Dates", "LinearAlgebra"]

    [deps.Compat.extensions]
    CompatLinearAlgebraExt = "LinearAlgebra"

[[deps.CompilerSupportLibraries_jll]]
deps = ["Artifacts", "Libdl"]
uuid = "e66e0078-7015-5450-92f7-15fbd957f2ae"
version = "1.1.1+0"

[[deps.CompositionsBase]]
git-tree-sha1 = "802bb88cd69dfd1509f6670416bd4434015693ad"
uuid = "a33af91c-f02d-484b-be07-31d278c5ca2b"
version = "0.1.2"
weakdeps = ["InverseFunctions"]

    [deps.CompositionsBase.extensions]
    CompositionsBaseInverseFunctionsExt = "InverseFunctions"

[[deps.ConstructionBase]]
git-tree-sha1 = "b1bc10667320dd5367aff450a992c951ea38fbbc"
uuid = "187b0558-2788-49d3-abe0-74a17ed4e7c9"
version = "1.6.1"

    [deps.ConstructionBase.extensions]
    ConstructionBaseIntervalSetsExt = "IntervalSets"
    ConstructionBaseLinearAlgebraExt = "LinearAlgebra"
    ConstructionBaseStaticArraysExt = "StaticArrays"

    [deps.ConstructionBase.weakdeps]
    IntervalSets = "8197267c-284f-5f27-9208-e0e47529a953"
    LinearAlgebra = "37e2e46d-f89d-539d-b4ee-838fcccc9c8e"
    StaticArrays = "90137ffa-7385-5640-81b9-e52037218182"

[[deps.Crayons]]
git-tree-sha1 = "54b76cbb40d9a0f5368c880725b2f141da77c94f"
uuid = "a8cc5b0e-0ffa-5ad4-8c14-923d3ee1735f"
version = "4.2.0"

[[deps.DataAPI]]
git-tree-sha1 = "abe83f3a2f1b857aac70ef8b269080af17764bbe"
uuid = "9a962f9c-6df0-11e9-0e5d-c546b8b5ee8a"
version = "1.16.0"

[[deps.DataFrames]]
deps = ["Compat", "DataAPI", "DataStructures", "Future", "InlineStrings", "InvertedIndices", "IteratorInterfaceExtensions", "LinearAlgebra", "Markdown", "Missings", "PooledArrays", "PrecompileTools", "PrettyTables", "Printf", "Random", "Reexport", "SentinelArrays", "SortingAlgorithms", "Statistics", "TableTraits", "Tables", "Unicode"]
git-tree-sha1 = "fd798b61b03b15dda0715aac807885397e6ded88"
uuid = "a93c6f00-e57d-5684-b7b6-d8193f3e46c0"
version = "1.8.3"

[[deps.DataStructures]]
deps = ["OrderedCollections"]
git-tree-sha1 = "b0bc6d2cad1fed8b7fd59a1551a991cb3d2809e6"
uuid = "864edb3b-99cc-5e75-8d2d-829cb0a9cfe8"
version = "0.19.6"

[[deps.DataValueInterfaces]]
git-tree-sha1 = "bfc1187b79289637fa0ef6d4436ebdfe6905cbd6"
uuid = "e2d170a0-9d28-54be-80f0-106bbe20a464"
version = "1.0.0"

[[deps.Dates]]
deps = ["Printf"]
uuid = "ade2ca70-3891-5945-98fb-dc099432e06a"

[[deps.DecFP]]
deps = ["DecFP_jll", "Printf", "Random", "SpecialFunctions"]
git-tree-sha1 = "3cf8deeba02a711fd5c9cf15e226326485583965"
uuid = "55939f99-70c6-5e9b-8bb0-5071ed7d61fd"
version = "1.4.3"

[[deps.DecFP_jll]]
deps = ["Artifacts", "JLLWrappers", "Libdl"]
git-tree-sha1 = "74f3b68c552c8efc70bac316a3ab4057a1a5288a"
uuid = "47200ebd-12ce-5be5-abb7-8e082af23329"
version = "2.0.400+0"

[[deps.DefineSingletons]]
git-tree-sha1 = "0fba8b706d0178b4dc7fd44a96a92382c9065c2c"
uuid = "244e2a9f-e319-4986-a169-4d1fe445cd52"
version = "0.1.2"

[[deps.Distributed]]
deps = ["Random", "Serialization", "Sockets"]
uuid = "8ba89e20-285c-5b6f-9357-94700520ee1b"

[[deps.DocStringExtensions]]
git-tree-sha1 = "38ef52f18cbdfa783ec6c25acc23fb1e8525ec16"
uuid = "ffbed154-4ef7-542d-bbb7-c09d3a79fcae"
version = "0.10.2"

[[deps.Downloads]]
deps = ["ArgTools", "FileWatching", "LibCURL", "NetworkOptions"]
uuid = "f43a241f-c20a-4ad4-852c-f6b1247861c6"
version = "1.6.0"

[[deps.Extents]]
git-tree-sha1 = "b309b36a9e02fe7be71270dd8c0fd873625332b4"
uuid = "411431e0-e8b7-467b-b5e0-f676ba4f2910"
version = "0.1.6"

[[deps.EzXML]]
deps = ["Printf", "XML2_jll"]
git-tree-sha1 = "7ea1aa5869e2626ccae84480e4f37185bc6f41d3"
uuid = "8f5d6c58-4d21-5cfd-889c-e3ad7ee6a615"
version = "1.2.3"

[[deps.FNVHash]]
git-tree-sha1 = "d6de2c735a8bffce9bc481942dfa453cc815357e"
uuid = "5207ad80-27db-4d23-8732-fa0bd339ea89"
version = "0.1.0"

[[deps.FilePathsBase]]
deps = ["Compat", "Dates"]
git-tree-sha1 = "3bab2c5aa25e7840a4b065805c0cdfc01f3068d2"
uuid = "48062228-2e41-5def-b9a4-89aafe57970f"
version = "0.9.24"
weakdeps = ["Mmap", "Test"]

    [deps.FilePathsBase.extensions]
    FilePathsBaseMmapExt = "Mmap"
    FilePathsBaseTestExt = "Test"

[[deps.FileWatching]]
uuid = "7b1f6079-737a-58dc-b8bc-7a2ca5c1b5ee"

[[deps.FillArrays]]
deps = ["LinearAlgebra"]
git-tree-sha1 = "889174c6aef868dc0e5f083dd6d94b4d3b786d7f"
uuid = "1a297f60-69ca-5386-bcde-b61e274b549b"
version = "1.19.0"

    [deps.FillArrays.extensions]
    FillArraysPDMatsExt = "PDMats"
    FillArraysSparseArraysExt = "SparseArrays"
    FillArraysStaticArraysExt = "StaticArrays"
    FillArraysStatisticsExt = "Statistics"

    [deps.FillArrays.weakdeps]
    PDMats = "90014a1f-27ba-587c-ab20-58faa44d9150"
    SparseArrays = "2f01184e-e22b-5df5-ae63-d93ebab69eaf"
    StaticArrays = "90137ffa-7385-5640-81b9-e52037218182"
    Statistics = "10745b16-79ce-11e8-11f9-7d13ad32a3b2"

[[deps.FixedPointNumbers]]
deps = ["Statistics"]
git-tree-sha1 = "05882d6995ae5c12bb5f36dd2ed3f61c98cbb172"
uuid = "53c48c17-4a7d-5ca2-90c5-79b7896eea93"
version = "0.8.5"

[[deps.Future]]
deps = ["Random"]
uuid = "9fa8497b-333b-5362-9e8d-4d0656e87820"

[[deps.GeoFormatTypes]]
git-tree-sha1 = "7528a7956248c723d01a0a9b0447bf254bf4da52"
uuid = "68eda718-8dee-11e9-39e7-89f7f65f511f"
version = "0.4.5"

[[deps.GeoInterface]]
deps = ["DataAPI", "Extents", "GeoFormatTypes"]
git-tree-sha1 = "20f6b13b28c6304104968374f38c24ef71a8ea16"
uuid = "cf35fbd7-0cd7-5166-be24-54bfbe79505f"
version = "1.6.2"

    [deps.GeoInterface.extensions]
    GeoInterfaceMakieExt = ["Makie", "GeometryBasics"]
    GeoInterfaceRecipesBaseExt = "RecipesBase"

    [deps.GeoInterface.weakdeps]
    GeometryBasics = "5c1252a2-5f33-56bf-86c9-59e7332b4326"
    Makie = "ee78f7c6-11fb-53f2-987a-cfe4a2b5a57a"
    RecipesBase = "3cdcf5f2-1ef4-517c-9805-6587b60abb01"

[[deps.GeoParquet]]
deps = ["DataAPI", "DataFrames", "Extents", "GeoFormatTypes", "GeoInterface", "JSON", "Parquet2", "PrecompileTools", "Tables", "WellKnownGeometry"]
git-tree-sha1 = "99fe030e8dcaf4fab82184aeb844eb401699ae94"
uuid = "e99870d8-ce00-4fdd-aeee-e09192881159"
version = "0.4.1"

    [deps.GeoParquet.extensions]
    QuackIOExt = ["QuackIO", "DuckDB_jll"]

    [deps.GeoParquet.weakdeps]
    DuckDB_jll = "2cbbab25-fc8b-58cf-88d4-687a02676033"
    QuackIO = "7b8617ff-c43a-4c37-a28b-ad5a1791f8ae"

[[deps.Hyperscript]]
deps = ["Test"]
git-tree-sha1 = "179267cfa5e712760cd43dcae385d7ea90cc25a4"
uuid = "47d2ed2b-36de-50cf-bf87-49c2cf4b8b91"
version = "0.0.5"

[[deps.HypertextLiteral]]
deps = ["Tricks"]
git-tree-sha1 = "7134810b1afce04bbc1045ca1985fbe81ce17653"
uuid = "ac1192a8-f4b3-4bfe-ba22-af5b92cd3ab2"
version = "0.9.5"

[[deps.IOCapture]]
deps = ["Logging", "Random"]
git-tree-sha1 = "0ee181ec08df7d7c911901ea38baf16f755114dc"
uuid = "b5f81e59-6552-4d32-b1f0-c071b021bf89"
version = "1.0.0"

[[deps.InitialValues]]
git-tree-sha1 = "4da0f88e9a39111c2fa3add390ab15f3a44f3ca3"
uuid = "22cec73e-a1b8-11e9-2c92-598750a2cf9c"
version = "0.3.1"

[[deps.InlineStrings]]
git-tree-sha1 = "06b65886c7577a3784d616e29f1302c2e36e389d"
uuid = "842dd82b-1e85-43dc-bf29-5d0ee9dffc48"
version = "1.4.6"

    [deps.InlineStrings.extensions]
    ArrowTypesExt = "ArrowTypes"
    ParsersExt = "Parsers"

    [deps.InlineStrings.weakdeps]
    ArrowTypes = "31f734f8-188a-4ce0-8406-c8a06bd891cd"
    Parsers = "69de0a69-1ddd-5017-9359-2bf0b02dc9f0"

[[deps.InteractiveUtils]]
deps = ["Markdown"]
uuid = "b77e0a4c-d291-57a0-90e8-8db25a27a240"

[[deps.InverseFunctions]]
git-tree-sha1 = "5cc6ad3e2bfc75a11eed92632ee341d37f4a4536"
uuid = "3587e190-3f89-42d0-90ee-14403ec27112"
version = "0.1.18"
weakdeps = ["Dates", "Test"]

    [deps.InverseFunctions.extensions]
    InverseFunctionsDatesExt = "Dates"
    InverseFunctionsTestExt = "Test"

[[deps.InvertedIndices]]
git-tree-sha1 = "6da3c4316095de0f5ee2ebd875df8721e7e0bdbe"
uuid = "41ab1584-1d38-5bbf-9106-f11c6c58b48f"
version = "1.3.1"

[[deps.IrrationalConstants]]
git-tree-sha1 = "d22e8bdb3f03c300a103ff23c0dd5a654c6701de"
uuid = "92d709cd-6900-40b7-9082-c6be49f344b6"
version = "0.2.7"

[[deps.IteratorInterfaceExtensions]]
git-tree-sha1 = "a3f24677c21f5bbe9d2a714f95dcd58337fb2856"
uuid = "82899510-4779-5014-852e-03e436cf321d"
version = "1.0.0"

[[deps.JLLWrappers]]
deps = ["Artifacts", "Preferences"]
git-tree-sha1 = "7204148362dafe5fe6a273f855b8ccbe4df8173e"
uuid = "692b3bcd-3c85-4b1f-b108-f13ce0eb3210"
version = "1.8.0"

[[deps.JSON]]
deps = ["Dates", "Logging", "Parsers", "PrecompileTools", "StructUtils", "UUIDs", "Unicode"]
git-tree-sha1 = "06d90f699285d055e34f0b014636a75a17ff2252"
uuid = "682c06a0-de6a-54ab-a142-c8b1cf79cde6"
version = "1.13.4"

    [deps.JSON.extensions]
    JSONArrowExt = ["ArrowTypes"]
    JSONSerializationExt = ["Serialization"]

    [deps.JSON.weakdeps]
    ArrowTypes = "31f734f8-188a-4ce0-8406-c8a06bd891cd"
    Serialization = "9e88b42a-f829-5b0c-bbe9-9e923198166b"

[[deps.LaTeXStrings]]
git-tree-sha1 = "f88f3ccef05a6a72a0cf0ed417c8fd68530f4ab2"
uuid = "b964fa9f-0449-5b57-a5c2-d3ea65f4040f"
version = "1.4.1"

[[deps.LazyArrays]]
deps = ["ArrayLayouts", "FillArrays", "LinearAlgebra", "MacroTools", "SparseArrays"]
git-tree-sha1 = "2319c8894f7b60bc24071d54f937ecd09ae7a82c"
uuid = "5078a376-72f3-5289-bfd5-ec5146d43c02"
version = "2.14.10"

    [deps.LazyArrays.extensions]
    LazyArraysBandedMatricesExt = "BandedMatrices"
    LazyArraysBlockArraysExt = "BlockArrays"
    LazyArraysBlockBandedMatricesExt = "BlockBandedMatrices"
    LazyArraysStaticArraysExt = "StaticArrays"

    [deps.LazyArrays.weakdeps]
    BandedMatrices = "aae01518-5342-5314-be14-df237901396f"
    BlockArrays = "8e7c35d0-a365-5155-bbbb-fb81a777f24e"
    BlockBandedMatrices = "ffab5731-97b5-5995-9138-79e8c1846df0"
    StaticArrays = "90137ffa-7385-5640-81b9-e52037218182"

[[deps.LazyJLLWrappers]]
deps = ["Artifacts", "Libdl", "Pkg", "Preferences", "TOML"]
git-tree-sha1 = "4753919f2a12d14862eab9e4e4cfa2ed08af48d3"
uuid = "21706172-204c-4d4f-5420-656854206f44"
version = "1.2.7"

[[deps.LibCURL]]
deps = ["LibCURL_jll", "MozillaCACerts_jll"]
uuid = "b27032c2-a3e7-50c8-80cd-2d36dbcbfd21"
version = "0.6.4"

[[deps.LibCURL_jll]]
deps = ["Artifacts", "LibSSH2_jll", "Libdl", "MbedTLS_jll", "Zlib_jll", "nghttp2_jll"]
uuid = "deac9b47-8bc7-5906-a0fe-35ac56dc84c0"
version = "8.4.0+0"

[[deps.LibGit2]]
deps = ["Base64", "LibGit2_jll", "NetworkOptions", "Printf", "SHA"]
uuid = "76f85450-5226-5b5a-8eaa-529ad045b433"

[[deps.LibGit2_jll]]
deps = ["Artifacts", "LibSSH2_jll", "Libdl", "MbedTLS_jll"]
uuid = "e37daf67-58a4-590a-8e99-b0245dd2ffc5"
version = "1.6.4+0"

[[deps.LibSSH2_jll]]
deps = ["Artifacts", "Libdl", "MbedTLS_jll"]
uuid = "29816b5a-b9ab-546f-933c-edad1886dfa8"
version = "1.11.0+1"

[[deps.Libdl]]
uuid = "8f399da3-3557-5675-b5ff-fb832c97cbdb"

[[deps.Libiconv_jll]]
deps = ["Artifacts", "LazyJLLWrappers", "Libdl"]
git-tree-sha1 = "7b395350a0ba7cf31fd533af9f59ebc8eb144e08"
uuid = "94ce4f54-9a6c-5748-9c1c-f9c7231a4531"
version = "1.18.1"

[[deps.LightBSON]]
deps = ["DataStructures", "Dates", "DecFP", "FNVHash", "JSON", "Sockets", "StructTypes", "Transducers", "UUIDs", "UnsafeArrays", "WeakRefStrings"]
git-tree-sha1 = "763ce983e07a52958ae8f197cef9a50f7d536bb4"
uuid = "a4a7f996-b3a6-4de6-b9db-2fa5f350df41"
version = "1.7.0"

    [deps.LightBSON.extensions]
    LightBSONFixedPointDecimalsExt = "FixedPointDecimals"

    [deps.LightBSON.weakdeps]
    FixedPointDecimals = "fb4d412d-6eee-574d-9565-ede6634db7b0"

[[deps.LinearAlgebra]]
deps = ["Libdl", "OpenBLAS_jll", "libblastrampoline_jll"]
uuid = "37e2e46d-f89d-539d-b4ee-838fcccc9c8e"

[[deps.LogExpFunctions]]
deps = ["DocStringExtensions", "IrrationalConstants", "LinearAlgebra"]
git-tree-sha1 = "52847246e86dd3dd88c39716748c57fd2bc43dce"
uuid = "2ab3a3ac-af41-5b50-aa03-7779005ae688"
version = "1.0.6"

    [deps.LogExpFunctions.extensions]
    LogExpFunctionsChainRulesCoreExt = "ChainRulesCore"
    LogExpFunctionsChangesOfVariablesExt = "ChangesOfVariables"
    LogExpFunctionsInverseFunctionsExt = "InverseFunctions"

    [deps.LogExpFunctions.weakdeps]
    ChainRulesCore = "d360d2e6-b24c-11e9-a2a3-2a2ae2dbcce4"
    ChangesOfVariables = "9e997f8a-9a97-42d5-a9f1-ce6bfc15e2c0"
    InverseFunctions = "3587e190-3f89-42d0-90ee-14403ec27112"

[[deps.Logging]]
uuid = "56ddb016-857b-54e1-b83d-db4d58db5568"

[[deps.Lz4_jll]]
deps = ["Artifacts", "JLLWrappers", "Libdl"]
git-tree-sha1 = "7dc3b0621d7942324cc3ed3272b4a491fd5cffa7"
uuid = "5ced341a-0733-55b8-9ab6-a4889d929147"
version = "1.11.1+0"

[[deps.MIMEs]]
git-tree-sha1 = "c64d943587f7187e751162b3b84445bbbd79f691"
uuid = "6c6e2e6c-3030-632d-7369-2d6c69616d65"
version = "1.1.0"

[[deps.MacroTools]]
git-tree-sha1 = "8411b920f59d8c0e5bab56748e0619275dc13bbb"
uuid = "1914dd2f-81c6-5fcd-8719-6d5c9610ff09"
version = "0.5.17"

[[deps.Markdown]]
deps = ["Base64"]
uuid = "d6f4376e-aef5-505a-96c1-9c027394607a"

[[deps.MbedTLS_jll]]
deps = ["Artifacts", "Libdl"]
uuid = "c8ffd9c3-330d-5841-b78e-0817d7145fa1"
version = "2.28.2+1"

[[deps.MicroCollections]]
deps = ["Accessors", "BangBang", "InitialValues"]
git-tree-sha1 = "44d32db644e84c75dab479f1bc15ee76a1a3618f"
uuid = "128add7d-3638-4c79-886c-908ea0c25c34"
version = "0.2.0"

[[deps.Missings]]
deps = ["DataAPI"]
git-tree-sha1 = "d9d20d6eb2a3290ba5c70a1c013b45305cc39c9e"
uuid = "e1d29d7a-bbdc-5cf2-9ac0-f12de2c33e28"
version = "1.2.1"

[[deps.Mmap]]
uuid = "a63ad114-7e13-5084-954f-fe012c677804"

[[deps.MozillaCACerts_jll]]
uuid = "14a3606d-f60d-562e-9121-12d972cd8159"
version = "2023.1.10"

[[deps.NetworkOptions]]
uuid = "ca575930-c2e3-43a9-ace4-1e988b2c1908"
version = "1.2.0"

[[deps.OpenBLAS_jll]]
deps = ["Artifacts", "CompilerSupportLibraries_jll", "Libdl"]
uuid = "4536629a-c528-5b80-bd46-f80d51c5b363"
version = "0.3.23+4"

[[deps.OpenLibm_jll]]
deps = ["Artifacts", "Libdl"]
uuid = "05823500-19ac-5b8b-9628-191a04bc5112"
version = "0.8.1+2"

[[deps.OpenSpecFun_jll]]
deps = ["Artifacts", "CompilerSupportLibraries_jll", "JLLWrappers", "Libdl"]
git-tree-sha1 = "1346c9208249809840c91b26703912dff463d335"
uuid = "efe28fd5-8261-553b-a9e1-b2916fc3738e"
version = "0.5.6+0"

[[deps.OrderedCollections]]
git-tree-sha1 = "94ba93778373a53bfd5a0caaf7d809c445292ff4"
uuid = "bac558e1-5e72-5ebc-8fee-abe8a469f55d"
version = "1.8.2"

[[deps.Parquet2]]
deps = ["AbstractTrees", "BitIntegers", "ChunkCodecCore", "ChunkCodecLibBrotli", "ChunkCodecLibLz4", "ChunkCodecLibSnappy", "ChunkCodecLibZlib", "ChunkCodecLibZstd", "DataAPI", "Dates", "DecFP", "FilePathsBase", "FillArrays", "JSON", "LazyArrays", "LightBSON", "Mmap", "OrderedCollections", "PooledArrays", "PrecompileTools", "SentinelArrays", "StaticArrays", "TableOperations", "Tables", "Thrift2", "Transducers", "UUIDs", "WeakRefStrings"]
git-tree-sha1 = "aeae7be9cad591ca022544c0b6645f33c3a3e69f"
uuid = "98572fba-bba0-415d-956f-fa77e587d26d"
version = "0.2.37"

[[deps.Parsers]]
deps = ["Dates", "PrecompileTools", "UUIDs"]
git-tree-sha1 = "2facd7b5863092567d54590997caf8f6db8e0b1e"
uuid = "69de0a69-1ddd-5017-9359-2bf0b02dc9f0"
version = "2.8.11"

[[deps.Pkg]]
deps = ["Artifacts", "Dates", "Downloads", "FileWatching", "LibGit2", "Libdl", "Logging", "Markdown", "Printf", "REPL", "Random", "SHA", "Serialization", "TOML", "Tar", "UUIDs", "p7zip_jll"]
uuid = "44cfe95a-1eb2-52ea-b672-e2afdf69b78f"
version = "1.10.0"

[[deps.PlutoUI]]
deps = ["AbstractPlutoDingetjes", "Base64", "ColorTypes", "Dates", "Downloads", "FixedPointNumbers", "Hyperscript", "HypertextLiteral", "IOCapture", "InteractiveUtils", "Logging", "MIMEs", "Markdown", "Random", "Reexport", "URIs", "UUIDs"]
git-tree-sha1 = "6122f9423393a2294e26a4efdf44960c5f8acb70"
uuid = "7f904dfe-b85e-4ff6-b463-dae2292396a8"
version = "0.7.78"

[[deps.PooledArrays]]
deps = ["DataAPI", "Future"]
git-tree-sha1 = "36d8b4b899628fb92c2749eb488d884a926614d3"
uuid = "2dfb63ee-cc39-5dd5-95bd-886bf059d720"
version = "1.4.3"

[[deps.PrecompileTools]]
deps = ["Preferences"]
git-tree-sha1 = "5aa36f7049a63a1528fe8f7c3f2113413ffd4e1f"
uuid = "aea7be01-6a6a-4083-8856-8a6e6704d82a"
version = "1.2.1"

[[deps.Preferences]]
deps = ["TOML"]
git-tree-sha1 = "aef1987d90dcc2e2cbd919ad10b2d25bcce4f418"
uuid = "21216c6a-2e73-6563-6e65-726566657250"
version = "1.6.1"

[[deps.PrettyTables]]
deps = ["Crayons", "LaTeXStrings", "Markdown", "PrecompileTools", "Printf", "REPL", "Reexport", "StringManipulation", "StyledStrings", "Tables"]
git-tree-sha1 = "eeac4c9337f876c3c32b8da732141953567f57c9"
uuid = "08abe8d2-0d0c-5749-adfa-8a2ac140af0d"
version = "3.5.1"

    [deps.PrettyTables.extensions]
    PrettyTablesExcelExt = "XLSX"
    PrettyTablesTypstryExt = "Typstry"
    PrettyTablesWriteDocxExt = "WriteDocx"

    [deps.PrettyTables.weakdeps]
    Typstry = "f0ed7684-a786-439e-b1e3-3b82803b501e"
    WriteDocx = "d049ceea-54ee-41d7-a26f-ba29db3b6599"
    XLSX = "fdbf4ff8-1666-58a4-91e7-1b58723a45e0"

[[deps.Printf]]
deps = ["Unicode"]
uuid = "de0858da-6303-5e67-8744-51eddeeeb8d7"

[[deps.REPL]]
deps = ["InteractiveUtils", "Markdown", "Sockets", "Unicode"]
uuid = "3fa0cd96-eef1-5676-8a61-b3b8758bbffb"

[[deps.Random]]
deps = ["SHA"]
uuid = "9a3f8284-a2c9-5f02-9a11-845980a1fd5c"

[[deps.Reexport]]
git-tree-sha1 = "45e428421666073eab6f2da5c9d310d99bb12f9b"
uuid = "189a3867-3050-52da-a836-e630ba90ab69"
version = "1.2.2"

[[deps.SHA]]
uuid = "ea8e919c-243c-51af-8825-aaa63cd721ce"
version = "0.7.0"

[[deps.SentinelArrays]]
deps = ["Dates", "Random"]
git-tree-sha1 = "4910c2c2f334d74735b7a8fd02f837ead352576a"
uuid = "91c51154-3ec4-41a3-a24f-3f23e20d615c"
version = "1.4.11"

[[deps.Serialization]]
uuid = "9e88b42a-f829-5b0c-bbe9-9e923198166b"

[[deps.Setfield]]
deps = ["ConstructionBase", "Future", "MacroTools", "StaticArraysCore"]
git-tree-sha1 = "89880a2cca5cabc68c9023f58e544beda1d2fc1f"
uuid = "efcf1570-3423-57d1-acb7-fd33fddbac46"
version = "1.2.0"

[[deps.Sockets]]
uuid = "6462fe0b-24de-5631-8697-dd941f90decc"

[[deps.SortingAlgorithms]]
deps = ["DataStructures"]
git-tree-sha1 = "13cd91cc9be159e3f4d95b857fa2aa383b53772a"
uuid = "a2af1166-a08f-5f64-846c-94a0d3cef48c"
version = "1.2.3"

[[deps.SparseArrays]]
deps = ["Libdl", "LinearAlgebra", "Random", "Serialization", "SuiteSparse_jll"]
uuid = "2f01184e-e22b-5df5-ae63-d93ebab69eaf"
version = "1.10.0"

[[deps.SpecialFunctions]]
deps = ["IrrationalConstants", "LogExpFunctions", "OpenLibm_jll", "OpenSpecFun_jll"]
git-tree-sha1 = "d1a08b3cb5d1470a2b6dc98ba644f1436d5a740f"
uuid = "276daf66-3868-5448-9aa4-cd146d93841b"
version = "2.9.2"

    [deps.SpecialFunctions.extensions]
    SpecialFunctionsChainRulesCoreExt = "ChainRulesCore"

    [deps.SpecialFunctions.weakdeps]
    ChainRulesCore = "d360d2e6-b24c-11e9-a2a3-2a2ae2dbcce4"

[[deps.SplittablesBase]]
deps = ["Setfield", "Test"]
git-tree-sha1 = "e08a62abc517eb79667d0a29dc08a3b589516bb5"
uuid = "171d559e-b47b-412a-8079-5efa626c420e"
version = "0.1.15"

[[deps.StaticArrays]]
deps = ["LinearAlgebra", "PrecompileTools", "Random", "StaticArraysCore"]
git-tree-sha1 = "e2d2ac3446375f17ddd340b197c2ea9fffbb6daa"
uuid = "90137ffa-7385-5640-81b9-e52037218182"
version = "1.9.26"

    [deps.StaticArrays.extensions]
    StaticArraysChainRulesCoreExt = "ChainRulesCore"
    StaticArraysStatisticsExt = "Statistics"

    [deps.StaticArrays.weakdeps]
    ChainRulesCore = "d360d2e6-b24c-11e9-a2a3-2a2ae2dbcce4"
    Statistics = "10745b16-79ce-11e8-11f9-7d13ad32a3b2"

[[deps.StaticArraysCore]]
git-tree-sha1 = "bf7e2d0d9ed9ac2a652fd598c0f784910cc759f2"
uuid = "1e83bf80-4336-4d27-bf5d-d5a4f845583c"
version = "1.4.5"

[[deps.Statistics]]
deps = ["LinearAlgebra", "SparseArrays"]
uuid = "10745b16-79ce-11e8-11f9-7d13ad32a3b2"
version = "1.10.0"

[[deps.StringManipulation]]
deps = ["PrecompileTools", "StyledStrings"]
git-tree-sha1 = "9e3a02d73a8f0a9be04e677dbef758aab40f8bea"
uuid = "892a3eda-7b42-436c-8928-eab12a02cf0e"
version = "0.6.1"

[[deps.StructTypes]]
deps = ["Dates", "UUIDs"]
git-tree-sha1 = "fd6a55e88450cb4256e49103a5a243f065c7b781"
uuid = "856f2bd8-1eba-4b0a-8007-ebc267875bd4"
version = "1.11.1"

[[deps.StructUtils]]
deps = ["Dates", "UUIDs"]
git-tree-sha1 = "d9cfc07e1d1a8985aa9d03870d642b5d7ab2cf33"
uuid = "ec057cc2-7a8d-4b58-b3b3-92acb9f63b42"
version = "2.12.1"

    [deps.StructUtils.extensions]
    StructUtilsDBInterfaceExt = ["DBInterface", "Tables"]
    StructUtilsDataFramesExt = ["DataFrames"]
    StructUtilsLazilyInitializedFieldsExt = ["LazilyInitializedFields"]
    StructUtilsMeasurementsExt = ["Measurements"]
    StructUtilsStaticArraysCoreExt = ["StaticArraysCore"]
    StructUtilsTablesExt = ["Tables"]

    [deps.StructUtils.weakdeps]
    DBInterface = "a10d1c49-ce27-4219-8d33-6db1a4562965"
    DataFrames = "a93c6f00-e57d-5684-b7b6-d8193f3e46c0"
    LazilyInitializedFields = "0e77f7df-68c5-4e49-93ce-4cd80f5598bf"
    Measurements = "eff96d63-e80a-5855-80a2-b1b0885c5ab7"
    StaticArraysCore = "1e83bf80-4336-4d27-bf5d-d5a4f845583c"
    Tables = "bd369af6-aec1-5ad0-b16a-f7cc5008161c"

[[deps.StyledStrings]]
deps = ["PrecompileTools", "TOML"]
git-tree-sha1 = "711c9650010c95814911c2005ea04e70e70e65ed"
uuid = "f489334b-da3d-4c2e-b8f0-e476e12c162b"
version = "1.0.3"

[[deps.SuiteSparse_jll]]
deps = ["Artifacts", "Libdl", "libblastrampoline_jll"]
uuid = "bea87d4a-7f5b-5778-9afe-8cc45184846c"
version = "7.2.1+1"

[[deps.TOML]]
deps = ["Dates"]
uuid = "fa267f1f-6049-4f14-aa54-33bafae1ed76"
version = "1.0.3"

[[deps.TableOperations]]
deps = ["SentinelArrays", "Tables"]
git-tree-sha1 = "29c4e17efdc17af88aaa926e551cc5411a5a052c"
uuid = "ab02a1b2-a7df-11e8-156e-fb1833f50b87"
version = "1.3.0"

[[deps.TableTraits]]
deps = ["IteratorInterfaceExtensions"]
git-tree-sha1 = "c06b2f539df1c6efa794486abfb6ed2022561a39"
uuid = "3783bdb8-4a98-5b6b-af9a-565f29a5fe9c"
version = "1.0.1"

[[deps.Tables]]
deps = ["DataAPI", "DataValueInterfaces", "IteratorInterfaceExtensions", "OrderedCollections", "TableTraits"]
git-tree-sha1 = "a94d9bdda1b7bed0046cea645639ab3f62196fac"
uuid = "bd369af6-aec1-5ad0-b16a-f7cc5008161c"
version = "1.14.0"

[[deps.Tar]]
deps = ["ArgTools", "SHA"]
uuid = "a4e569a6-e804-4fa4-b0f3-eef7a1d5b13e"
version = "1.10.0"

[[deps.Test]]
deps = ["InteractiveUtils", "Logging", "Random", "Serialization"]
uuid = "8dfed614-e22c-5e08-85e1-65c5234f0b40"

[[deps.Thrift2]]
deps = ["MacroTools", "OrderedCollections", "PrecompileTools"]
git-tree-sha1 = "d26a26bc308abb2fde7221f19abe188c5d4b4ab4"
uuid = "9be31aac-5446-47db-bfeb-416acd2e4415"
version = "0.2.2"

[[deps.Transducers]]
deps = ["Accessors", "ArgCheck", "BangBang", "Baselet", "CompositionsBase", "ConstructionBase", "DefineSingletons", "Distributed", "InitialValues", "Logging", "Markdown", "MicroCollections", "SplittablesBase", "Tables"]
git-tree-sha1 = "4aa1fdf6c1da74661f6f5d3edfd96648321dade9"
uuid = "28d57a85-8fef-5791-bfe6-a80928e7c999"
version = "0.4.85"

    [deps.Transducers.extensions]
    TransducersAdaptExt = "Adapt"
    TransducersBlockArraysExt = "BlockArrays"
    TransducersDataFramesExt = "DataFrames"
    TransducersLazyArraysExt = "LazyArrays"
    TransducersOnlineStatsBaseExt = "OnlineStatsBase"
    TransducersReferenceablesExt = "Referenceables"

    [deps.Transducers.weakdeps]
    Adapt = "79e6a3ab-5dfb-504d-930d-738a2a938a0e"
    BlockArrays = "8e7c35d0-a365-5155-bbbb-fb81a777f24e"
    DataFrames = "a93c6f00-e57d-5684-b7b6-d8193f3e46c0"
    LazyArrays = "5078a376-72f3-5289-bfd5-ec5146d43c02"
    OnlineStatsBase = "925886fa-5bf2-5e8e-b522-a9147a512338"
    Referenceables = "42d2dcc6-99eb-4e98-b66c-637b7d73030e"

[[deps.Tricks]]
git-tree-sha1 = "311349fd1c93a31f783f977a71e8b062a57d4101"
uuid = "410a4b4d-49e4-4fbc-ab6d-cb71b17b3775"
version = "0.1.13"

[[deps.URIs]]
deps = ["Serialization"]
git-tree-sha1 = "eb3b85ca904a1d1647b15acc091b113b8874b648"
uuid = "5c2747f8-b7ea-4ff2-ba2e-563bfd36b1d4"
version = "1.7.3"

[[deps.UUIDs]]
deps = ["Random", "SHA"]
uuid = "cf7118a7-6976-5b1a-9a39-7adc72f591a4"

[[deps.Unicode]]
uuid = "4ec0a83e-493e-50e2-b9ac-8f72acf5a8f5"

[[deps.UnsafeArrays]]
git-tree-sha1 = "c63023bd84f46f9df786c90180d4f79dbfdafa2a"
uuid = "c4a57d5a-5b31-53a6-b365-19f8c011fbd6"
version = "1.0.9"

[[deps.WeakRefStrings]]
deps = ["DataAPI", "InlineStrings", "Parsers"]
git-tree-sha1 = "0716e01c3b40413de5dedbc9c5c69f27cddfddfc"
uuid = "ea10d353-3f73-51f8-a26c-33c1cb351aa5"
version = "1.4.3"

[[deps.WellKnownGeometry]]
deps = ["GeoFormatTypes", "GeoInterface", "PrecompileTools"]
git-tree-sha1 = "e92055e4a7161554cce8f07645fea68f3e9b61f2"
uuid = "0f680547-7be7-4555-8820-bb198eeb646b"
version = "0.2.9"

    [deps.WellKnownGeometry.extensions]
    WellKnownGeometryMakieExt = "Makie"
    WellKnownGeometryRecipesBaseExt = "RecipesBase"

    [deps.WellKnownGeometry.weakdeps]
    Makie = "ee78f7c6-11fb-53f2-987a-cfe4a2b5a57a"
    RecipesBase = "3cdcf5f2-1ef4-517c-9805-6587b60abb01"

[[deps.XML2_jll]]
deps = ["Artifacts", "LazyJLLWrappers", "Libdl", "Libiconv_jll", "Zlib_jll"]
git-tree-sha1 = "23e76d5b9bfd8d95f4b33eab4ce964e724ce8534"
uuid = "02c8fc9c-b97f-50b9-bbe4-9be30ff0a78a"
version = "2.15.6"

[[deps.Zlib_jll]]
deps = ["Libdl"]
uuid = "83775a58-1f1d-513f-b197-d71354ab007a"
version = "1.2.13+1"

[[deps.Zstd_jll]]
deps = ["Artifacts", "JLLWrappers", "Libdl"]
git-tree-sha1 = "d8ddbe9d8bcde5bde9aa55c26020e6f53683fba6"
uuid = "3161d3a3-bdf6-5164-811a-617609db77b4"
version = "1.6.0+1"

[[deps.brotli_jll]]
deps = ["Artifacts", "JLLWrappers", "Libdl"]
git-tree-sha1 = "4a9d9cc85d2ef10db90a4b8c50785c3e205be63c"
uuid = "4611771a-a7d2-5e23-8d00-b1becdba1aae"
version = "1.2.1+1"

[[deps.libblastrampoline_jll]]
deps = ["Artifacts", "Libdl"]
uuid = "8e850b90-86db-534c-a0d3-1478176c7d93"
version = "5.11.0+0"

[[deps.nghttp2_jll]]
deps = ["Artifacts", "Libdl"]
uuid = "8e850ede-7688-5339-a07c-302acd2aaf8d"
version = "1.52.0+1"

[[deps.p7zip_jll]]
deps = ["Artifacts", "Libdl"]
uuid = "3f19e933-33d8-53b3-aaab-bd5110c3b7a0"
version = "17.4.0+2"

[[deps.snappy_jll]]
deps = ["Artifacts", "JLLWrappers", "Libdl"]
git-tree-sha1 = "ca88363dd41d2547f52118287dd34dbbc14f3eb7"
uuid = "fe1e1685-f7be-5f59-ac9f-4ca204017dfd"
version = "1.2.3+0"
"""

# ╔═╡ Cell order:
# ╠═6b1f2527-45f2-4caa-a9e1-9c2c129f4442
# ╟─bbda8234-c473-4a56-88b6-092d99e7551a
# ╠═6d9615f5-829e-4666-b015-e6fd7e5d9430
# ╟─97c1479d-29e4-4af0-969b-6d3d35015393
# ╟─13ad0394-43e6-40da-a5d8-61dcaa55d4f1
# ╟─d2dfc9c4-5c45-4816-a7cb-1c949a75c2f0
# ╠═194ab0fb-b3d5-4db4-b579-8862c7dc5052
# ╟─81e9fc44-6115-4b79-9c79-8df9b051bc1c
# ╟─ecb87886-33a3-4f34-814e-9b9316782753
# ╟─b6c558e2-e766-49c7-8ce5-f184aebc8d66
# ╠═58df7349-f6c7-453d-9a28-cf428795631c
# ╠═a21241ee-f807-48ed-899f-4d4ef07646ee
# ╠═8b7b1f68-0e22-4a2d-b95d-4c968c42a95e
# ╠═586f4009-42d2-406f-ac70-509ee0bd7492
# ╟─42d58251-681b-46c0-a478-d97b6ffabf15
# ╠═693159ef-6f9e-4916-a25a-edd0b0127d04
# ╠═af43d1b3-0d8a-40ee-bfc9-052300095e00
# ╟─c8e2a1d4-7f3b-4e92-a51c-6d8f0b234e19
# ╠═e3b4c5d6-7f8a-4b9c-a1d2-3e4f5a6b7c8d
# ╠═f1a9b2c3-4d5e-4f6a-8b7c-9d0e1f2a3b4c
# ╠═b6b5c976-f3b4-4aeb-97d7-117b159fa777
# ╠═0674137b-8ec2-4dea-b579-81e250d59eb3
# ╟─90848c6a-0888-4be6-aeab-c391a37cca38
# ╠═27a8ceb2-5960-45a2-a3ae-43f860513de5
# ╠═c2aeb919-e5af-4758-9d69-b8a49b4faccc
# ╠═a7c3d9e1-5b2f-4a8c-9e1d-3f6b8c4a2d5e
# ╟─b4e8f2a6-1c9d-4e7b-8a3f-5d2c9e1b7a4f
# ╟─d5f1a3c7-9e2b-4d8a-b6c4-2a7e9f1b3d5c
# ╟─00000000-0000-0000-0000-000000000001
# ╟─00000000-0000-0000-0000-000000000002
