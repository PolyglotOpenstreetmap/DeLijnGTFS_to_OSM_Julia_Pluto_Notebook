function align_stop_columns(columns)
    isempty(columns) && return (row_keys=String[], grid=Matrix{Any}(undef, 0, 0))
    order = sortperm([length(col.stops) for col in columns]; rev=true)
    first_idx = first(order)
    row_keys = String[s.key for s in columns[first_idx].stops]
    aligned = Dict{Int, Vector{Any}}(first_idx => Any[s for s in columns[first_idx].stops])

    for col_idx in Iterators.drop(order, 1)
        seq = columns[col_idx].stops
        n = length(row_keys)
        m = length(seq)
        dp = zeros(Int, n + 1, m + 1)
        for i in 1:n
            rk = row_keys[i]
            for j in 1:m
                dp[i + 1, j + 1] = rk == seq[j].key ? dp[i, j] + 1 : max(dp[i, j + 1], dp[i + 1, j])
            end
        end

        new_keys = String[]
        existing_indices = collect(keys(aligned))
        new_existing = Dict{Int, Vector{Any}}(k => Any[] for k in existing_indices)
        new_col = Any[]

        i, j = n, m
        while i > 0 || j > 0
            if i > 0 && j > 0 && row_keys[i] == seq[j].key
                push!(new_keys, row_keys[i])
                for k in existing_indices
                    push!(new_existing[k], aligned[k][i])
                end
                push!(new_col, seq[j])
                i -= 1
                j -= 1
            elseif j > 0 && (i == 0 || dp[i + 1, j] >= dp[i, j + 1])
                push!(new_keys, seq[j].key)
                for k in existing_indices
                    push!(new_existing[k], nothing)
                end
                push!(new_col, seq[j])
                j -= 1
            else
                push!(new_keys, row_keys[i])
                for k in existing_indices
                    push!(new_existing[k], aligned[k][i])
                end
                push!(new_col, nothing)
                i -= 1
            end
        end

        reverse!(new_keys)
        for k in existing_indices
            reverse!(new_existing[k])
        end
        reverse!(new_col)

        row_keys = new_keys
        aligned = new_existing
        aligned[col_idx] = new_col
    end

    nrows = length(row_keys)
    ncols = length(columns)
    grid = Matrix{Any}(undef, nrows, ncols)
    for c in 1:ncols
        col_vec = aligned[c]
        for r in 1:nrows
            grid[r, c] = col_vec[r]
        end
    end
    return (row_keys=row_keys, grid=grid)
end

function stop_sequence_columns(routes, patterns, stops, elements=nothing)
    stop_info = Dict(stop.stop_id => stop for stop in eachrow(stops))
    route_info = Dict(route.route_id => route for route in eachrow(routes))
    has_osm = !isnothing(elements)

    platforms = has_osm ? index_platforms(elements) : Dict{String, Vector{Any}}()
    elements_by_id = Dict{Tuple{String, Int64}, Dict{String, Any}}()
    existing_all = Dict{String, Any}[]
    if has_osm
        seen_rel = Set{Int64}()
        for el in elements
            t = get(el, "type", "")
            id = get(el, "id", nothing)
            if t isa AbstractString && id isa Integer
                elements_by_id[(String(t), Int64(id))] = el
                if t == "relation" && tag(el, "type") == "route" && !(Int64(id) in seen_rel)
                    push!(seen_rel, Int64(id))
                    push!(existing_all, el)
                end
            end
        end
    end

    placeholders = Dict{String, Dict{String, Any}}()
    modes = [isequal(route_info[p.route_id].route_type, 0) ? "tram" : "bus" for p in eachrow(patterns)]
    variants = has_osm ?
        [stop_members(p.stops, stop_info, platforms, placeholders, mode; require_coords=false) for (p, mode) in zip(eachrow(patterns), modes)] :
        [Dict{String, Any}[] for _ in 1:nrow(patterns)]
    matches = has_osm ? match_routes(eachrow(patterns), variants, existing_all) : fill(nothing, nrow(patterns))

    gtfs_cols = NamedTuple[]
    for (idx, p) in enumerate(eachrow(patterns))
        route = route_info[p.route_id]
        mode_label = isequal(route.route_type, 0) ? "Tram" : "Bus"
        ref = text_value(route.route_short_name)
        from_name = text_value(stop_info[first(p.stops)].stop_name)
        to_name = text_value(stop_info[last(p.stops)].stop_name)

        seq = NamedTuple[]
        prev_id = nothing
        for stop_id in p.stops
            stop_id == prev_id && continue
            prev_id = stop_id
            stop = stop_info[stop_id]
            sref = stop_ref(stop)
            platform = has_osm ? closest_platform(stop, get(platforms, sref, Any[])) : nothing
            if !isnothing(platform)
                ptype = String(platform["type"])
                pid = Int64(platform["id"])
                push!(seq, (key="$ptype/$pid", name=text_value(stop.stop_name), ref=sref,
                    osm_type=ptype, osm_id=pid, is_new=false))
            else
                fallback_key = isempty(sref) ? "gtfs:$(stop.stop_id)" : "ref:$sref"
                push!(seq, (key=fallback_key, name=text_value(stop.stop_name), ref=sref,
                    osm_type="", osm_id=Int64(0), is_new=has_osm))
            end
        end

        m_idx = matches[idx]
        matched_osm_id = isnothing(m_idx) ? nothing : Int64(existing_all[m_idx]["id"])
        push!(gtfs_cols, (
            kind=:gtfs,
            index=idx,
            title="GTFS #$(lpad(idx, 2, '0'))",
            subtitle="$mode_label $ref · $from_name → $to_name",
            meta="$(p.trips) trips" * (isnothing(matched_osm_id) ? (has_osm ? " · new" : "") : " · ↔ OSM $matched_osm_id"),
            osm_id=nothing,
            stops=seq,
            pair_keys=nothing,
        ))
    end

    osm_cols = NamedTuple[]
    matched_by_osm = Dict{Int, Int}()
    for (g_idx, m_idx) in enumerate(matches)
        isnothing(m_idx) || (matched_by_osm[m_idx] = g_idx)
    end

    for (j, rel) in enumerate(existing_all)
        rel_id = Int64(rel["id"])
        rel_name = tag(rel, "name")
        rel_from = tag(rel, "from")
        rel_to = tag(rel, "to")
        subtitle = !isempty(rel_name) ? rel_name :
            (!isempty(rel_from) || !isempty(rel_to) ? "$rel_from → $rel_to" : "relation/$rel_id")

        seq = NamedTuple[]
        for (mtype, mref) in DelijnMatching.platform_sequence(get(rel, "members", Any[]))
            el = get(elements_by_id, (mtype, Int64(mref)), nothing)
            sname = isnothing(el) ? "$mtype/$mref" : (isempty(tag(el, "name")) ? "$mtype/$mref" : tag(el, "name"))
            sref = isnothing(el) ? "" : tag(el, "ref:De_Lijn")
            push!(seq, (key="$mtype/$mref", name=sname, ref=sref,
                osm_type=mtype, osm_id=Int64(mref), is_new=false))
        end

        g_idx = get(matched_by_osm, j, nothing)
        push!(osm_cols, (
            kind=:osm,
            index=j,
            title="OSM $rel_id",
            subtitle=subtitle,
            meta=isnothing(g_idx) ? "unmatched" : "↔ GTFS #$(lpad(g_idx, 2, '0'))",
            osm_id=rel_id,
            stops=seq,
            pair_keys=nothing,
        ))
    end

    # Pair matched GTFS and OSM columns together as units, then group units by direction.
    units = Vector{NamedTuple}[]
    for (i, gcol) in enumerate(gtfs_cols)
        m_idx = matches[i]
        if !isnothing(m_idx)
            ocol = osm_cols[m_idx]
            g_keys = Set(s.key for s in gcol.stops)
            o_keys = Set(s.key for s in ocol.stops)
            push!(units, [
                merge(gcol, (pair_keys=o_keys,)),
                merge(ocol, (pair_keys=g_keys,)),
            ])
        else
            push!(units, [gcol])
        end
    end
    for (j, ocol) in enumerate(osm_cols)
        haskey(matched_by_osm, j) && continue
        push!(units, [ocol])
    end

    groups = Vector{NamedTuple}[]
    group_reps = Vector{String}[]
    for unit in units
        unit_keys = String[s.key for s in first(unit).stops]
        best_g = 0
        best_overlap = 1
        for (g, rep) in enumerate(group_reps)
            ov = DelijnMatching.ordered_overlap(unit_keys, rep)
            if ov > best_overlap
                best_overlap = ov
                best_g = g
            end
        end
        if best_g > 0
            append!(groups[best_g], unit)
            if length(unit_keys) > length(group_reps[best_g])
                group_reps[best_g] = unit_keys
            end
        else
            push!(groups, copy(unit))
            push!(group_reps, unit_keys)
        end
    end

    return groups
end

function stop_sequence_html(routes, patterns, stops, elements=nothing)
    groups = stop_sequence_columns(routes, patterns, stops, elements)
    isempty(groups) && return ""
    return sprint() do io
        println(io, """
        <style>
        .delijn-stops { font-family: system-ui, -apple-system, sans-serif; font-size: 12px; }
        .delijn-stops-legend { display: flex; flex-wrap: wrap; gap: 10px; margin-bottom: 10px; font-size: 11px; opacity: 0.85; }
        .delijn-stops-swatch { display: inline-block; width: 10px; height: 10px; border-radius: 2px; vertical-align: middle; margin-right: 4px; }
        .delijn-stops-group { margin-bottom: 16px; }
        .delijn-stops-group-title { font-weight: 600; font-size: 13px; margin: 0 0 6px 0; }
        .delijn-stops-wrap { overflow-x: auto; border: 1px solid rgba(128,128,128,0.28); border-radius: 8px; }
        .delijn-stops-tbl { border-collapse: collapse; width: max-content; min-width: 100%; }
        .delijn-stops-tbl th, .delijn-stops-tbl td { border: 1px solid rgba(128,128,128,0.2); padding: 4px 8px; vertical-align: top; text-align: left; }
        .delijn-stops-tbl th.idx-col, .delijn-stops-tbl td.idx-col { width: 28px; text-align: right; opacity: 0.65; background: rgba(128,128,128,0.06); position: sticky; left: 0; }
        .delijn-stops-tbl th.col-gtfs { background: rgba(37, 99, 235, 0.10); min-width: 155px; max-width: 210px; }
        .delijn-stops-tbl th.col-osm { background: rgba(22, 163, 74, 0.10); min-width: 155px; max-width: 210px; }
        .delijn-stops-th-title { font-weight: 600; font-size: 12px; }
        .delijn-stops-th-sub { font-weight: 400; font-size: 11px; opacity: 0.85; margin-top: 2px; }
        .delijn-stops-th-meta { font-weight: 400; font-size: 10px; opacity: 0.7; margin-top: 2px; }
        .delijn-stop-name { font-size: 12px; line-height: 1.25; }
        .delijn-stop-ref { font-size: 10px; opacity: 0.65; }
        .delijn-stop-empty { text-align: center !important; opacity: 0.3; }
        .delijn-stop-new { background: rgba(217, 119, 6, 0.14); }
        .delijn-stop-added { border-left: 3px solid rgba(22, 163, 74, 0.85) !important; background: rgba(22, 163, 74, 0.08); }
        .delijn-stop-removed { border-left: 3px solid rgba(220, 38, 38, 0.85) !important; background: rgba(220, 38, 38, 0.08); }
        .delijn-stop-tag { display: inline-block; font-size: 9px; padding: 0 4px; border-radius: 3px; background: rgba(217, 119, 6, 0.25); margin-left: 4px; }
        </style>
        <div class="delijn-stops">
        <div class="delijn-stops-legend">
          <span><span class="delijn-stops-swatch" style="background:rgba(37,99,235,0.25)"></span>GTFS variant</span>
          <span><span class="delijn-stops-swatch" style="background:rgba(22,163,74,0.25)"></span>OSM relation</span>
          <span><span class="delijn-stops-swatch" style="background:rgba(217,119,6,0.35)"></span>New stop (not in OSM)</span>
          <span><span class="delijn-stops-swatch" style="background:rgba(22,163,74,0.65)"></span>In GTFS, missing in matched OSM</span>
          <span><span class="delijn-stops-swatch" style="background:rgba(220,38,38,0.65)"></span>In OSM, missing in matched GTFS</span>
        </div>
        """)

        for (g_idx, cols) in enumerate(groups)
            aligned = align_stop_columns(cols)
            nrows, ncols = size(aligned.grid)
            dir_label = length(groups) == 1 ? "Stop sequences" : "Direction $g_idx ($(first(cols).subtitle))"
            println(io, """<div class="delijn-stops-group">""")
            println(io, """<div class="delijn-stops-group-title">$(xml_escape(dir_label))</div>""")
            println(io, """<div class="delijn-stops-wrap"><table class="delijn-stops-tbl"><thead><tr><th class="idx-col">#</th>""")
            for col in cols
                cls = col.kind == :gtfs ? "col-gtfs" : "col-osm"
                title_html = isnothing(col.osm_id) ? xml_escape(col.title) :
                    """<a href="https://www.openstreetmap.org/relation/$(col.osm_id)" target="_blank" rel="noopener">$(xml_escape(col.title))</a>"""
                println(io, """<th class="$cls"><div class="delijn-stops-th-title">$title_html</div><div class="delijn-stops-th-sub">$(xml_escape(col.subtitle))</div><div class="delijn-stops-th-meta">$(xml_escape(col.meta)) · $(length(col.stops)) stops</div></th>""")
            end
            println(io, "</tr></thead><tbody>")
            for r in 1:nrows
                println(io, """<tr><td class="idx-col">$r</td>""")
                for c in 1:ncols
                    item = aligned.grid[r, c]
                    col = cols[c]
                    if isnothing(item)
                        println(io, """<td class="delijn-stop-empty">—</td>""")
                    else
                        classes = String[]
                        if item.is_new
                            push!(classes, "delijn-stop-new")
                        elseif !isnothing(col.pair_keys) && !(item.key in col.pair_keys)
                            push!(classes, col.kind == :gtfs ? "delijn-stop-added" : "delijn-stop-removed")
                        end
                        cls_attr = isempty(classes) ? "" : " class=\"$(join(classes, ' '))\""
                        badge = item.is_new ? """<span class="delijn-stop-tag">new</span>""" : ""
                        ref_html = isempty(item.ref) ? "" : """<div class="delijn-stop-ref">ref: $(xml_escape(item.ref))</div>"""
                        name_html = xml_escape(item.name)
                        if !isempty(item.osm_type) && item.osm_id > 0
                            name_html = """<a href="https://www.openstreetmap.org/$(item.osm_type)/$(item.osm_id)" target="_blank" rel="noopener">$name_html</a>"""
                        end
                        println(io, """<td$cls_attr><div class="delijn-stop-name">$name_html$badge</div>$ref_html</td>""")
                    end
                end
                println(io, "</tr>")
            end
            println(io, "</tbody></table></div></div>")
        end
        println(io, "</div>")
    end
end
