module DelijnMatching

export match_routes

function platform_sequence(members)
    refs = Tuple{String,Int}[]
    for member in members
        role = get(member, "role", "")
        role in ("platform", "platform_entry_only", "platform_exit_only") || continue
        ref = get(member, "ref", nothing)
        ref isa Integer && ref != 0 || continue
        push!(refs, (member["type"], ref))
    end
    return refs
end

function ordered_overlap(left, right)
    lengths = zeros(Int, length(right) + 1)
    for left_ref in left
        diagonal = 0
        for (j, right_ref) in enumerate(right)
            previous = lengths[j + 1]
            lengths[j + 1] = left_ref == right_ref ? diagonal + 1 : max(lengths[j], previous)
            diagonal = previous
        end
    end
    return last(lengths)
end

function unique_best(scores)
    best, winner = nothing, nothing
    for (index, score) in enumerate(scores)
        isnothing(score) && continue
        if isnothing(best) || score > best
            best, winner = score, index
        elseif score == best
            winner = nothing
        end
    end
    return winner
end

function assign_mutual_matches!(matches, scores)
    best_patterns = map(unique_best, eachcol(scores))
    for (i, row) in enumerate(eachrow(scores))
        j = unique_best(row)
        if !isnothing(j) && best_patterns[j] == i
            matches[i] = j
        end
    end
    return matches
end

"""Return the OSM relation index for each matched GTFS variant, or `nothing`.

An exact shape ID takes precedence. Otherwise a match requires strong ordered
platform overlap. Each match must be the unique best choice in both directions.
"""
function match_routes(patterns, platform_members, relations)
    variants = collect(patterns)
    length(variants) == length(platform_members) ||
        throw(ArgumentError("Expected a platform member list for each GTFS variant"))

    tags = map(relation -> get(relation, "tags", Dict{String,String}()), relations)
    gtfs_refs = map(platform_sequence, platform_members)
    osm_refs = map(relation -> platform_sequence(get(relation, "members", [])), relations)

    # Keep one column per OSM relation ID even if the caller received duplicates.
    seen = Set{Int}()
    unique_relations = map(relations) do relation
        id = get(relation, "id", nothing)
        isnothing(id) && return true
        id in seen && return false
        push!(seen, id)
        return true
    end

    osm_route_ids = map(tag -> get(tag, "gtfs:route_id", ""), tags)
    osm_shape_ids = map(tag -> get(tag, "gtfs:shape_id", ""), tags)
    route_compatible(i, j) = isempty(osm_route_ids[j]) || isequal(osm_route_ids[j], variants[i].route_id)

    exact_scores = map(CartesianIndices((length(variants), length(relations)))) do index
        i, j = Tuple(index)
        if unique_relations[j] && route_compatible(i, j) && !isempty(osm_shape_ids[j]) &&
           isequal(osm_shape_ids[j], variants[i].shape_id)
            return isempty(osm_route_ids[j]) ? 0 : 1
        end
        return nothing
    end
    matches = fill!(Vector{Union{Nothing,Int}}(undef, length(variants)), nothing)
    assign_mutual_matches!(matches, exact_scores)

    # Preserve ambiguous exact IDs for review instead of assigning them by overlap.
    has_exact_variant = map(row -> any(!isnothing, row), eachrow(exact_scores))
    has_exact_relation = map(column -> any(!isnothing, column), eachcol(exact_scores))
    overlap_scores = map(CartesianIndices(size(exact_scores))) do index
        i, j = Tuple(index)
        if !unique_relations[j] || has_exact_variant[i] || has_exact_relation[j] || !route_compatible(i, j)
            return nothing
        end

        left, right = gtfs_refs[i], osm_refs[j]
        shared = ordered_overlap(left, right)
        longest = max(length(left), length(right))
        exact = shared == length(left) == length(right)
        (shared >= 2 && exact) || (shared >= 3 && 5 * shared >= 4 * longest) || return nothing
        return (shared // longest, !isempty(osm_route_ids[j]))
    end
    return assign_mutual_matches!(matches, overlap_scores)
end

end
