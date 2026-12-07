import EzXML

const OVERPASS_MEMBER_TYPES = ("node", "way", "relation")
const OVERPASS_ELEMENT_TYPES = (OVERPASS_MEMBER_TYPES..., "area")

function parse_overpass_response(body::AbstractString)
    isvalid(body) || error("Overpass returned data that is not valid UTF-8.")
    payload = lstrip(c -> isspace(c) || c == '\ufeff', body)
    isempty(payload) && error("Overpass returned an empty response.")
    if startswith(payload, '{')
        return parse_overpass_json(payload)
    elseif startswith(payload, '<')
        return parse_overpass_xml(payload)
    end
    error("Expected OSM JSON or XML from Overpass. Received: $(first(payload, 200))")
end

function parse_overpass_json(payload)
    data = try
        JSON.parse(payload)
    catch err
        err isa InterruptException && rethrow()
        error("Overpass returned malformed JSON: $(sprint(showerror, err))")
    end
    for key in ("remark", "error")
        haskey(data, key) && error("Overpass: $(data[key])")
    end
    elements = get(data, "elements", nothing)
    elements isa AbstractVector || error("Overpass JSON is missing an elements array.")
    all(valid_overpass_json_element, elements) || error("Overpass JSON contains an invalid OSM element.")
    for element in elements
        element["type"] == "way" && get!(element, "nodes", Int64[])
        element["type"] == "relation" && get!(element, "members", Dict{String,Any}[])
    end
    meta = get(data, "osm3s", Dict{String,Any}())
    meta isa AbstractDict || error("Overpass JSON contains invalid osm3s metadata.")
    timestamp = get(meta, "timestamp_osm_base", "")
    timestamp isa AbstractString || error("Overpass JSON contains an invalid OSM timestamp.")
    return (elements=elements, timestamp=String(timestamp))
end

overpass_integer(value) = value isa Integer && !(value isa Bool)

function valid_overpass_json_element(element)
    element isa AbstractDict && get(element, "type", nothing) in OVERPASS_ELEMENT_TYPES &&
        overpass_integer(get(element, "id", nothing)) || return false
    tags = get(element, "tags", Dict{String,String}())
    tags isa AbstractDict && all(tag -> tag isa AbstractString, values(tags)) || return false
    if haskey(element, "members")
        members = element["members"]
        members isa AbstractVector && all(members) do member
            member isa AbstractDict && get(member, "type", nothing) in OVERPASS_MEMBER_TYPES &&
                overpass_integer(get(member, "ref", nothing)) && get(member, "role", nothing) isa AbstractString
        end || return false
    end
    return true
end

function overpass_xml_attribute(node, key)
    haskey(node, key) || error("Overpass XML <$(node.name)> is missing the '$key' attribute.")
    return node[key]
end

function overpass_xml_number(::Type{T}, node, key) where {T}
    value = tryparse(T, overpass_xml_attribute(node, key))
    !isnothing(value) && isfinite(value) || error("Overpass XML <$(node.name)> has an invalid '$key' attribute.")
    return value
end

function overpass_xml_coordinates(node)
    return Dict(key => overpass_xml_number(Float64, node, key) for key in ("lat", "lon"))
end

function overpass_xml_record(node, name)
    element = Dict{String,Any}("type" => name, "id" => overpass_xml_number(Int64, node, "id"))
    name == "way" && (element["nodes"] = Int64[])
    name == "relation" && (element["members"] = Dict{String,Any}[])
    for key in ("version", "changeset", "uid")
        haskey(node, key) && (element[key] = overpass_xml_number(Int64, node, key))
    end
    for key in ("timestamp", "user", "action")
        haskey(node, key) && (element[key] = node[key])
    end
    if haskey(node, "visible")
        visible = tryparse(Bool, node["visible"])
        isnothing(visible) && error("Overpass XML <$(node.name)> has an invalid 'visible' attribute.")
        element["visible"] = visible
    end
    if haskey(node, "lat") || haskey(node, "lon")
        merge!(element, overpass_xml_coordinates(node))
    end
    return element
end

function read_overpass_xml_child!(element, child, name)
    if name == "tag"
        tags = get!(() -> Dict{String,String}(), element, "tags")
        tags[overpass_xml_attribute(child, "k")] = overpass_xml_attribute(child, "v")
    elseif name == "nd"
        push!(element["nodes"], overpass_xml_number(Int64, child, "ref"))
    elseif name == "member"
        type = overpass_xml_attribute(child, "type")
        type in OVERPASS_MEMBER_TYPES || error("Overpass XML has an invalid relation member type '$type'.")
        member = Dict{String,Any}("type" => type, "ref" => overpass_xml_number(Int64, child, "ref"),
            "role" => haskey(child, "role") ? child["role"] : "")
        push!(element["members"], member)
    elseif name == "center"
        element["center"] = overpass_xml_coordinates(child)
    end
    return nothing
end

function overpass_xml_element(node)
    element = overpass_xml_record(node, node.name)
    for child in EzXML.eachelement(node)
        read_overpass_xml_child!(element, child, child.name)
    end
    return element
end

function parse_overpass_xml(payload)
    if occursin(r"^(?:<\?xml\s+[^?]*\?>\s*)?<(?:!doctype\s+html\b|html\b)"i, payload)
        reason = match(r"<strong\b[^>]*>\s*error\s*</strong>\s*:\s*([^<]+)"i, payload)
        detail = isnothing(reason) ? "" : " " * first(strip(reason.captures[1]), 200)
        error("Overpass returned an HTML page instead of OSM data.$detail")
    end
    occursin(r"<!doctype"i, payload) && error("Overpass XML contains a prohibited document type declaration.")
    document = try
        EzXML.parsexml(payload)
    catch err
        err isa InterruptException && rethrow()
        error("Overpass returned malformed XML: $(sprint(showerror, err))")
    end
    root = EzXML.root(document)
    root.name in ("remark", "error") && error("Overpass: $(strip(root.content))")
    root.name == "osm" || error("Expected an OSM XML document from Overpass. Received <$(root.name)>.")

    elements = Dict{String,Any}[]
    timestamp = ""
    for child in EzXML.eachelement(root)
        if child.name == "meta"
            haskey(child, "osm_base") && (timestamp = child["osm_base"])
        elseif child.name in ("remark", "error")
            error("Overpass: $(strip(child.content))")
        elseif child.name in OVERPASS_ELEMENT_TYPES
            push!(elements, overpass_xml_element(child))
        elseif !(child.name in ("note", "bounds"))
            error("Overpass XML contains an unexpected <$(child.name)> element.")
        end
    end
    return (elements=elements, timestamp=timestamp)
end

function scan_local_osm(visit, path)
    timestamp = ""
    saw_root = false
    open(EzXML.StreamReader, path) do reader
        current = nothing
        for kind in reader
            kind == EzXML.READER_DOCUMENT_TYPE && error("The local OSM file contains a document type declaration.")
            kind == EzXML.READER_ELEMENT || continue
            depth = EzXML.nodedepth(reader)
            depth <= 2 || continue
            name = EzXML.nodename(reader)
            if depth == 0
                name == "osm" || error("Expected an OSM XML document in $path.")
                saw_root = true
            elseif depth == 1
                isnothing(current) || visit(current)
                current = nothing
                if name == "meta"
                    haskey(reader, "osm_base") && (timestamp = reader["osm_base"])
                elseif name in ("remark", "error")
                    error("The local OSM file contains an Overpass $name. Check the original response.")
                elseif name in OVERPASS_ELEMENT_TYPES
                    current = overpass_xml_record(reader, name)
                end
            elseif !isnothing(current)
                read_overpass_xml_child!(current, reader, name)
            end
        end
        isnothing(current) || visit(current)
    end
    saw_root || error("The local OSM file has no <osm> element.")
    return timestamp
end
