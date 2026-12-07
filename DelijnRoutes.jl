module DelijnRoutes

using DataFrames
using Downloads
using JSON
using Parquet2
using SHA: sha256
using Tar

include("DelijnMatching.jl")
using .DelijnMatching: match_routes
include("DelijnOverpass.jl")
include("DelijnNames.jl")
using .DelijnNames: nameconversion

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

function gtfs_shapes(directory, patterns)
    shape_ids = Set(filter(!isempty, patterns.shape_id))
    shapes = gtfs_table(directory, "shapes", :shape_id, :shape_pt_sequence, :shape_pt_lat, :shape_pt_lon)
    selected = filter(row -> row.shape_id in shape_ids, shapes)
    return sort!(selected, [:shape_id, :shape_pt_sequence])
end

function xml_escape(value)
    return replace(string(value), '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;", '\'' => "&apos;")
end

function gpx_track(points, name)
    return sprint() do io
        println(io, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        println(io, "<gpx version=\"1.1\" creator=\"De Lijn GTFS to OSM\" xmlns=\"http://www.topografix.com/GPX/1/1\">")
        println(io, "  <trk><name>", xml_escape(name), "</name><trkseg>")
        for point in eachrow(points)
            println(io, "    <trkpt lat=\"$(point.shape_pt_lat)\" lon=\"$(point.shape_pt_lon)\"/>")
        end
        println(io, "  </trkseg></trk>")
        println(io, "</gpx>")
    end
end

function gpx_files(shapes, patterns, routes, stops)
    line_id = only(unique(routes.line_id))
    public_refs = Dict(route.route_id => text_value(route.route_short_name) for route in eachrow(routes))
    stop_names = Dict(stop.stop_id => nameconversion(text_value(stop.stop_name), stop_zone(stop)) for stop in eachrow(stops))
    points_by_shape = Dict(first(points.shape_id) => points for points in groupby(shapes, :shape_id))
    files = Pair{String, String}[]
    for (index, variant) in enumerate(eachrow(patterns))
        points = get(points_by_shape, variant.shape_id, nothing)
        isnothing(points) && continue
        nrow(points) < 2 && continue
        ref = public_refs[variant.route_id]
        destination = get(stop_names, last(variant.stops), "")
        isempty(destination) && (destination = variant.headsign)
        name = isempty(destination) ? "De Lijn $ref ($(variant.shape_id))" : "De Lijn $ref — $destination ($(variant.shape_id))"
        suffix = replace(isempty(destination) ? variant.shape_id : destination, r"[^\p{L}\p{N}-]+" => "_")
        filename = "De_Lijn_$(line_id)_$(lpad(index, 2, '0'))_$(suffix).gpx"
        push!(files, filename => gpx_track(points, name))
    end
    return files
end

function stop_zone(stop)
    zone = hasproperty(stop, :zone_id) ? text_value(stop.zone_id) : ""
    matched = match(r"([0-9]+)$", zone)
    return isnothing(matched) ? zone : matched.captures[1]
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
    return "[out:json][timeout:60];\n(\n$statements\n);\nout meta;"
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

function local_platforms(path, stops)
    data = JSON.lazyfile(path)
    JSON.parse(data["type"]) == "FeatureCollection" || error("Expected a GeoJSON FeatureCollection in $path.")
    wanted_refs = Set(filter(!isempty, [stop_ref(stop) for stop in eachrow(stops)]))
    elements = Dict{String, Any}[]
    foreach(data["features"]) do raw_feature
        feature = JSON.parse(raw_feature)
        tags = get(feature, "properties", nothing)
        tags isa AbstractDict && is_overpass_platform(tags) || return
        refs = get(tags, "ref:De_Lijn", "")
        any(ref -> strip(ref) in wanted_refs, split(refs, ';')) || return
        osm_id = match(r"^(node|way|relation)/([0-9]+)$", get(tags, "@id", get(feature, "id", "")))
        isnothing(osm_id) && return
        geometry = get(feature, "geometry", nothing)
        geometry isa AbstractDict && get(geometry, "type", "") == "Point" || return
        coords = get(geometry, "coordinates", nothing)
        coords isa AbstractVector && length(coords) >= 2 && all(x -> x isa Real && isfinite(x), coords[1:2]) || return
        lon, lat = coords
        -90 <= lat <= 90 && -180 <= lon <= 180 || return
        type, id = osm_id.captures
        element = Dict{String, Any}("type" => String(type), "id" => parse(Int64, id),
            "tags" => Dict(key => value for (key, value) in tags if !startswith(key, '@') && value isa AbstractString))
        position = Dict("lat" => lat, "lon" => lon)
        type == "node" ? merge!(element, position) : (element["center"] = position)
        push!(elements, element)
    end
    return elements
end

function local_line_snapshot(path, routes, stops)
    line_id = only(unique(routes.line_id))
    route_ids = Set(routes.route_id)
    public_refs = Set(text_value.(routes.route_short_name))
    network = NETWORKS[string(first(line_id))]
    wanted_refs = Set(filter(!isempty, [stop_ref(stop) for stop in eachrow(stops)]))
    platforms = Dict{String, Any}[]
    candidates = Dict{String, Any}[]

    exact_match(tags) = get(tags, "ref:De_Lijn", "") == line_id || get(tags, "gtfs:route_id", "") in route_ids
    timestamp = scan_local_osm(path) do element
        element["id"] > 0 && get(element, "action", "") != "delete" || return
        tags = element_tags(element)
        kind = get(tags, "type", "")
        if element["type"] == "relation" && kind in ("route", "route_master")
            public_ref_match = get(tags, "ref", "") in public_refs &&
                (get(tags, "operator", "") == "De Lijn" || get(tags, "network", "") == network)
            exact_match(tags) || public_ref_match || return
            push!(candidates, element)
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
        get(tags, "type", "") == "route" || return false
        exact_match(tags) && return true
        isempty(get(tags, "ref:De_Lijn", "")) && isempty(get(tags, "gtfs:route_id", "")) || return false
        return any(member -> (member["type"], member["ref"]) in platform_ids, element["members"])
    end
    relation_ids = Set(element["id"] for element in relations)
    masters = filter(candidates) do element
        tags = element_tags(element)
        get(tags, "type", "") == "route_master" || return false
        return exact_match(tags) || any(member -> member["type"] == "relation" && member["ref"] in relation_ids, element["members"])
    end
    return (elements=vcat(relations, masters, platforms), timestamp=timestamp)
end

function line_osm_data(routes, stops, platform_query; local_osm, local_geojson, allow_live=false)
    if fresh_osm_file(local_osm)
        snapshot = local_line_snapshot(local_osm, routes, stops)
        return (elements=snapshot.elements, timestamp=snapshot.timestamp, source="local OSM XML")
    end

    local_stops = fresh_osm_file(local_geojson)
    query = route_query(routes, stops)
    relations = fetch_osm(query; scope="route relations for this line", allow_network=allow_live || !local_stops)
    isnothing(relations) && return nothing
    platforms = fetch_osm(platform_query; scope="De Lijn stops", allow_network=!local_stops)
    platform_elements = isnothing(platforms) ? local_platforms(local_geojson, stops) : platforms.elements
    stop_source = isnothing(platforms) ? "stops from local GeoJSON" : platforms.cached ? "cached stops" : "downloaded stops"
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

function stop_members(sequence, stops, platforms, placeholders, mode; create_new)
    members = Dict{String, Any}[]
    previous_id = nothing
    for stop_id in sequence
        stop_id == previous_id && continue
        previous_id = stop_id
        stop = stops[stop_id]
        ref = stop_ref(stop)
        platform = closest_platform(stop, get(platforms, ref, Any[]))
        if isnothing(platform)
            if !create_new
                push!(members, osm_member("node", 0, "platform"))
                continue
            end
            platform = get!(placeholders, stop_id) do
                if ismissing(stop.stop_lat) || ismissing(stop.stop_lon)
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

function platform_zone(stop, candidates)
    platform = closest_platform(stop, candidates)
    isnothing(platform) && return stop_zone(stop)
    zone = tag(platform, "zone:De_Lijn")
    return isempty(zone) ? stop_zone(stop) : zone
end

function build_osm(routes, patterns, stops, elements; upload_no=true, create_new=false)
    line_id = only(unique(routes.line_id))
    default_network = NETWORKS[string(first(line_id))]
    stop_info = Dict(stop.stop_id => stop for stop in eachrow(stops))
    route_info = Dict(route.route_id => route for route in eachrow(routes))
    platforms = index_platforms(elements)
    existing = filter(el -> el["type"] == "relation" && tag(el, "type") == "route", elements)
    masters = filter(el -> el["type"] == "relation" && tag(el, "type") == "route_master", elements)
    placeholders = Dict{String, Dict{String, Any}}()
    modes = [isequal(route_info[p.route_id].route_type, 0) ? "tram" : "bus" for p in eachrow(patterns)]
    variants = [stop_members(p.stops, stop_info, platforms, placeholders, mode; create_new)
        for (p, mode) in zip(eachrow(patterns), modes)]
    matches = match_routes(eachrow(patterns), variants, existing)
    relations = Dict{String, Any}[]
    matched = 0
    skipped = 0
    preserved_members = 0
    next_id = -length(placeholders)
    new_id() = (next_id -= 1)

    for (p, mode, members, match_index) in zip(eachrow(patterns), modes, variants, matches)
        route = route_info[p.route_id]
        old = isnothing(match_index) ? nothing : existing[match_index]
        if isnothing(old) ? !create_new : !is_exportable_relation(old)
            skipped += 1
            continue
        end
        matched += !isnothing(old)
        relation = isnothing(old) ? Dict{String, Any}("id" => new_id()) : Dict{String, Any}(old)
        tags = Dict{String, String}(element_tags(relation))
        from_stop = stop_info[first(p.stops)]
        to_stop = stop_info[last(p.stops)]
        from = nameconversion(text_value(from_stop.stop_name), platform_zone(from_stop, get(platforms, stop_ref(from_stop), Any[])))
        to = nameconversion(text_value(to_stop.stop_name), platform_zone(to_stop, get(platforms, stop_ref(to_stop), Any[])))
        ref = text_value(route.route_short_name)
        network = get(tags, "network", default_network)
        merge!(tags, Dict("type" => "route", "route" => mode, "operator" => "De Lijn",
            "network" => network, "ref" => ref, "ref:De_Lijn" => line_id,
            "public_transport:version" => "2", "name" => "De Lijn $ref $from - $to",
            "from" => from, "to" => to, "gtfs:route_id" => string(p.route_id)))
        upload_no && (tags["upload"] = "no")
        isempty(p.shape_id) || (tags["gtfs:shape_id"] = p.shape_id)
        color = text_value(route.route_color)
        isempty(color) || (tags["colour"] = startswith(color, '#') ? color : "#$color")

        if !isnothing(old)
            if !create_new && any(member -> member["ref"] == 0, members)
                members = old["members"]
                preserved_members += 1
            else
                other_members = filter(old["members"]) do member
                    !(member["role"] in ("platform", "platform_entry_only", "platform_exit_only"))
                end
                members = vcat(members, other_members)
            end
        end
        relation["members"] = members
        relation["tags"] = tags
        if !isnothing(old) && (members != old["members"] || tags != element_tags(old))
            relation["action"] = "modify"
        end
        push!(relations, relation)
    end

    export_master = length(masters) == 1 ? is_exportable_relation(only(masters)) : isempty(masters) && create_new
    if !isempty(relations) && export_master
        old = length(masters) == 1 ? only(masters) : nothing
        master = isnothing(old) ? Dict{String, Any}("id" => new_id()) : Dict{String, Any}(old)
        members = Dict{String, Any}[osm_member("relation", route["id"]) for route in relations]
        tags = Dict{String, String}(element_tags(master))
        route = first(eachrow(routes))
        ref = text_value(route.route_short_name)
        network = get(tags, "network", default_network)
        merge!(tags, Dict("type" => "route_master", "route_master" => first(modes), "operator" => "De Lijn",
            "network" => network, "ref" => ref, "ref:De_Lijn" => line_id,
            "name" => "De Lijn $ref $(nameconversion(text_value(route.route_long_name), ""))"))
        upload_no && (tags["upload"] = "no")
        if !isnothing(old)
            old_ids = Set(member["ref"] for member in old["members"] if member["type"] == "relation")
            members = vcat(old["members"], filter(member -> !(member["ref"] in old_ids), members))
            if members != old["members"] || tags != element_tags(old)
                master["action"] = "modify"
            end
        end
        master["members"] = members
        master["tags"] = tags
        push!(relations, master)
    end
    used_nodes = Set(member["ref"] for relation in relations for member in relation["members"]
        if member["type"] == "node" && member["ref"] < 0)
    nodes = filter(node -> node["id"] in used_nodes, collect(values(placeholders)))
    return (relations=relations, nodes=sort!(nodes; by=node -> -node["id"]), matched=matched,
        skipped=skipped, preserved_members=preserved_members)
end

function is_exportable_relation(element)
    version = get(element, "version", nothing)
    return element["id"] > 0 && overpass_integer(version) && version > 0 &&
        all(member -> member["ref"] > 0, element["members"])
end

function write_tags(io, element)
    tags = element_tags(element)
    for key in sort!(collect(keys(tags)))
        isempty(tags[key]) && continue
        println(io, "    <tag k=\"$(xml_escape(key))\" v=\"$(xml_escape(tags[key]))\"/>")
    end
end

function osm_xml(relations, nodes=[]; include_upload_no=true)
    return sprint() do io
        println(io, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        upload_attribute = include_upload_no ? " upload=\"no\"" : ""
        println(io, "<osm version=\"0.6\" generator=\"De Lijn GTFS to OSM\"$upload_attribute>")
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
