--[[
What Share by email sends, worked out without KOReader: the elements of
the note or of a selection, the Excalidraw document made of them, the size
and scale of the picture, and the attachment names.

The document has the shape of the hub's clips (server/internal/note/
clip.go): the elements in drawing order, a white background and the
pictures with their bytes in the files map. It has no kobodraw block, no
view and no page pattern, so it opens on excalidraw.com as a drawing of
its own and nothing takes it for a note of the tablet or the hub.
References to elements left out (bound elements, arrow bindings, a text's
shape) are dropped from copies; the note's own elements are not touched.
]]

local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local ImageFiles = require("kobodraw.image_files")
local Ink = require("kobodraw.ink")
local codec = require("kobodraw.jsoncodec")

local ceil, max, min, sqrt = math.ceil, math.max, math.min, math.sqrt

local Share = {}

-- Space around the drawing in the picture, in canvas units (the hub's
-- clips use the same).
Share.MARGIN = 20
-- The picture is drawn at zoom 1 or smaller: its long side at most
-- MAX_SIDE pixels and at most MAX_PIXELS pixels in all. 4 million pixels
-- (16 MB while drawn) is more than a phone screen shows; the Excalidraw
-- file keeps the full detail.
Share.MAX_SIDE = 4096
Share.MAX_PIXELS = 4000000
-- The MIME type Excalidraw gives its files.
Share.EXCALIDRAW_MIME = "application/vnd.excalidraw+json"
-- The longest attachment name before its extension.
Share.MAX_NAME = 100

local function is_ref_kept(ref, key, keep)
    return type(ref) == "table" and type(ref[key]) == "string" and keep[ref[key]] == true
end

-- A copy of el without references to elements not in keep.
local function without_outside_refs(el, keep)
    local copy = setmetatable({}, getmetatable(el))
    for k, v in pairs(el) do
        copy[k] = v
    end
    local bound = el.boundElements
    if type(bound) == "table" and not codec.is_null(bound) then
        local kept = {}
        for _, entry in ipairs(bound) do
            if is_ref_kept(entry, "id", keep) then
                kept[#kept + 1] = entry
            end
        end
        copy.boundElements = #kept > 0 and codec.array(kept) or codec.null
    end
    for _, key in ipairs({ "startBinding", "endBinding" }) do
        local ref = el[key]
        if type(ref) == "table" and not codec.is_null(ref) and not is_ref_kept(ref, "elementId", keep) then
            copy[key] = codec.null
        end
    end
    if type(el.containerId) == "string" and not keep[el.containerId] then
        copy.containerId = codec.null
    end
    return copy
end

-- The elements to share, as copies in drawing order: all of the note's
-- when ids is nil, else those with the ids and the texts inside them.
function Share.elements(note, ids)
    local keep = {}
    if ids then
        local want = {}
        for _, id in ipairs(ids) do
            want[id] = true
        end
        for _, el in ipairs(note.elements) do
            if want[el.id] or (type(el.containerId) == "string" and want[el.containerId]) then
                keep[el.id] = true
            end
        end
    else
        for _, el in ipairs(note.elements) do
            keep[el.id] = true
        end
    end
    local out = {}
    for _, el in ipairs(note.elements) do
        if keep[el.id] and not el.isDeleted then
            out[#out + 1] = without_outside_refs(el, keep)
        end
    end
    return out
end

-- The canvas box around the elements, or nil when there are none.
function Share.box(elements, measure_text)
    local box
    for _, el in ipairs(elements) do
        box = Geometry.box_union(box, Ink.element_bbox(el, measure_text))
    end
    return box
end

-- Where and how large the picture of a canvas box is: the canvas point at
-- its top left (x, y), the zoom (scale) and its size in pixels (w, h).
function Share.layout(box, opts)
    opts = opts or {}
    local margin = opts.margin or Share.MARGIN
    local max_side = opts.max_side or Share.MAX_SIDE
    local max_pixels = opts.max_pixels or Share.MAX_PIXELS
    local cw = max(1, box[3] - box[1] + 2 * margin)
    local ch = max(1, box[4] - box[2] + 2 * margin)
    local scale = min(1, max_side / cw, max_side / ch, sqrt(max_pixels / (cw * ch)))
    local w = max(1, min(max_side, ceil(cw * scale - 1e-9)))
    local h = max(1, min(max_side, ceil(ch * scale - 1e-9)))
    -- Rounding up may pass the pixel limit by a row; take it off.
    while w * h > max_pixels and (w > 1 or h > 1) do
        if w >= h then
            w = w - 1
        else
            h = h - 1
        end
    end
    return { x = box[1] - margin, y = box[2] - margin, scale = scale, w = w, h = h }
end

-- The file ids the elements' pictures show, each once, in drawing order.
function Share.file_ids(elements)
    local out, seen = {}, {}
    for _, el in ipairs(elements) do
        if el.type == "image" and type(el.fileId) == "string" and not seen[el.fileId] then
            seen[el.fileId] = true
            out[#out + 1] = el.fileId
        end
    end
    return out
end

-- The files map of the elements' pictures with their bytes as data URLs.
-- read(file_id) returns the bytes and MIME type, or nil while missing; a
-- missing picture is left out. meta is the note's files map (without
-- bytes). Returns the map and how many pictures were missing.
function Share.files(elements, meta, read, now_ms)
    local files, missing = {}, 0
    for _, file_id in ipairs(Share.file_ids(elements)) do
        local data, mime = read(file_id)
        if data then
            local m = meta and meta[file_id] or ImageFiles.meta(file_id, mime, now_ms or 0)
            files[file_id] = codec.object({
                mimeType = mime,
                id = file_id,
                dataURL = ImageFiles.data_url(mime, data),
                created = m.created,
                lastRetrieved = m.lastRetrieved or m.created,
            })
        else
            missing = missing + 1
        end
    end
    return files, missing
end

-- The Excalidraw document (JSON text) of the elements and files.
function Share.document(elements, files)
    return codec.encode({
        type = "excalidraw",
        version = 2,
        source = Excalidraw.SOURCE,
        elements = codec.array(elements),
        appState = codec.object({ viewBackgroundColor = "#ffffff", gridSize = codec.null }),
        files = codec.object(files or {}),
    })
end

-- The attachment name without extension: the note name made safe the way
-- Export makes it, at most MAX_NAME characters.
function Share.base_name(name)
    local s = Excalidraw.safe_name(name)
    if #s > Share.MAX_NAME then
        s = s:sub(1, Share.MAX_NAME):gsub("[%s%.]+$", "")
        if s == "" then
            s = "note"
        end
    end
    return s
end

return Share
