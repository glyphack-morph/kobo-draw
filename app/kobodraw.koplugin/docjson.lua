--[[
Encodes a note document (Note:to_table) to JSON, keeping the JSON of each
element between saves.

Elements are not changed in place: a change makes a new copy
(Excalidraw.revised) with a higher version and a new versionNonce, so the
JSON of an element table stays right for as long as the table lives. The
one change made in place, Note:revive, moves `updated`; the stored JSON is
used only while version, versionNonce, updated and isDeleted are still
what they were when it was made, and is made again otherwise.

A save of a note with 2000 strokes then encodes only the elements that
changed since the last save and joins the rest, instead of encoding
megabytes of points every time.

The kept JSON is held weakly by element table, so it goes away with the
element.
]]

local codec = require("kobodraw.jsoncodec")

local concat = table.concat

local DocJson = {}

-- Element table to { json, version, nonce, updated, deleted }.
local kept = setmetatable({}, { __mode = "k" })

-- Stands for the elements while the rest of the document is encoded.
local MARK = "kobodraw:docjson:elements:3b9f"
local QUOTED = '"' .. MARK .. '"'

-- The element as files hold it: itself, but a dot, a stroke of one point,
-- with that point twice, as the hub writes it. Excalidraw drops a stroke of
-- fewer than two points when it opens a file.
local function for_file(el)
    if el.type ~= "freedraw" or type(el.points) ~= "table" or #el.points ~= 1 then
        return el
    end
    local out = {}
    for k, v in pairs(el) do
        out[k] = v
    end
    local pressure = type(el.pressures) == "table" and el.pressures[1]
    out.points = codec.array({ el.points[1], el.points[1] })
    out.pressures = codec.array(pressure and { pressure, pressure } or {})
    return out
end

local function element_json(el)
    local k = kept[el]
    local version, nonce, updated, deleted = el.version, el.versionNonce, el.updated, el.isDeleted
    if k and k.version == version and k.nonce == nonce and k.updated == updated and k.deleted == deleted then
        return k.json
    end
    local json = codec.encode(for_file(el))
    kept[el] = { json = json, version = version, nonce = nonce, updated = updated, deleted = deleted }
    return json
end

-- The JSON text of a document table whose `elements` is a list of
-- elements. The same text codec.encode gives, up to key order, but for
-- dots (for_file).
function DocJson.encode(t)
    local elements = t.elements
    t.elements = MARK
    local ok, head = pcall(codec.encode, t)
    t.elements = elements
    if not ok then
        error(head, 0)
    end
    local s, e = head:find(QUOTED, 1, true)
    local n = #elements
    if n == 0 then
        return head:sub(1, s - 1) .. "[]" .. head:sub(e + 1)
    end
    -- One join for the whole text: the head and the tail ride on the
    -- first and the last element.
    local parts = {}
    for i = 1, n do
        parts[i] = element_json(elements[i])
    end
    parts[1] = head:sub(1, s - 1) .. "[" .. parts[1]
    parts[n] = parts[n] .. "]" .. head:sub(e + 1)
    return concat(parts, ",")
end

-- Forgets every kept element JSON (for tests).
function DocJson.forget()
    kept = setmetatable({}, { __mode = "k" })
end

return DocJson
