module DelijnRoutes

using DataFrames
using Downloads
using GeoInterface
using GeoParquet
using JSON
using Parquet2
using SHA: sha256

include("DelijnMatching.jl")
using .DelijnMatching: match_routes
include("DelijnOverpass.jl")
include("DelijnNames.jl")
using .DelijnNames: nameconversion
include("DelijnSchedules.jl")
using .DelijnSchedules: variant_schedules, schedule_html
include("DelijnStopTable.jl")

const ENTITIES = [
    "1" => "Antwerpen",
    "2" => "Oost-Vlaanderen",
    "3" => "Vlaams-Brabant",
    "4" => "Limburg",
    "5" => "West-Vlaanderen",
]
const NETWORKS = Dict("1" => "DLAn", "2" => "DLOV", "3" => "DLVB", "4" => "DLLi", "5" => "DLWV")
const OVERPASS_CACHE_MAX_AGE = 14 * 86_400
const GTFS_DOWNLOAD_URL = "https://api.mobilitytwin.brussels/de-lijn/gtfs-parquet"

function extract_gtfs(archive, directory)
    isfile(archive) || error("GTFS archive not found at $archive.")
    mkpath(directory)
    seven_zip = Sys.which("7z")
    if !isnothing(seven_zip)
        run(Cmd(`$seven_zip x -y -o$directory $archive`))
    else
        unzip = Sys.which("unzip")
        isnothing(unzip) && error("Install 7-Zip or unzip to extract the GTFS archive.")
        run(Cmd(`$unzip -o $archive -d $directory`))
    end
    return directory
end

function download_gtfs(token, archive, directory)
    isempty(strip(token)) && throw(ArgumentError("Enter a bearer token to download the GTFS archive."))
    Downloads.download(GTFS_DOWNLOAD_URL, archive; headers=["Authorization" => "Bearer $(strip(token))"])
    return extract_gtfs(archive, directory)
end

function gtfs_table(directory, table, columns...)
    path = joinpath(directory, "$table.parquet")
    isfile(path) || error("Missing $path. Set DELIJN_GTFS_DIR to the extracted GTFS Parquet directory.")
    dataset = Parquet2.Dataset(path)
    values = map(column -> Parquet2.load(dataset, string(column)), columns)
    return DataFrame(NamedTuple{columns}(values); copycols=false)
end

function route_catalog(directory)
    routes = gtfs_table(directory, "routes", :route_id, :route_short_name, :route_long_name, :route_type, :route_color)
    line_ids = map(routes.route_id) do route_id
        ismissing(route_id) && return ""
        # De Lijn appends a direction digit, e.g. gr:delijn:30030 → 3003.
        matched = match(r"(?:^|:)([1-5][0-9]{3})[0-9]*$", string(route_id))
        isnothing(matched) ? "" : String(matched.captures[1])
    end
    result = copy(routes)
    result.line_id = line_ids
    return filter(row -> !isempty(row.line_id) && !isempty(text_value(row.route_short_name)), result)
end

text_value(value) = ismissing(value) || isnothing(value) ? "" : strip(string(value))

function line_options(routes, entity)
    province_routes = filter(row -> startswith(row.line_id, entity), routes)
    options = Pair{String, String}[]
    for variants in groupby(sort(province_routes, :line_id), :line_id)
        short_names = join(sort!(unique(text_value.(variants.route_short_name))), " / ")
        names = join(sort!(unique(filter(!isempty, text_value.(variants.route_long_name)))), " / ")
        line_id = first(variants.line_id)
        label = isempty(names) ? "$line_id · $short_names" : "$line_id · $short_names — $names"
        push!(options, line_id => label)
    end
    return options
end

function is_contiguous_part(short_sequence, long_sequence)
    n = length(short_sequence)
    n < length(long_sequence) || return false
    return any(long_sequence[i:i+n-1] == short_sequence for i in 1:(length(long_sequence)-n+1))
end

function representative(values)
    counts = Dict{String, Int}()
    for value in values
        text = text_value(value)
        isempty(text) || (counts[text] = get(counts, text, 0) + 1)
    end
    isempty(counts) && return ""
    return first(sort!(collect(keys(counts)); by=text -> (-counts[text], text)))
end

function stop_patterns(directory, routes; drop_shorter=true, min_trips=1)
    route_ids = Set(routes.route_id)
    trips = gtfs_table(directory, "trips", :trip_id, :route_id, :shape_id, :trip_headsign)
    trips = filter(row -> row.route_id in route_ids, trips)

    trip_ids = Set(trips.trip_id)
    times = gtfs_table(directory, "stop_times", :trip_id, :stop_id, :stop_sequence)
    times = filter(row -> row.trip_id in trip_ids, times)
    sort!(times, [:trip_id, :stop_sequence])

    sequences = combine(groupby(times, :trip_id), :stop_id => (ids -> Ref(collect(ids))) => :stops)
    joined = innerjoin(trips, sequences; on=:trip_id)
    patterns = combine(groupby(joined, [:route_id, :stops]), nrow => :trips,
        :shape_id => representative => :shape_id, :trip_headsign => representative => :headsign)
    filter!(row -> row.trips >= min_trips, patterns)
    sort!(patterns, [:route_id, order(:trips; rev=true), :shape_id])

    if drop_shorter
        patterns = filter(patterns) do row
            !any(other.route_id == row.route_id && is_contiguous_part(row.stops, other.stops) for other in eachrow(patterns))
        end
    end
    return patterns
end

function gtfs_stops(directory, patterns)
    stop_ids = Set(Iterators.flatten(patterns.stops))
    stops = gtfs_table(directory, "stops", :stop_id, :stop_code, :stop_name, :stop_lat, :stop_lon, :zone_id)
    return filter(row -> row.stop_id in stop_ids, stops)
end

function stop_zone(stop)
    zone = hasproperty(stop, :zone_id) ? text_value(stop.zone_id) : ""
    matched = match(r"([0-9]+)$", zone)
    return isnothing(matched) ? zone : matched.captures[1]
end

function platform_zone(stop, candidates)
    platform = closest_platform(stop, candidates)
    isnothing(platform) && return stop_zone(stop)
    zone = tag(platform, "zone:De_Lijn")
    return isempty(zone) ? stop_zone(stop) : zone
end

function gtfs_shapes(directory, patterns)
    shape_ids = Set(filter(!isempty, patterns.shape_id))
    shapes = gtfs_table(directory, "shapes", :shape_id, :shape_pt_sequence, :shape_pt_lat, :shape_pt_lon)
    selected = filter(row -> row.shape_id in shape_ids, shapes)
    return sort!(selected, [:shape_id, :shape_pt_sequence])
end

const DISCARDABLE_TAGS = Set((
    "created_by",
    "converted_by",
    "odbl",
    "odbl:note",
    "osmarender:nameDirection",
    "osmarender:renderName",
    "osmarender:renderRef",
    "osmarender:rendernames",
))

function xml_escape(value)
    return replace(string(value), '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;", '\'' => "&apos;")
end

function strip_city_name(name::AbstractString)
    s = strip(name)
    idx = findfirst(isspace, s)
    isnothing(idx) && return String(s)
    rest = strip(s[nextind(s, idx):end])
    return isempty(rest) ? String(s) : String(rest)
end

function filename_slug(text::AbstractString; max_len::Int=60)
    slug = strip(replace(text, r"[^\p{L}\p{N}-]+" => "_"), '_')
    length(slug) <= max_len && return String(slug)
    return String(strip(first(slug, max_len), '_'))
end

function skipped_stops_vs_regular(variant_stops, regular_stops_ordered, stop_info)
    vset = Set(variant_stops)
    skipped = String[]
    seen = Set{Any}()
    for sid in regular_stops_ordered
        (sid in vset || sid in seen) && continue
        push!(seen, sid)
        stop = get(stop_info, sid, nothing)
        isnothing(stop) && continue
        short_name = strip_city_name(text_value(stop.stop_name))
        isempty(short_name) || push!(skipped, short_name)
    end
    return unique(skipped)
end

function regular_stops_by_route(patterns, schedules=nothing)
    best = Dict{Any, Tuple{Int, Int, Vector{Any}}}()
    for (idx, p) in enumerate(eachrow(patterns))
        dates_count = (!isnothing(schedules) && idx <= length(schedules)) ? schedules[idx].active_dates : 0
        score = (dates_count, p.trips)
        if !haskey(best, p.route_id) || score > (best[p.route_id][1], best[p.route_id][2])
            best[p.route_id] = (dates_count, p.trips, collect(p.stops))
        end
    end
    return Dict(k => v[3] for (k, v) in best)
end

function extra_stops_vs_regular(variant_stops, regular_stops, stop_info)
    rset = Set(regular_stops)
    extra = NamedTuple[]
    seen = Set{Any}()
    for sid in variant_stops
        (sid in rset || sid in seen) && continue
        push!(seen, sid)
        stop = get(stop_info, sid, nothing)
        isnothing(stop) && continue
        full_name = text_value(stop.stop_name)
        short_name = strip_city_name(full_name)
        push!(extra, (stop_id=sid, full_name=full_name, short_name=short_name,
            ref=stop_ref(stop), lat=stop.stop_lat, lon=stop.stop_lon))
    end
    return extra
end

function gpx_track(points, name; waypoints=NamedTuple[])
    return sprint() do io
        println(io, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        println(io, "<gpx version=\"1.1\" creator=\"De Lijn GTFS to OSM\" xmlns=\"http://www.topografix.com/GPX/1/1\">")
        for wpt in waypoints
            (ismissing(wpt.lat) || ismissing(wpt.lon)) && continue
            println(io, "  <wpt lat=\"$(wpt.lat)\" lon=\"$(wpt.lon)\">")
            println(io, "    <name>", xml_escape(wpt.name), "</name>")
            isempty(wpt.cmt) || println(io, "    <cmt>", xml_escape(wpt.cmt), "</cmt>")
            println(io, "  </wpt>")
        end
        println(io, "  <trk><name>", xml_escape(name), "</name><trkseg>")
        for point in eachrow(points)
            println(io, "    <trkpt lat=\"$(point.shape_pt_lat)\" lon=\"$(point.shape_pt_lon)\"/>")
        end
        println(io, "  </trkseg></trk>")
        println(io, "</gpx>")
    end
end

function gpx_files(shapes, patterns, routes, stops; schedules=nothing, elements=nothing)
    line_id = only(unique(routes.line_id))
    public_refs = Dict(route.route_id => text_value(route.route_short_name) for route in eachrow(routes))
    route_info = Dict(route.route_id => route for route in eachrow(routes))
    stop_info = Dict(stop.stop_id => stop for stop in eachrow(stops))
    stop_names = Dict(stop.stop_id => text_value(stop.stop_name) for stop in eachrow(stops))
    points_by_shape = Dict(first(points.shape_id) => points for points in groupby(shapes, :shape_id))
    reg_stops = regular_stops_by_route(patterns, schedules)

    existing = Dict{String, Any}[]
    matches = fill(nothing, nrow(patterns))
    unmatched_osm_summary = ""
    if !isnothing(elements)
        platforms = index_platforms(elements)
        seen_rel = Set{Int64}()
        for el in elements
            if el["type"] == "relation" && tag(el, "type") == "route" && !(Int64(el["id"]) in seen_rel)
                push!(seen_rel, Int64(el["id"]))
                push!(existing, el)
            end
        end
        placeholders = Dict{String, Dict{String, Any}}()
        modes = [isequal(route_info[p.route_id].route_type, 0) ? "tram" : "bus" for p in eachrow(patterns)]
        variants = [stop_members(p.stops, stop_info, platforms, placeholders, mode; require_coords=false)
            for (p, mode) in zip(eachrow(patterns), modes)]
        matches = match_routes(eachrow(patterns), variants, existing)
        matched_set = Set(m for m in matches if !isnothing(m))
        unmatched_osm = [
            "$(rel["id"]) ($(isempty(tag(rel, "name")) ? "unnamed" : tag(rel, "name")))"
            for (j, rel) in enumerate(existing) if !(j in matched_set)
        ]
        isempty(unmatched_osm) || (unmatched_osm_summary = "Unmatched OSM relations: " * join(unmatched_osm, "; "))
    end

    files = Pair{String, String}[]
    for (index, variant) in enumerate(eachrow(patterns))
        points = get(points_by_shape, variant.shape_id, nothing)
        isnothing(points) && continue
        nrow(points) < 2 && continue
        ref = public_refs[variant.route_id]
        mode_label = isequal(route_info[variant.route_id].route_type, 0) ? "Tram" : "Bus"
        from_name = get(stop_names, first(variant.stops), "")
        to_name = get(stop_names, last(variant.stops), "")
        isempty(to_name) && (to_name = variant.headsign)

        reg_list = get(reg_stops, variant.route_id, Any[])
        extra = extra_stops_vs_regular(variant.stops, reg_list, stop_info)
        extra_short_names = unique([e.short_name for e in extra if !isempty(e.short_name)])
        skipped_short_names = skipped_stops_vs_regular(variant.stops, reg_list, stop_info)

        from_slug = filename_slug(isempty(from_name) ? variant.shape_id : from_name; max_len=40)
        to_slug = filename_slug(isempty(to_name) ? variant.shape_id : to_name; max_len=40)
        base = "De_Lijn_$(line_id)_$(lpad(index, 2, '0'))_$(from_slug)_to_$(to_slug)"
        if !isempty(extra_short_names)
            via_slug = filename_slug(join(first(extra_short_names, min(length(extra_short_names), 4)), "_"); max_len=60)
            isempty(via_slug) || (base *= "_via_$(via_slug)")
        end
        filename = "$base.gpx"

        oh = (!isnothing(schedules) && index <= length(schedules)) ? schedules[index].opening_hours : ""
        notes = (!isnothing(schedules) && index <= length(schedules)) ? schedules[index].notes : String[]
        m_idx = matches[index]
        match_status = isnothing(elements) ? "" :
            (isnothing(m_idx) ? "Unmatched GTFS variant (no existing OSM relation)" : "Matched OSM relation $(existing[m_idx]["id"])")

        info_parts = String[]
        isempty(match_status) || push!(info_parts, match_status)
        isempty(oh) || push!(info_parts, "opening_hours: $oh")
        isempty(notes) || push!(info_parts, join(notes, "; "))
        isempty(extra_short_names) || push!(info_parts, "Extra stops vs regular: " * join(extra_short_names, ", "))
        isempty(skipped_short_names) || push!(info_parts, "Skips vs regular: " * join(skipped_short_names, ", "))
        isempty(unmatched_osm_summary) || push!(info_parts, unmatched_osm_summary)
        cmt = join(info_parts, " | ")

        waypoints = NamedTuple[]
        first_stop = get(stop_info, first(variant.stops), nothing)
        if !isnothing(first_stop)
            push!(waypoints, (lat=first_stop.stop_lat, lon=first_stop.stop_lon,
                name="START: $(text_value(first_stop.stop_name))",
                cmt=isempty(cmt) ? "Start stop (ref: $(stop_ref(first_stop)))" : cmt))
        end
        for e in extra
            push!(waypoints, (lat=e.lat, lon=e.lon,
                name=e.short_name,
                cmt="Extra stop not in regular variant ($(e.full_name), ref: $(e.ref))"))
        end
        last_stop = get(stop_info, last(variant.stops), nothing)
        if !isnothing(last_stop) && last(variant.stops) != first(variant.stops)
            push!(waypoints, (lat=last_stop.stop_lat, lon=last_stop.stop_lon,
                name="END: $(text_value(last_stop.stop_name))",
                cmt="End stop (ref: $(stop_ref(last_stop)))"))
        end

        name = isempty(to_name) ? "$mode_label $ref ($(variant.shape_id))" : "$mode_label $ref $from_name - $to_name ($(variant.shape_id))"
        push!(files, filename => gpx_track(points, name; waypoints=waypoints))
    end
    return files
end

function gpx_filenames_by_index(files)
    isnothing(files) && return nothing
    result = Dict{Int, String}()
    for (filename, _) in files
        m = match(r"^De_Lijn_[0-9]+_([0-9]+)_", filename)
        isnothing(m) || (result[parse(Int, m.captures[1])] = filename)
    end
    return result
end

function gpx_zip(files)
    zip_command = Sys.which("zip")
    (isnothing(zip_command) || isempty(files)) && return nothing
    return mktempdir() do directory
        for (filename, gpx) in files
            write(joinpath(directory, filename), gpx)
        end
        run(Cmd(`$zip_command -q tracks.zip $(first.(files))`; dir=directory))
        return read(joinpath(directory, "tracks.zip"))
    end
end

function launch_josm(osm_filename, osm_contents, gpx_files;
        javaws=get(ENV, "DELIJN_JAVAWS", "/usr/share/icedtea-web/bin/javaws.sh"))
    isfile(javaws) || error("Java Web Start launcher not found at $javaws.")
    directory = mktempdir(; prefix="delijn-josm-")
    paths = String[]
    for (filename, contents) in Iterators.flatten(((osm_filename => osm_contents,), gpx_files))
        path = joinpath(directory, filename)
        write(path, contents)
        push!(paths, path)
    end

    # A bare JNLP URL after -arg would be treated as another application argument.
    args = String[javaws, "https://josm.openstreetmap.de/download/josm.jnlp"]
    for path in paths
        append!(args, ("-arg", path))
    end
    return run(Cmd(args); wait=false)
end

function stop_ref(stop)
    code = text_value(stop.stop_code)
    isempty(code) || return code
    result = match(r"[0-9]+$", string(stop.stop_id))
    return isnothing(result) ? "" : result.match
end

function stop_bounds(stops, padding)
    locations = dropmissing(stops, [:stop_lat, :stop_lon])
    isempty(locations) && return nothing
    south, north = extrema(locations.stop_lat)
    west, east = extrema(locations.stop_lon)
    return (south - padding, west - padding, north + padding, east + padding)
end

function platform_query(directory)
    stops = gtfs_table(directory, "stops", :stop_lat, :stop_lon)
    bounds = stop_bounds(stops, 0.02)
    isnothing(bounds) && error("The GTFS stop table has no coordinates for the shared OSM platform query.")
    south, west, north, east = bounds
    # Round outwards so minor changes in the GTFS feed keep the same cache entry.
    bbox = join((floor(south; digits=1), floor(west; digits=1), ceil(north; digits=1), ceil(east; digits=1)), ',')
    return """
        [out:json][timeout:60][bbox:$bbox];
        (
          nwr["ref:De_Lijn"]["public_transport"="platform"];
          nwr["ref:De_Lijn"]["highway"="bus_stop"];
          nwr["ref:De_Lijn"]["railway"~"^(tram_stop|platform)\$"];
        );
        out body center;
        """
end

function route_query(routes, stops)
    line_id = only(unique(routes.line_id))
    refs = sort!(unique(text_value.(routes.route_short_name)))
    network = NETWORKS[string(first(line_id))]
    bbox = stop_bounds(stops, 0.01)
    bounds = isnothing(bbox) ? "" : "($(join(bbox, ',')))"

    relation_types = "rel[\"type\"~\"^route(_master)?\$\"]"
    filters = ["$relation_types[\"ref:De_Lijn\"=$(JSON.json(line_id))];"]
    for route_id in sort!(unique(routes.route_id))
        push!(filters, "rel[\"type\"=\"route\"][\"gtfs:route_id\"=$(JSON.json(route_id))];")
    end
    # Older relations sometimes have only the public line number and the regional network code.
    for ref in refs
        push!(filters, "$relation_types[\"network\"=$(JSON.json(network))][\"ref\"=$(JSON.json(ref))][!\"ref:De_Lijn\"][!\"gtfs:route_id\"]$bounds;")
    end
    statements = join(filters, "\n")
    return "[out:json][timeout:60];\n(\n$statements\n)->.routes;\n(\n  .routes;\n  rel(br.routes)[\"type\"=\"route_master\"];\n);\nout meta;"
end

fresh_osm_file(path, max_age=OVERPASS_CACHE_MAX_AGE) = isfile(path) && 0 <= time() - mtime(path) < max_age

function read_osm_cache(path, max_age)
    try
        fresh_osm_file(path, max_age) || return nothing
        dataset = Parquet2.Dataset(path)
        rows = zip(Parquet2.load(dataset, "element_type"), Parquet2.load(dataset, "id"),
            Parquet2.load(dataset, "details_json"))
        elements = map(rows) do (type, id, details)
            element = Dict{String, Any}(JSON.parse(details))
            element["type"] = type
            element["id"] = id
            return element
        end
        return (elements=elements, timestamp=Parquet2.metadata(dataset, "timestamp_osm_base", ""), cached=true)
    catch err
        err isa InterruptException && rethrow()
        @warn "Could not read the Overpass cache" path exception=err
        return nothing
    end
end

function write_osm_cache(path, snapshot)
    rows = (element_type=String[el["type"] for el in snapshot.elements],
        id=Int64[el["id"] for el in snapshot.elements],
        details_json=String[JSON.json(Dict(k => v for (k, v) in el if k ∉ ("type", "id"))) for el in snapshot.elements])
    directory = mkpath(dirname(path))
    mktemp(directory) do temporary, io
        Parquet2.writefile(io, rows; metadata=Dict("timestamp_osm_base" => snapshot.timestamp))
        close(io)
        Base.Filesystem.rename(temporary, path)
    end
    return nothing
end

function fetch_osm(query; endpoint=get(ENV, "DELIJN_OVERPASS_URL", nothing),
        cache_directory=get(ENV, "DELIJN_OVERPASS_CACHE_DIR", joinpath(get(ENV, "XDG_CACHE_HOME", joinpath(homedir(), ".cache")), "delijn-overpass")),
        cache_max_age=OVERPASS_CACHE_MAX_AGE, scope="this line", allow_network=true)
    endpoints = isnothing(endpoint) ? (
        "https://overpass-api.de/api/interpreter",
        "https://overpass.private.coffee/api/interpreter",
    ) : (endpoint,)
    cache_path = if isempty(cache_directory) || cache_max_age <= 0
        nothing
    else
        key = bytes2hex(sha256(JSON.json(("v1", endpoints, query))))
        joinpath(cache_directory, "$key.parquet")
    end
    if !isnothing(cache_path)
        cached = read_osm_cache(cache_path, cache_max_age)
        isnothing(cached) || return cached
    end
    allow_network || return nothing

    failures = String[]
    for url in endpoints
        snapshot = try
            fetch_osm_snapshot(query, url)
        catch err
            err isa Union{ErrorException, Downloads.RequestError} || rethrow()
            push!(failures, "$url — $(sprint(showerror, err))")
            continue
        end
        if !isnothing(cache_path)
            try
                write_osm_cache(cache_path, snapshot)
            catch err
                err isa InterruptException && rethrow()
                @warn "Could not save the Overpass cache" cache_path exception=err
            end
        end
        return merge(snapshot, (cached=false,))
    end
    error("Overpass could not load $scope.\n" * join(failures, '\n'))
end

function fetch_osm_snapshot(query, endpoint)
    output = IOBuffer()
    response = Downloads.request(endpoint; method="POST", input=IOBuffer(query), output,
        headers=["Content-Type" => "text/plain; charset=utf-8", "User-Agent" => "DeLijn-GTFS-OSM/1.0"], timeout=90)
    body = String(take!(output))
    response.status == 200 || error("HTTP $(response.status)")
    return parse_overpass_response(body)
end

element_tags(element) = get(element, "tags", Dict{String, String}())
tag(element, key) = get(element_tags(element), key, "")

function is_overpass_platform(tags)
    transit = get(tags, "public_transport", "")
    return transit != "stop_position" && (transit == "platform" || get(tags, "highway", "") == "bus_stop" ||
        get(tags, "railway", "") in ("tram_stop", "platform"))
end

function geometry_point(geom)
    (ismissing(geom) || isnothing(geom)) && return nothing
    trait = GeoInterface.geomtrait(geom)
    if trait isa GeoInterface.PointTrait
        lon, lat = Float64(GeoInterface.x(geom)), Float64(GeoInterface.y(geom))
    else
        ext = GeoInterface.extent(geom)
        isnothing(ext) && return nothing
        lon = (Float64(ext.X[1]) + Float64(ext.X[2])) / 2
        lat = (Float64(ext.Y[1]) + Float64(ext.Y[2])) / 2
    end
    isfinite(lat) && isfinite(lon) && -90 <= lat <= 90 && -180 <= lon <= 180 || return nothing
    return (lat=lat, lon=lon)
end

function geoparquet_element_id(row, colset)
    for id_col in (Symbol("@id"), :osm_id, :id)
        if id_col in colset
            val = row[id_col]
            if val isa AbstractString
                m = match(r"^(node|way|relation)/([0-9]+)$", strip(val))
                isnothing(m) || return (String(m.captures[1]), parse(Int64, m.captures[2]))
            end
        end
    end
    type_col = :element_type in colset ? :element_type : (:type in colset ? :type : nothing)
    id_col = :id in colset ? :id : (:osm_id in colset ? :osm_id : nothing)
    if !isnothing(type_col) && !isnothing(id_col)
        t = text_value(row[type_col])
        id_val = row[id_col]
        if t in ("node", "way", "relation") && !ismissing(id_val) && !isnothing(id_val)
            id = id_val isa Integer ? Int64(id_val) : tryparse(Int64, strip(string(id_val)))
            isnothing(id) || return (t, id)
        end
    end
    return nothing
end

function geoparquet_tags(row, cols, geom_col)
    tags = Dict{String, String}()
    if :tags_json in cols
        raw = row[:tags_json]
        if raw isa AbstractString && !isempty(raw)
            parsed = JSON.parse(raw)
            if parsed isa AbstractDict
                for (k, v) in parsed
                    v isa AbstractString && (tags[String(k)] = String(v))
                end
            end
        end
    elseif :tags in cols
        raw = row[:tags]
        if raw isa AbstractDict
            for (k, v) in raw
                v isa AbstractString && (tags[String(k)] = String(v))
            end
        elseif raw isa AbstractString && startswith(lstrip(raw), '{')
            parsed = JSON.parse(raw)
            if parsed isa AbstractDict
                for (k, v) in parsed
                    v isa AbstractString && (tags[String(k)] = String(v))
                end
            end
        end
    end
    skip = Set((geom_col, :id, :osm_id, :type, :element_type, :tags, :tags_json))
    for col in cols
        col in skip && continue
        key = String(col)
        startswith(key, '@') && continue
        val = row[col]
        val isa AbstractString && !isempty(val) && (tags[key] = String(val))
    end
    return tags
end

function local_platforms(path, stops)
    df = DataFrame(GeoParquet.read(path))
    geom_cols = GeoInterface.geometrycolumns(df)
    geom_col = !isempty(geom_cols) ? first(geom_cols) : (:geometry in propertynames(df) ? :geometry : error("No geometry column found in $path."))
    cols = propertynames(df)
    colset = Set(cols)
    wanted_refs = Set(filter(!isempty, [stop_ref(stop) for stop in eachrow(stops)]))
    elements = Dict{String, Any}[]
    for row in eachrow(df)
        tags = geoparquet_tags(row, cols, geom_col)
        is_overpass_platform(tags) || continue
        refs = get(tags, "ref:De_Lijn", "")
        any(ref -> strip(ref) in wanted_refs, split(refs, ';')) || continue
        osm_id = geoparquet_element_id(row, colset)
        isnothing(osm_id) && continue
        pt = geometry_point(row[geom_col])
        isnothing(pt) && continue
        type, id = osm_id
        element = Dict{String, Any}("type" => type, "id" => id, "tags" => tags)
        position = Dict("lat" => pt.lat, "lon" => pt.lon)
        type == "node" ? merge!(element, position) : (element["center"] = position)
        push!(elements, element)
    end
    return elements
end

function osm_to_geoparquet(osm_path, parquet_path)
    element_types = String[]
    ids = Int64[]
    refs = String[]
    names = String[]
    tags_jsons = String[]
    coords = Tuple{Float64, Float64}[]

    scan_local_osm(osm_path) do element
        tags = element_tags(element)
        is_overpass_platform(tags) || return
        ref = get(tags, "ref:De_Lijn", "")
        isempty(ref) && return
        position = get(element, "center", element)
        haskey(position, "lat") && haskey(position, "lon") || return
        push!(element_types, String(element["type"]))
        push!(ids, Int64(element["id"]))
        push!(refs, ref)
        push!(names, get(tags, "name", ""))
        push!(tags_jsons, JSON.json(tags))
        push!(coords, (Float64(position["lon"]), Float64(position["lat"])))
    end

    geometries = [GeoInterface.Point(lon, lat) for (lon, lat) in coords]
    df = DataFrame(
        element_type = element_types,
        id = ids,
        var"ref:De_Lijn" = refs,
        name = names,
        tags_json = tags_jsons,
        geometry = geometries,
    )
    GeoParquet.write(parquet_path, df, (:geometry,))
    return nrow(df)
end

function local_line_snapshot(path, routes, stops)
    line_id = only(unique(routes.line_id))
    route_ids = Set(routes.route_id)
    public_refs = Set(text_value.(routes.route_short_name))
    network = NETWORKS[string(first(line_id))]
    wanted_refs = Set(filter(!isempty, [stop_ref(stop) for stop in eachrow(stops)]))
    platforms = Dict{String, Any}[]
    candidates = Dict{String, Any}[]
    master_candidates = Dict{String, Any}[]

    exact_match(tags) = get(tags, "ref:De_Lijn", "") == line_id || get(tags, "gtfs:route_id", "") in route_ids
    timestamp = scan_local_osm(path) do element
        tags = element_tags(element)
        kind = get(tags, "type", "")
        if element["type"] == "relation" && kind == "route"
            public_ref_match = get(tags, "ref", "") in public_refs &&
                (get(tags, "operator", "") == "De Lijn" || get(tags, "network", "") == network)
            exact_match(tags) || public_ref_match || return
            push!(candidates, element)
        elseif element["type"] == "relation" && kind == "route_master"
            push!(master_candidates, element)
        elseif is_overpass_platform(tags)
            refs = get(tags, "ref:De_Lijn", "")
            any(ref -> strip(ref) in wanted_refs, split(refs, ';')) || return
            position = get(element, "center", element)
            haskey(position, "lat") && haskey(position, "lon") && push!(platforms, element)
        end
    end

    # Untagged regional variants can share a public number. Use member refs to scope them to this line.
    platform_ids = Set((element["type"], element["id"]) for element in platforms)
    relations = filter(candidates) do element
        tags = element_tags(element)
        exact_match(tags) && return true
        isempty(get(tags, "ref:De_Lijn", "")) && isempty(get(tags, "gtfs:route_id", "")) || return false
        return any(member -> (member["type"], member["ref"]) in platform_ids, element["members"])
    end
    relation_ids = Set(element["id"] for element in relations)
    masters = filter(master_candidates) do element
        tags = element_tags(element)
        return exact_match(tags) || any(member -> member["type"] == "relation" && member["ref"] in relation_ids, element["members"])
    end
    return (elements=vcat(relations, masters, platforms), timestamp=timestamp)
end

function line_osm_data(routes, stops, platform_query; local_osm, local_geoparquet, allow_live=false)
    if fresh_osm_file(local_osm)
        snapshot = local_line_snapshot(local_osm, routes, stops)
        return (elements=snapshot.elements, timestamp=snapshot.timestamp, source="local OSM XML")
    end

    local_stops = fresh_osm_file(local_geoparquet)
    query = route_query(routes, stops)
    relations = fetch_osm(query; scope="route relations for this line", allow_network=allow_live || !local_stops)
    isnothing(relations) && return nothing
    platforms = fetch_osm(platform_query; scope="De Lijn stops", allow_network=!local_stops)
    platform_elements = isnothing(platforms) ? local_platforms(local_geoparquet, stops) : platforms.elements
    stop_source = isnothing(platforms) ? "stops from local GeoParquet" : platforms.cached ? "cached stops" : "downloaded stops"
    route_source = relations.cached ? "cached relations" : "downloaded relations"
    return (elements=vcat(relations.elements, platform_elements), timestamp=relations.timestamp, source="$stop_source · $route_source")
end

function index_platforms(elements)
    platforms = Dict{String, Vector{Any}}()
    for element in elements
        is_overpass_platform(element_tags(element)) || continue
        position = get(element, "center", element)
        haskey(position, "lat") && haskey(position, "lon") || continue
        for ref in strip.(split(tag(element, "ref:De_Lijn"), ';'; keepempty=false))
            push!(get!(platforms, ref, Any[]), element)
        end
    end
    return platforms
end

function closest_platform(stop, candidates)
    isempty(candidates) && return nothing
    ismissing(stop.stop_lat) && return nothing
    ismissing(stop.stop_lon) && return nothing
    lon_scale = cosd(stop.stop_lat)
    return argmin(candidates) do element
        point = get(element, "center", element)
        distance = (point["lat"] - stop.stop_lat)^2 + (lon_scale * (point["lon"] - stop.stop_lon))^2
        (distance, element["type"] != "node", element["id"])
    end
end

function osm_member(type, ref, role="")
    return Dict{String, Any}("type" => type, "ref" => ref, "role" => role)
end

function stop_members(sequence, stops, platforms, placeholders, mode; require_coords=true)
    members = Dict{String, Any}[]
    previous_id = nothing
    for stop_id in sequence
        stop_id == previous_id && continue
        previous_id = stop_id
        stop = stops[stop_id]
        ref = stop_ref(stop)
        platform = closest_platform(stop, get(platforms, ref, Any[]))
        if isnothing(platform)
            platform = get!(placeholders, stop_id) do
                if require_coords && (ismissing(stop.stop_lat) || ismissing(stop.stop_lon))
                    error("Missing GTFS coordinates for stop $stop_id.")
                end
                converted_name = nameconversion(text_value(stop.stop_name), platform_zone(stop, get(platforms, ref, Any[])))
                return Dict{String, Any}(
                    "id" => -(length(placeholders) + 1), "type" => "node", "lat" => stop.stop_lat, "lon" => stop.stop_lon,
                    "tags" => Dict("public_transport" => "platform", mode => "yes", "name" => converted_name,
                        "ref:De_Lijn" => ref, "fixme" => "Position from GTFS; verify in OpenStreetMap"))
            end
        end
        push!(members, osm_member(platform["type"], platform["id"], "platform"))
    end
    return members
end

function select_route_master(masters, line_id, public_refs, relation_ids)
    isempty(masters) && return nothing
    seen = Set{Int}()
    unique_masters = Dict{String, Any}[]
    for master in masters
        id = get(master, "id", nothing)
        if isnothing(id) || !(id in seen)
            isnothing(id) || push!(seen, id)
            push!(unique_masters, master)
        end
    end
    return argmin(unique_masters) do master
        tags = element_tags(master)
        exact_line = get(tags, "ref:De_Lijn", "") == line_id
        shared_routes = count(member -> member["type"] == "relation" && member["ref"] in relation_ids, get(master, "members", Any[]))
        ref_match = get(tags, "ref", "") in public_refs
        (!exact_line, -shared_routes, !ref_match, get(master, "id", typemax(Int)))
    end
end

function non_discardable_tags(tags)
    return Dict(k => v for (k, v) in tags if !(k in DISCARDABLE_TAGS))
end

function build_osm(routes, patterns, stops, elements; include_new_relations=true, include_new_stops=true,
        schedules=nothing, gpx_filenames=nothing)
    line_id = only(unique(routes.line_id))
    default_network = NETWORKS[string(first(line_id))]
    public_refs = Set(text_value.(routes.route_short_name))
    stop_info = Dict(stop.stop_id => stop for stop in eachrow(stops))
    route_info = Dict(route.route_id => route for route in eachrow(routes))
    reg_stops = regular_stops_by_route(patterns, schedules)
    platforms = index_platforms(elements)
    existing = filter(el -> el["type"] == "relation" && tag(el, "type") == "route", elements)
    masters = filter(el -> el["type"] == "relation" && tag(el, "type") == "route_master", elements)
    placeholders = Dict{String, Dict{String, Any}}()
    modes = [isequal(route_info[p.route_id].route_type, 0) ? "tram" : "bus" for p in eachrow(patterns)]
    variants = [stop_members(p.stops, stop_info, platforms, placeholders, mode; require_coords=include_new_stops)
        for (p, mode) in zip(eachrow(patterns), modes)]
    matches = match_routes(eachrow(patterns), variants, existing)
    relations = Dict{String, Any}[]
    next_id = -length(placeholders)
    new_id() = (next_id -= 1)

    unmatched_gtfs_notes = String[]
    for (idx, (p, mode, members, match_index)) in enumerate(zip(eachrow(patterns), modes, variants, matches))
        route = route_info[p.route_id]
        old = isnothing(match_index) ? nothing : existing[match_index]
        oh = (!isnothing(schedules) && idx <= length(schedules)) ? schedules[idx].opening_hours : ""
        notes = (!isnothing(schedules) && idx <= length(schedules)) ? schedules[idx].notes : String[]
        gpx_name = (!isnothing(gpx_filenames) && haskey(gpx_filenames, idx)) ? gpx_filenames[idx] : ""
        reg_list = get(reg_stops, p.route_id, Any[])
        extra = extra_stops_vs_regular(p.stops, reg_list, stop_info)
        extra_short = unique([e.short_name for e in extra if !isempty(e.short_name)])
        skipped_short = skipped_stops_vs_regular(p.stops, reg_list, stop_info)

        if isnothing(old)
            summary_parts = String["#$(lpad(idx, 2, '0'))"]
            isempty(gpx_name) || push!(summary_parts, gpx_name)
            isempty(oh) || push!(summary_parts, "($oh)")
            push!(unmatched_gtfs_notes, join(summary_parts, " "))
        end
        !include_new_relations && isnothing(old) && continue

        relation = isnothing(old) ? Dict{String, Any}("id" => new_id()) : Dict{String, Any}(old)
        tags = Dict{String, String}(element_tags(relation))
        from_stop = stop_info[first(p.stops)]
        to_stop = stop_info[last(p.stops)]
        from = nameconversion(text_value(from_stop.stop_name), platform_zone(from_stop, get(platforms, stop_ref(from_stop), Any[])))
        to = nameconversion(text_value(to_stop.stop_name), platform_zone(to_stop, get(platforms, stop_ref(to_stop), Any[])))
        ref = text_value(route.route_short_name)
        network = get(tags, "network", default_network)
        mode_label = titlecase(mode)
        merge!(tags, Dict("type" => "route", "route" => mode, "operator" => "De Lijn",
            "network" => network, "ref" => ref, "ref:De_Lijn" => line_id,
            "public_transport:version" => "2", "name" => "$mode_label $ref $from - $to",
            "from" => from, "to" => to, "gtfs:route_id" => string(p.route_id)))
        isempty(p.shape_id) || (tags["gtfs:shape_id"] = p.shape_id)
        color = text_value(route.route_color)
        isempty(color) || (tags["colour"] = startswith(color, '#') ? color : "#$color")

        # Discardable JOSM helper tags (stripped automatically before upload).
        isempty(oh) || (tags["odbl"] = oh)
        note_parts = String[]
        isempty(notes) || push!(note_parts, join(notes, "; "))
        isempty(extra_short) || push!(note_parts, "extra stops: " * join(extra_short, ", "))
        isempty(skipped_short) || push!(note_parts, "skips: " * join(skipped_short, ", "))
        isempty(note_parts) || (tags["odbl:note"] = join(note_parts, " | "))
        isempty(gpx_name) || (tags["converted_by"] = gpx_name)
        tags["created_by"] = isnothing(old) ? "unmatched GTFS #$(lpad(idx, 2, '0'))" : "matched GTFS #$(lpad(idx, 2, '0'))"

        if !include_new_stops
            members = filter(member -> member["ref"] >= 0, members)
        end
        if !isnothing(old)
            road_members = filter(old["members"]) do member
                member["type"] == "way" && !startswith(member["role"], "platform") && !startswith(member["role"], "stop")
            end
            members = vcat(members, road_members)
        end
        relation["members"] = members
        relation["tags"] = tags
        if !isnothing(old) && (members != old["members"] || non_discardable_tags(tags) != non_discardable_tags(element_tags(old)))
            relation["action"] = "modify"
        end
        push!(relations, relation)
    end

    matched_existing_indices = Set(m for m in matches if !isnothing(m))
    unmatched_osm_notes = String[]
    seen_unmatched_ids = Set{Int64}()
    for (j, rel) in enumerate(existing)
        j in matched_existing_indices && continue
        rid = Int64(rel["id"])
        rid in seen_unmatched_ids && continue
        push!(seen_unmatched_ids, rid)
        rname = tag(rel, "name")
        push!(unmatched_osm_notes, isempty(rname) ? "$rid" : "$rid ($rname)")
    end

    exported_routes = length(relations)
    if !isempty(relations)
        matched_ids = Set(route["id"] for route in relations if route["id"] > 0)
        old = select_route_master(masters, line_id, public_refs, matched_ids)
        if include_new_relations || !isnothing(old)
            master = isnothing(old) ? Dict{String, Any}("id" => new_id()) : Dict{String, Any}(old)
            members = Dict{String, Any}[osm_member("relation", route["id"]) for route in relations]
            tags = Dict{String, String}(element_tags(master))
            route = first(eachrow(routes))
            ref = text_value(route.route_short_name)
            network = get(tags, "network", default_network)
            master_mode = first(modes)
            long_name = text_value(route.route_long_name)
            master_name = isempty(long_name) ? "$(titlecase(master_mode)) $ref" : "$(titlecase(master_mode)) $ref $long_name"
            merge!(tags, Dict("type" => "route_master", "route_master" => master_mode, "operator" => "De Lijn",
                "network" => network, "ref" => ref, "ref:De_Lijn" => line_id,
                "name" => master_name))
            isempty(unmatched_gtfs_notes) || (tags["odbl:note"] = "Unmatched GTFS: " * join(unmatched_gtfs_notes, "; "))
            isempty(unmatched_osm_notes) || (tags["osmarender:rendernames"] = "Unmatched OSM relations: " * join(unmatched_osm_notes, "; "))
            if !isnothing(old)
                member_ids = Set(member["ref"] for member in members)
                members = vcat(members, filter(member -> member["type"] != "relation" || !(member["ref"] in member_ids), old["members"]))
                if members != old["members"] || non_discardable_tags(tags) != non_discardable_tags(element_tags(old))
                    master["action"] = "modify"
                end
            end
            master["members"] = members
            master["tags"] = tags
            push!(relations, master)
        end
    end

    referenced_node_ids = Set{Int}()
    if include_new_stops
        for relation in relations
            for member in relation["members"]
                if member["type"] == "node" && member["ref"] < 0
                    push!(referenced_node_ids, member["ref"])
                end
            end
        end
    end
    nodes = sort!(filter(node -> node["id"] in referenced_node_ids, collect(values(placeholders))); by=node -> -node["id"])
    return (relations=relations, nodes=nodes, matched=count(!isnothing, matches), exported_routes=exported_routes)
end

function write_tags(io, element)
    tags = element_tags(element)
    for key in sort!(collect(keys(tags)))
        isempty(tags[key]) && continue
        println(io, "    <tag k=\"$(xml_escape(key))\" v=\"$(xml_escape(tags[key]))\"/>")
    end
end

function osm_xml(relations, nodes=[]; upload_false=true)
    upload_attr = upload_false ? " upload=\"false\"" : ""
    return sprint() do io
        println(io, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        println(io, "<osm version=\"0.6\" generator=\"De Lijn GTFS to OSM\"$upload_attr>")
        for node in nodes
            println(io, "  <node id=\"$(node["id"])\" lat=\"$(node["lat"])\" lon=\"$(node["lon"])\">")
            write_tags(io, node)
            println(io, "  </node>")
        end
        for relation in relations
            print(io, "  <relation id=\"$(relation["id"])\"")
            for key in ("version", "timestamp", "changeset", "uid", "user", "visible", "action")
                value = get(relation, key, nothing)
                isnothing(value) || print(io, " $key=\"$(xml_escape(value))\"")
            end
            println(io, ">")
            for member in relation["members"]
                type = xml_escape(member["type"])
                ref = member["ref"]
                role = xml_escape(member["role"])
                println(io, "    <member type=\"$type\" ref=\"$ref\" role=\"$role\"/>")
            end
            write_tags(io, relation)
            println(io, "  </relation>")
        end
        println(io, "</osm>")
    end
end

end
