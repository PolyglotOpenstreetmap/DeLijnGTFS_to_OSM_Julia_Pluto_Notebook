module DelijnSchedules

using DataFrames
using Dates
using Parquet2

export variant_schedules, schedule_html

const DAY_NAMES = ("Mo", "Tu", "We", "Th", "Fr", "Sa", "Su")

text_value(value) = ismissing(value) || isnothing(value) ? "" : strip(string(value))

function xml_escape(value)
    return replace(string(value), '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;", '\'' => "&apos;")
end

function gtfs_table_optional(directory, table, columns...)
    path = joinpath(directory, "$table.parquet")
    isfile(path) || return nothing
    dataset = Parquet2.Dataset(path)
    available = Set(Symbol.(DataFrames.Tables.columnnames(dataset)))
    all(col -> col in available, columns) || return nothing
    values = map(column -> Parquet2.load(dataset, string(column)), columns)
    return DataFrame(NamedTuple{columns}(values); copycols=false)
end

function parse_gtfs_date(value)
    value isa Date && return value
    value isa DateTime && return Date(value)
    (ismissing(value) || isnothing(value)) && return nothing
    s = strip(string(value))
    if length(s) == 8 && all(isdigit, s)
        return Date(parse(Int, s[1:4]), parse(Int, s[5:6]), parse(Int, s[7:8]))
    end
    return tryparse(Date, first(s, min(length(s), 10)))
end

function time_integer_divisor(values)
    max_val = Int64(0)
    for v in values
        (ismissing(v) || isnothing(v)) && continue
        v isa Integer || return Int64(60)
        val = Int64(v)
        val > max_val && (max_val = val)
    end
    max_val > 200_000_000_000 && return Int64(60_000_000_000) # nanoseconds
    max_val > 200_000_000 && return Int64(60_000_000)         # microseconds
    max_val > 200_000 && return Int64(60_000)                 # milliseconds
    return Int64(60)                                          # seconds
end

function parse_gtfs_minutes(value, int_divisor::Int64=Int64(60))
    (ismissing(value) || isnothing(value)) && return nothing
    if value isa Dates.Time
        return Dates.hour(value) * 60 + Dates.minute(value)
    elseif value isa Dates.Period
        return div(Dates.value(Dates.Second(value)), 60)
    elseif value isa Integer
        return Int(div(Int64(value), int_divisor))
    end
    m = match(r"^(\d+):(\d{2})(?::(\d{2}(?:\.\d+)?))?$", strip(string(value)))
    isnothing(m) && return nothing
    return parse(Int, m.captures[1]) * 60 + parse(Int, m.captures[2])
end

function first_departure_minutes(times, int_divisor::Int64=Int64(60))
    for t in times
        mins = parse_gtfs_minutes(t, int_divisor)
        isnothing(mins) || return mins
    end
    return nothing
end

function is_truthy_flag(value)
    ismissing(value) && return false
    value === true && return true
    value isa Integer && return value != 0
    return strip(string(value)) in ("1", "true", "TRUE")
end

function load_service_dates(directory, service_ids)
    wanted = Set(string.(service_ids))
    dates_by_service = Dict{String, Set{Date}}()

    has_calendar = isfile(joinpath(directory, "calendar.parquet"))
    has_calendar_dates = isfile(joinpath(directory, "calendar_dates.parquet"))

    calendar = gtfs_table_optional(directory, "calendar",
        :service_id, :monday, :tuesday, :wednesday, :thursday, :friday, :saturday, :sunday,
        :start_date, :end_date)
    if !isnothing(calendar)
        for row in eachrow(calendar)
            sid = text_value(row.service_id)
            sid in wanted || continue
            start_d = parse_gtfs_date(row.start_date)
            end_d = parse_gtfs_date(row.end_date)
            (isnothing(start_d) || isnothing(end_d) || end_d < start_d) && continue
            flags = (
                is_truthy_flag(row.monday),
                is_truthy_flag(row.tuesday),
                is_truthy_flag(row.wednesday),
                is_truthy_flag(row.thursday),
                is_truthy_flag(row.friday),
                is_truthy_flag(row.saturday),
                is_truthy_flag(row.sunday),
            )
            any(flags) || continue
            dates = get!(dates_by_service, sid, Set{Date}())
            for d in start_d:Day(1):end_d
                flags[dayofweek(d)] && push!(dates, d)
            end
        end
    end

    calendar_dates = gtfs_table_optional(directory, "calendar_dates", :service_id, :date, :exception_type)
    if !isnothing(calendar_dates)
        for row in eachrow(calendar_dates)
            sid = text_value(row.service_id)
            sid in wanted || continue
            d = parse_gtfs_date(row.date)
            isnothing(d) && continue
            exc = row.exception_type
            ismissing(exc) && continue
            exc_val = exc isa Integer ? exc : tryparse(Int, strip(string(exc)))
            if exc_val == 1
                push!(get!(dates_by_service, sid, Set{Date}()), d)
            elseif exc_val == 2
                haskey(dates_by_service, sid) && delete!(dates_by_service[sid], d)
            end
        end
    end

    return (dates=dates_by_service, has_calendar=has_calendar, has_calendar_dates=has_calendar_dates)
end

function format_hhmm(minute::Int)
    h = div(minute, 60)
    m = mod(minute, 60)
    return "$(lpad(h, 2, '0')):$(lpad(m, 2, '0'))"
end

function day_windows(sorted_minutes::Vector{Int}; gap_minutes::Int=180)
    isempty(sorted_minutes) && return ""
    clusters = Tuple{Int, Int}[]
    cluster_start = first(sorted_minutes)
    prev = cluster_start
    for m in Iterators.drop(sorted_minutes, 1)
        if m - prev > gap_minutes
            push!(clusters, (cluster_start, prev))
            cluster_start = m
        end
        prev = m
    end
    push!(clusters, (cluster_start, prev))

    # Merge late-evening + early-morning clusters into an overnight window (e.g. 22:00-06:00).
    if length(clusters) >= 2
        first_start, first_end = first(clusters)
        last_start, last_end = last(clusters)
        if first_start < 360 && last_end >= 1260 && (1440 - last_end) + first_start <= gap_minutes
            clusters = vcat(clusters[2:end-1], [(last_start, first_end)])
        end
    end

    return join(map(clusters) do (s, e)
        s == e ? format_hhmm(s) : "$(format_hhmm(s))-$(format_hhmm(e))"
    end, ", ")
end

function format_day_list(days::Vector{Int})
    isempty(days) && return ""
    sorted = sort(unique(days))
    parts = String[]
    run_start = first(sorted)
    prev = run_start
    for d in Iterators.drop(sorted, 1)
        if d != prev + 1
            push!(parts, run_start == prev ? DAY_NAMES[run_start] :
                prev == run_start + 1 ? "$(DAY_NAMES[run_start]),$(DAY_NAMES[prev])" :
                "$(DAY_NAMES[run_start])-$(DAY_NAMES[prev])")
            run_start = d
        end
        prev = d
    end
    push!(parts, run_start == prev ? DAY_NAMES[run_start] :
        prev == run_start + 1 ? "$(DAY_NAMES[run_start]),$(DAY_NAMES[prev])" :
        "$(DAY_NAMES[run_start])-$(DAY_NAMES[prev])")
    return join(parts, ",")
end

function format_opening_hours(minutes_by_day::Vector{Set{Int}})
    windows = [isempty(minutes_by_day[d]) ? "" : day_windows(sort!(collect(minutes_by_day[d]))) for d in 1:7]
    groups = Pair{String, Vector{Int}}[]
    seen = Dict{String, Int}()
    for d in 1:7
        w = windows[d]
        isempty(w) && continue
        if haskey(seen, w)
            push!(groups[seen[w]].second, d)
        else
            push!(groups, w => Int[d])
            seen[w] = length(groups)
        end
    end
    isempty(groups) && return ""
    return join(["$(format_day_list(days)) $w" for (w, days) in groups], "; ")
end

function schedule_classification(active_weekdays::Set{Int}, active_dates_set::Set{Date}, feed_weekday_counts::Vector{Int})
    active_dates = length(active_dates_set)
    isempty(active_weekdays) && return (category=:unknown, coverage_label="", exact_dates=Date[])

    expected = sum(feed_weekday_counts[wd] for wd in active_weekdays)
    ratio = expected > 0 ? active_dates / expected : 1.0
    exact_dates = active_dates <= 6 ? sort!(collect(active_dates_set)) : Date[]

    if active_dates <= 2 || (expected >= 4 && ratio < 0.25)
        wd_str = format_day_list(sort!(collect(active_weekdays)))
        return (category=:uncommon, coverage_label="$active_dates/$expected $wd_str", exact_dates=exact_dates)
    elseif length(active_weekdays) == 1
        wd_str = DAY_NAMES[only(active_weekdays)]
        return (category=:single_day_weekly, coverage_label="$wd_str ($active_dates/$expected)", exact_dates=exact_dates)
    else
        return (category=:regular, coverage_label="", exact_dates=exact_dates)
    end
end

function schedule_notes(active_weekdays::Set{Int}, minutes_by_day::Vector{Set{Int}}, all_raw_minutes::Set{Int}, classification)
    notes = String[]
    if isempty(active_weekdays)
        if !isempty(all_raw_minutes)
            push!(notes, "Times found ($(day_windows(sort!(collect(all_raw_minutes))))), no calendar dates")
        else
            push!(notes, "No calendar dates or departure times in feed")
        end
        return notes
    end

    if classification.category == :uncommon
        dates_str = join(Dates.format.(classification.exact_dates, "yyyy-mm-dd"), ", ")
        suffix = isempty(dates_str) ? "" : ": $dates_str"
        push!(notes, "Uncommon / event ($(classification.coverage_label)$suffix)")
    elseif classification.category == :single_day_weekly
        push!(notes, "Single weekday ($(classification.coverage_label))")
    elseif active_weekdays == Set(1:5)
        push!(notes, "Weekdays only (Mo-Fr)")
    elseif active_weekdays == Set(6:7)
        push!(notes, "Weekend only")
    elseif !(7 in active_weekdays) && length(active_weekdays) >= 5
        push!(notes, "Never on Sunday")
    elseif length(active_weekdays) <= 3
        push!(notes, "Only $(format_day_list(sort!(collect(active_weekdays))))")
    end

    all_minutes = Int[]
    for d in 1:7
        append!(all_minutes, minutes_by_day[d])
    end
    if !isempty(all_minutes)
        if all(m -> m >= 1320 || m < 360, all_minutes)
            push!(notes, "Night only (22:00–06:00)")
        elseif all(m -> m >= 360 && m < 1320, all_minutes)
            # daytime only — no extra badge needed
        elseif any(m -> m >= 1320 || m < 300, all_minutes)
            push!(notes, "Includes late/night trips")
        end
    end
    return notes
end

function variant_schedules(directory, routes, patterns, stops)
    route_ids = Set(routes.route_id)
    trips = gtfs_table_optional(directory, "trips", :trip_id, :route_id, :service_id)
    has_service_id = !isnothing(trips)
    if isnothing(trips)
        trips = gtfs_table_optional(directory, "trips", :trip_id, :route_id)
        isnothing(trips) && return (variants=NamedTuple[], diagnostic="trips.parquet not found in $directory.")
    end
    trips = filter(row -> row.route_id in route_ids, trips)
    isempty(trips) && return (variants=NamedTuple[], diagnostic="No trips found for this line.")

    trip_ids = Set(trips.trip_id)
    time_col = :departure_time
    times = gtfs_table_optional(directory, "stop_times", :trip_id, :stop_id, :stop_sequence, :departure_time)
    if isnothing(times)
        time_col = :arrival_time
        times = gtfs_table_optional(directory, "stop_times", :trip_id, :stop_id, :stop_sequence, :arrival_time)
    end
    has_times = !isnothing(times)
    if isnothing(times)
        return (variants=NamedTuple[], diagnostic="stop_times.parquet does not contain departure_time or arrival_time.")
    end
    times = filter(row -> row.trip_id in trip_ids, times)
    sort!(times, [:trip_id, :stop_sequence])

    int_divisor = time_integer_divisor(times[!, time_col])
    trip_meta = combine(groupby(times, :trip_id),
        :stop_id => (ids -> Ref(collect(ids))) => :stops,
        time_col => (ts -> first_departure_minutes(ts, int_divisor)) => :dep_min)
    joined = innerjoin(trips, trip_meta; on=:trip_id)

    pattern_index = Dict{Tuple{Any, Vector}, Int}()
    for (idx, p) in enumerate(eachrow(patterns))
        pattern_index[(p.route_id, collect(p.stops))] = idx
    end

    cal = has_service_id ? load_service_dates(directory, unique(text_value.(joined.service_id))) :
        (dates=Dict{String, Set{Date}}(), has_calendar=false, has_calendar_dates=false)
    dates_by_service = cal.dates

    all_feed_dates = Set{Date}()
    for dates in values(dates_by_service)
        union!(all_feed_dates, dates)
    end
    feed_weekday_counts = zeros(Int, 7)
    for d in all_feed_dates
        feed_weekday_counts[dayofweek(d)] += 1
    end

    n = nrow(patterns)
    hour_date_counts = [[Dict{Date, Int}() for _ in 1:24] for _ in 1:n, _ in 1:7]
    minutes_by_day = [[Set{Int}() for _ in 1:7] for _ in 1:n]
    raw_minutes = [Set{Int}() for _ in 1:n]
    variant_dates = [Set{Date}() for _ in 1:n]
    variant_trip_defs = zeros(Int, n)

    for row in eachrow(joined)
        idx = get(pattern_index, (row.route_id, row.stops), 0)
        idx == 0 && continue
        variant_trip_defs[idx] += 1
        dep_min = row.dep_min
        isnothing(dep_min) && continue
        day_offset = div(dep_min, 1440)
        mod_min = mod(dep_min, 1440)
        push!(raw_minutes[idx], mod_min)
        has_service_id || continue
        dates = get(dates_by_service, text_value(row.service_id), nothing)
        isnothing(dates) && continue
        hour = div(mod_min, 60) + 1
        for d in dates
            actual_date = d + Day(day_offset)
            wd = dayofweek(actual_date)
            push!(variant_dates[idx], actual_date)
            push!(minutes_by_day[idx][wd], mod_min)
            counts = hour_date_counts[idx, wd][hour]
            counts[actual_date] = get(counts, actual_date, 0) + 1
        end
    end

    route_info = Dict(route.route_id => route for route in eachrow(routes))
    stop_names = Dict(stop.stop_id => text_value(stop.stop_name) for stop in eachrow(stops))

    results = NamedTuple[]
    for (idx, p) in enumerate(eachrow(patterns))
        route = route_info[p.route_id]
        mode = isequal(route.route_type, 0) ? "Tram" : "Bus"
        ref = text_value(route.route_short_name)
        from_name = get(stop_names, first(p.stops), "")
        to_name = get(stop_names, last(p.stops), "")
        label = "$mode $ref $from_name → $to_name"

        grid_avg = zeros(Float64, 7, 24)
        grid_days = zeros(Int, 7, 24)
        active_weekdays = Set{Int}()
        for wd in 1:7
            for h in 1:24
                counts = hour_date_counts[idx, wd][h]
                if !isempty(counts)
                    push!(active_weekdays, wd)
                    grid_days[wd, h] = length(counts)
                    grid_avg[wd, h] = sum(values(counts)) / length(counts)
                end
            end
        end

        oh = format_opening_hours(minutes_by_day[idx])
        classification = schedule_classification(active_weekdays, variant_dates[idx], feed_weekday_counts)
        notes = schedule_notes(active_weekdays, minutes_by_day[idx], raw_minutes[idx], classification)
        push!(results, (
            index=idx,
            label=label,
            shape_id=p.shape_id,
            trips=variant_trip_defs[idx],
            active_dates=length(variant_dates[idx]),
            category=classification.category,
            exact_dates=classification.exact_dates,
            opening_hours=oh,
            notes=notes,
            grid_avg=grid_avg,
            grid_days=grid_days,
        ))
    end

    diagnostic = if !has_service_id
        "trips.parquet has no service_id column, so weekdays cannot be resolved."
    elseif !cal.has_calendar && !cal.has_calendar_dates
        "Neither calendar.parquet nor calendar_dates.parquet was found in $directory."
    elseif isempty(all_feed_dates)
        "No active calendar dates matched the service_ids for this line."
    else
        ""
    end
    return (variants=results, diagnostic=diagnostic)
end

function cell_color(avg::Float64, max_avg::Float64)
    avg <= 0 && return "transparent"
    intensity = max_avg > 0 ? clamp(avg / max_avg, 0.15, 1.0) : 0.5
    alpha = round(0.2 + 0.75 * intensity; digits=2)
    return "rgba(37, 99, 235, $alpha)"
end

function schedule_html(schedule_data)
    variants = schedule_data.variants
    diagnostic = schedule_data.diagnostic
    isempty(variants) && isempty(diagnostic) && return ""
    return sprint() do io
        println(io, """
        <style>
        .delijn-sched { font-family: system-ui, -apple-system, sans-serif; font-size: 13px; }
        .delijn-sched-warn { border: 1px solid rgba(217,119,6,0.45); background: rgba(217,119,6,0.12); border-radius: 6px; padding: 8px 10px; margin-bottom: 10px; font-size: 12px; }
        .delijn-sched-card { border: 1px solid rgba(128,128,128,0.28); border-radius: 8px; padding: 10px 12px; margin-bottom: 12px; }
        .delijn-sched-head { display: flex; flex-wrap: wrap; align-items: baseline; gap: 8px; margin-bottom: 6px; }
        .delijn-sched-title { font-weight: 600; font-size: 14px; }
        .delijn-sched-meta { opacity: 0.75; font-size: 12px; }
        .delijn-sched-oh { margin: 4px 0 8px 0; display: flex; flex-wrap: wrap; align-items: center; gap: 6px; }
        .delijn-sched-oh code { background: rgba(128,128,128,0.14); padding: 2px 6px; border-radius: 4px; font-size: 12px; }
        .delijn-sched-badge { background: rgba(217,119,6,0.18); color: inherit; border: 1px solid rgba(217,119,6,0.45); border-radius: 999px; padding: 1px 8px; font-size: 11px; }
        .delijn-sched-badge-uncommon { background: rgba(220,38,38,0.16); border-color: rgba(220,38,38,0.5); }
        .delijn-sched-badge-weekly { background: rgba(124,58,237,0.16); border-color: rgba(124,58,237,0.5); }
        .delijn-sched-card-uncommon { border-color: rgba(220,38,38,0.4); opacity: 0.82; }
        .delijn-sched-grid { border-collapse: collapse; width: 100%; max-width: 680px; table-layout: fixed; }
        .delijn-sched-grid th, .delijn-sched-grid td { border: 1px solid rgba(128,128,128,0.2); text-align: center; height: 20px; padding: 0; font-size: 10px; }
        .delijn-sched-grid th { font-weight: 500; opacity: 0.8; background: rgba(128,128,128,0.06); }
        .delijn-sched-grid .day-col { width: 28px; font-weight: 600; }
        .delijn-sched-grid .night-edge { border-left: 2px solid rgba(128,128,128,0.55); }
        </style>
        <div class="delijn-sched">
        """)
        if !isempty(diagnostic)
            println(io, """<div class="delijn-sched-warn">$(xml_escape(diagnostic))</div>""")
        end
        for s in variants
            max_avg = maximum(s.grid_avg; init=0.0)
            card_cls = s.category == :uncommon ? "delijn-sched-card delijn-sched-card-uncommon" : "delijn-sched-card"
            println(io, """<div class="$card_cls">""")
            date_word = s.active_dates == 1 ? "date" : "dates"
            println(io, """<div class="delijn-sched-head"><span class="delijn-sched-title">#$(lpad(s.index, 2, '0')) · $(xml_escape(s.label))</span><span class="delijn-sched-meta">$(s.trips) trips · $(s.active_dates) $date_word</span></div>""")
            print(io, """<div class="delijn-sched-oh"><span><strong>opening_hours</strong>:</span> <code>$(xml_escape(isempty(s.opening_hours) ? "unknown" : s.opening_hours))</code>""")
            for note in s.notes
                bcls = startswith(note, "Uncommon") ? "delijn-sched-badge delijn-sched-badge-uncommon" :
                    startswith(note, "Single weekday") ? "delijn-sched-badge delijn-sched-badge-weekly" :
                    "delijn-sched-badge"
                print(io, """ <span class="$bcls">$(xml_escape(note))</span>""")
            end
            println(io, "</div>")
            println(io, """<table class="delijn-sched-grid"><thead><tr><th class="day-col"></th>""")
            for h in 0:23
                cls = (h == 6 || h == 22) ? " class=\"night-edge\"" : ""
                println(io, """<th$cls>$(lpad(h, 2, '0'))</th>""")
            end
            println(io, "</tr></thead><tbody>")
            for wd in 1:7
                println(io, """<tr><th class="day-col">$(DAY_NAMES[wd])</th>""")
                for h in 1:24
                    avg = s.grid_avg[wd, h]
                    days = s.grid_days[wd, h]
                    bg = cell_color(avg, max_avg)
                    cls = (h == 7 || h == 23) ? " class=\"night-edge\"" : ""
                    h_str = lpad(h - 1, 2, '0')
                    tip = days == 0 ? "$(DAY_NAMES[wd]) $(h_str):00 — no trips" :
                        "$(DAY_NAMES[wd]) $(h_str):00 — avg $(round(avg; digits=1)) trips/day ($days dates)"
                    txt = avg >= 1 ? string(round(Int, avg)) : (avg > 0 ? "·" : "")
                    println(io, """<td$cls style="background:$bg" title="$(xml_escape(tip))">$txt</td>""")
                end
                println(io, "</tr>")
            end
            println(io, "</tbody></table></div>")
        end
        println(io, "</div>")
    end
end

end
