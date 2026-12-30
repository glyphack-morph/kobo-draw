--[[
What Share by email sends, worked out without KOReader: the elements of
the note or of a selection, the Excalidraw document made of them, the size
and scale of the picture, and the attachment names.

The document has the shape of the hub's clips (server/internal/note/
clip.go): the elements in drawing order, a white background and the
pictures with their bytes in the files map; a whole note's document also
holds the elements the tablet cannot read, which the picture leaves out.
It has no kobodraw block, no
view and no page pattern, so it opens on excalidraw.com as a drawing of
its own and nothing takes it for a note of the tablet or the hub.
References to elements left out (bound elements, arrow bindings, a text's
shape) are dropped from copies, and pictures are unlocked in them, so the
receiver can move and resize them in Excalidraw; the note's own elements
are not touched (the tablet keeps its pictures locked).
]]

local DocJson = require("kobodraw.docjson")
local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local ImageFiles = require("kobodraw.image_files")
local Ink = require("kobodraw.ink")
local MailMime = require("kobodraw.mail_mime")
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
-- The longest attachment name before its extension: the same as for
-- Export's file names.
Share.MAX_NAME = Excalidraw.MAX_NAME

local function is_ref_kept(ref, key, keep)
    return type(ref) == "table" and type(ref[key]) == "string" and keep[ref[key]] == true
end

-- A copy of el without references to elements not in keep, unlocked
-- when it is a picture.
local function without_outside_refs(el, keep)
    local copy = setmetatable({}, getmetatable(el))
    for k, v in pairs(el) do
        copy[k] = v
    end
    if el.type == "image" then
        copy.locked = false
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
-- Returns the copies the picture shows, then those the document holds:
-- for the whole note also the elements the tablet cannot read (kept
-- apart in the note, see Note:document_elements), in their place, so the
-- file holds all the note does.
function Share.elements(note, ids)
    local keep, list = {}, note.elements
    if ids then
        local want = {}
        for _, id in ipairs(ids) do
            want[id] = true
        end
        for _, el in ipairs(list) do
            if want[el.id] or (type(el.containerId) == "string" and want[el.containerId]) then
                keep[el.id] = true
            end
        end
    else
        list = note:document_elements()
        for _, el in ipairs(list) do
            keep[el.id] = true
        end
    end
    local shown, all = {}, {}
    for _, el in ipairs(list) do
        if keep[el.id] and not el.isDeleted then
            local copy = without_outside_refs(el, keep)
            all[#all + 1] = copy
            if note.by_id[el.id] == el then
                shown[#shown + 1] = copy
            end
        end
    end
    return shown, all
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

-- The least number of bytes the elements' pictures take in the email:
-- their bytes go into the Excalidraw file as base64 data URLs, and the
-- file goes into the email as base64 again, in lines (about 1.8 times the
-- pictures' size in all). size_of(file_id) gives a stored
-- picture's size in bytes, or nil. Lets a share whose pictures alone are
-- too large be refused before any of them is read or drawn.
function Share.pictures_mail_size(elements, size_of)
    local chars = 0
    for _, file_id in ipairs(Share.file_ids(elements)) do
        local n = tonumber(size_of(file_id)) or 0
        chars = chars + ceil(n / 3) * 4
    end
    return MailMime.encoded_length(chars)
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
    return DocJson.encode({
        type = "excalidraw",
        version = 2,
        source = Excalidraw.SOURCE,
        elements = codec.array(elements),
        appState = codec.object({ viewBackgroundColor = "#ffffff", gridSize = codec.null }),
        files = codec.object(files or {}),
    })
end

-- Characters file systems refuse or give a meaning of their own.
local UNSAFE = { ["/"] = true, ["\\"] = true, [":"] = true, ["*"] = true, ["?"] = true, ['"'] = true,
    ["<"] = true, [">"] = true, ["|"] = true }

-- The length of the UTF-8 character starting at byte i of s, or nil when
-- the bytes there are not one.
local function utf8_length(s, i)
    local b = s:byte(i)
    local n
    if b < 0x80 then
        return 1
    elseif b >= 0xC2 and b <= 0xDF then
        n = 2
    elseif b >= 0xE0 and b <= 0xEF then
        n = 3
    elseif b >= 0xF0 and b <= 0xF4 then
        n = 4
    else
        return nil
    end
    for k = i + 1, i + n - 1 do
        local c = s:byte(k)
        if not c or c < 0x80 or c > 0xBF then
            return nil
        end
    end
    return n
end

local function trim_ends(s)
    return (s:gsub("^[ %.]+", ""):gsub("[ %.]+$", ""))
end

-- The attachment name without extension: the note name with letters of
-- any language kept, the characters file systems refuse (/ \ : * ? " < >
-- | and control characters) and bytes that are not UTF-8 replaced by _,
-- no spaces or dots at either end, at most MAX_NAME bytes cut between
-- characters, and "note" when nothing is left. Export names its files
-- with Excalidraw.safe_name, which keeps only ASCII; mail can carry the
-- full name (mail_mime.lua writes it as RFC 2231 with an ASCII stand-in).
function Share.mail_name(name)
    local s = tostring(name or "")
    local out = {}
    local i = 1
    while i <= #s do
        local n = utf8_length(s, i)
        local ch = n and s:sub(i, i + n - 1) or "_"
        local b = s:byte(i)
        if not n or b < 0x20 or b == 0x7F or UNSAFE[ch] or (n == 2 and b == 0xC2 and s:byte(i + 1) < 0xA0) then
            -- Not UTF-8, a control character (C1 ones too) or unsafe.
            ch = "_"
        end
        out[#out + 1] = ch
        i = i + (n or 1)
    end
    s = trim_ends(table.concat(out))
    if #s > Share.MAX_NAME then
        local cut, j = 0, 1
        while j <= #s do
            local n = utf8_length(s, j) or 1
            if j + n - 1 > Share.MAX_NAME then
                break
            end
            cut = j + n - 1
            j = j + n
        end
        s = trim_ends(s:sub(1, cut))
    end
    if s == "" then
        s = "note"
    end
    return s
end

return Share
