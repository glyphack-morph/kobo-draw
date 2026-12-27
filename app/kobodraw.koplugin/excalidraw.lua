--[[
Pure Excalidraw element helpers: the default fields of every element type,
completion of partial elements, constructors for the element types the
device creates, and the text size estimate.

Null fields use codec.null and objects that may be empty use codec.object,
so the encoded JSON matches Excalidraw's own files under every JSON backend.
]]

local Geometry = require("kobodraw.geometry")
local codec = require("kobodraw.jsoncodec")

local Excalidraw = {}

local floor = math.floor

Excalidraw.SOURCE = "kobo-draw"
Excalidraw.FONT_FAMILY = 5
Excalidraw.LINE_HEIGHT = 1.25
Excalidraw.CHAR_WIDTH = 0.6
Excalidraw.FRAME_FONT_SIZE = 14

-- Defaults shared by every element.
local function common_defaults()
    return {
        angle = 0,
        backgroundColor = "transparent",
        fillStyle = "solid",
        strokeStyle = "solid",
        roughness = 0,
        opacity = 100,
        groupIds = codec.array({}),
        frameId = codec.null,
        index = codec.null,
        roundness = codec.null,
        seed = 1,
        version = 1,
        versionNonce = 1,
        isDeleted = false,
        boundElements = codec.null,
        link = codec.null,
        locked = false,
        customData = codec.object({ kobodraw = true }),
    }
end

-- Defaults that differ per element type.
local function type_defaults(t)
    if t == "freedraw" then
        return { lastCommittedPoint = codec.null, simulatePressure = false }
    end
    if t == "line" or t == "arrow" then
        local d = {
            lastCommittedPoint = codec.null,
            startBinding = codec.null,
            endBinding = codec.null,
            startArrowhead = codec.null,
            endArrowhead = codec.null,
            roundness = codec.object({ type = 2 }),
        }
        if t == "arrow" then
            d.endArrowhead = "arrow"
            d.elbowed = false
        end
        return d
    end
    if t == "rectangle" then
        return { roundness = codec.object({ type = 3 }), roughness = 1 }
    end
    if t == "ellipse" then
        return { roughness = 1 }
    end
    if t == "diamond" then
        return { roundness = codec.object({ type = 2 }), roughness = 1 }
    end
    if t == "image" then
        return {
            strokeColor = "transparent",
            status = "saved",
            scale = codec.array({ 1, 1 }),
            crop = codec.null,
        }
    end
    if t == "frame" then
        return { name = codec.null }
    end
    if t == "text" then
        return {
            fontFamily = Excalidraw.FONT_FAMILY,
            textAlign = "left",
            verticalAlign = "top",
            lineHeight = Excalidraw.LINE_HEIGHT,
            autoResize = true,
            containerId = codec.null,
        }
    end
    return {}
end

-- Fills every missing field of an element with its default, in place.
-- Fields already present are kept as they are.
function Excalidraw.complete(el)
    for k, v in pairs(type_defaults(el.type)) do
        if el[k] == nil then
            el[k] = v
        end
    end
    for k, v in pairs(common_defaults()) do
        if el[k] == nil then
            el[k] = v
        end
    end
    if el.type == "text" and el.originalText == nil then
        el.originalText = el.text
    end
    return el
end

-- Number of UTF-8 characters in a string.
local function utf8_len(s)
    local n = 0
    for i = 1, #s do
        local b = s:byte(i)
        if b < 0x80 or b >= 0xC0 then
            n = n + 1
        end
    end
    return n
end

-- Width estimate of one line of text: 0.6 times the font size per character.
function Excalidraw.line_width(line, font_size)
    return utf8_len(line) * font_size * Excalidraw.CHAR_WIDTH
end

-- Text box estimate: 0.6 times the font size per character of the longest
-- line, and line height times font size per line. Never zero.
function Excalidraw.text_size(text, font_size)
    local longest, lines = 0, 0
    for line in (text .. "\n"):gmatch("(.-)\n") do
        lines = lines + 1
        if utf8_len(line) > longest then
            longest = utf8_len(line)
        end
    end
    return math.max(longest, 1) * font_size * Excalidraw.CHAR_WIDTH,
           math.max(lines, 1) * font_size * Excalidraw.LINE_HEIGHT
end

-- Box size of relative points.
function Excalidraw.points_size(points)
    local min_x, min_y, max_x, max_y = 0, 0, 0, 0
    for i = 1, #points do
        local p = points[i]
        if p[1] < min_x then min_x = p[1] end
        if p[1] > max_x then max_x = p[1] end
        if p[2] < min_y then min_y = p[2] end
        if p[2] > max_y then max_y = p[2] end
    end
    return max_x - min_x, max_y - min_y
end

-- Fields owned by the device, shared by every constructor.
local function owned(id, el_type, x, y, color, stroke_width, seed, now_ms)
    return {
        id = id,
        type = el_type,
        x = x,
        y = y,
        width = 0,
        height = 0,
        strokeColor = color,
        strokeWidth = stroke_width,
        seed = seed or 1,
        updated = now_ms or 0,
    }
end

-- Freedraw from absolute samples: lists of xs, ys and pressures.
function Excalidraw.freedraw(id, color, stroke_width, xs, ys, ps, seed, now_ms)
    local x0, y0 = xs[1], ys[1]
    local el = owned(id, "freedraw", x0, y0, color, stroke_width, seed, now_ms)
    local points, pressures = {}, {}
    -- Offsets rounded to 0.01 the way stroke messages send them (a
    -- difference of two such numbers is rarely one exactly, and would
    -- take 17 digits in the file).
    for i = 1, #xs do
        points[i] = { floor((xs[i] - x0) * 100 + 0.5) / 100, floor((ys[i] - y0) * 100 + 0.5) / 100 }
        pressures[i] = ps[i] or 0.5
    end
    el.points = codec.array(points)
    el.pressures = codec.array(pressures)
    el.simulatePressure = false
    el.width, el.height = Excalidraw.points_size(points)
    return Excalidraw.complete(el)
end

-- Fields a piece of a stroke gets of its own (Excalidraw.piece).
local PIECE_OWN = { id = true, x = true, y = true, width = true, height = true, points = true,
    pressures = true, seed = true, updated = true, version = true, versionNonce = true }

-- A freedraw made of some of the samples of the stroke `el` (absolute xs,
-- ys and pressures), as the pixel eraser leaves it: a new element with an
-- id and seed of its own that keeps every other field of `el`, such as
-- its colour, width, opacity, groups, link and customData. The caller
-- gives it a groupIds list of its own. The pen's stroke is made the same
-- way, of an `el` without points of its own (Canvas:start_stroke).
function Excalidraw.piece(el, id, xs, ys, ps, seed, now_ms)
    local piece = Excalidraw.freedraw(id, el.strokeColor, el.strokeWidth, xs, ys, ps, seed, now_ms)
    for k, v in pairs(el) do
        if not PIECE_OWN[k] then
            piece[k] = v
        end
    end
    return piece
end

-- Rectangle, diamond or ellipse from two corners in any order.
function Excalidraw.box(id, el_type, color, stroke_width, x1, y1, x2, y2, seed, now_ms)
    local el = owned(id, el_type, math.min(x1, x2), math.min(y1, y2), color, stroke_width, seed, now_ms)
    el.width = math.abs(x2 - x1)
    el.height = math.abs(y2 - y1)
    return Excalidraw.complete(el)
end

-- Frame marker. Its name is kept as an Excalidraw field; its box only
-- marks a place and never owns or clips the ink inside it.
function Excalidraw.frame(id, name, x, y, width, height, seed, now_ms)
    local el = owned(id, "frame", x, y, "#868e96", 1, seed, now_ms)
    el.width, el.height = width, height
    el.name = name == nil and codec.null or name
    return Excalidraw.complete(el)
end

-- Line or arrow from its start to its end.
function Excalidraw.linear(id, el_type, color, stroke_width, x1, y1, x2, y2, seed, now_ms)
    local el = owned(id, el_type, x1, y1, color, stroke_width, seed, now_ms)
    el.points = codec.array({ { 0, 0 }, { x2 - x1, y2 - y1 } })
    el.width = math.abs(x2 - x1)
    el.height = math.abs(y2 - y1)
    if el_type == "arrow" then
        el.endArrowhead = "arrow"
    end
    return Excalidraw.complete(el)
end

function Excalidraw.text(id, color, x, y, text, font_size, seed, now_ms)
    local el = owned(id, "text", x, y, color, 2, seed, now_ms)
    el.text = text
    el.originalText = text
    el.fontSize = font_size
    el.width, el.height = Excalidraw.text_size(text, font_size)
    return Excalidraw.complete(el)
end

-- Picture of the file `file_id` stretched over the canvas box (x, y, w, h).
-- It is locked, as Excalidraw keeps a background picture: eraser strokes
-- and a resting pen pass through it, and only the lasso round all of it
-- or the eraser held still on it acts on it (lasso.lua, canvas_pictures.lua).
-- `custom` holds extra customData fields, such as kobodraw_role.
function Excalidraw.image(id, file_id, x, y, w, h, seed, now_ms, custom)
    local el = owned(id, "image", x, y, "transparent", 2, seed, now_ms)
    el.width, el.height = w, h
    el.fileId = file_id
    el.locked = true
    local data = { kobodraw = true }
    for k, v in pairs(custom or {}) do
        data[k] = v
    end
    el.customData = codec.object(data)
    return Excalidraw.complete(el)
end

-- Copies of an element that stand for a newer version of it.

-- Shallow copy of an element with a newer updated time and version.
function Excalidraw.revised(el, now_ms)
    local copy = setmetatable({}, getmetatable(el))
    for k, v in pairs(el) do
        copy[k] = v
    end
    copy.updated = math.max(now_ms or 0, (tonumber(el.updated) or 0) + 1)
    copy.version = (tonumber(el.version) or 1) + 1
    copy.versionNonce = math.random(1, 2 ^ 31 - 1)
    return copy
end

-- Copy of an element shifted by (dx, dy).
function Excalidraw.moved(el, dx, dy, now_ms)
    local copy = Excalidraw.revised(el, now_ms)
    copy.x = Geometry.round(el.x + dx, 2)
    copy.y = Geometry.round(el.y + dy, 2)
    return copy
end

-- Smallest font size a resized text keeps.
Excalidraw.MIN_FONT_SIZE = 6

-- Copy of an element stretched the way the box `from` maps onto the box
-- `to`, both {x1, y1, x2, y2}. A side of `from` with no length keeps its
-- scale. Text grows and shrinks with the height only.
function Excalidraw.resized(el, from, to, now_ms)
    local fw, fh = from[3] - from[1], from[4] - from[2]
    local kx = fw > 1e-6 and (to[3] - to[1]) / fw or 1
    local ky = fh > 1e-6 and (to[4] - to[2]) / fh or 1
    local copy = Excalidraw.revised(el, now_ms)
    copy.x = Geometry.round(to[1] + (el.x - from[1]) * kx, 2)
    copy.y = Geometry.round(to[2] + (el.y - from[2]) * ky, 2)
    local t = el.type
    if t == "text" then
        copy.fontSize = math.max(Excalidraw.MIN_FONT_SIZE, Geometry.round(el.fontSize * ky, 2))
        copy.width, copy.height = Excalidraw.text_size(el.text, copy.fontSize)
        if (tonumber(el.angle) or 0) ~= 0 then
            -- A turned text turns around the middle of its box, which lands
            -- where the resize takes it.
            local mx = to[1] + (el.x + (tonumber(el.width) or 0) / 2 - from[1]) * kx
            local my = to[2] + (el.y + (tonumber(el.height) or 0) / 2 - from[2]) * ky
            copy.x = Geometry.round(mx - copy.width / 2, 2)
            copy.y = Geometry.round(my - copy.height / 2, 2)
        end
        return copy
    end
    if type(el.points) == "table" then
        local points = {}
        for i, p in ipairs(el.points) do
            points[i] = { Geometry.round(p[1] * kx, 2), Geometry.round(p[2] * ky, 2) }
        end
        copy.points = codec.array(points)
        copy.width, copy.height = Excalidraw.points_size(points)
        return copy
    end
    copy.width = Geometry.round((tonumber(el.width) or 0) * kx, 2)
    copy.height = Geometry.round((tonumber(el.height) or 0) * ky, 2)
    return copy
end

-- The longest file name made from a note name, before its extension, in
-- bytes (UTF-8); with the extension it stays well under the 255 bytes
-- file systems take.
Excalidraw.MAX_NAME = 100

-- File name made of the note name with unsafe characters replaced, at
-- most MAX_NAME bytes.
function Excalidraw.safe_name(name)
    local s = (name or ""):gsub("[^%w%-_ %.]", "_"):gsub("^[%s%.]+", ""):gsub("%s+$", "")
    s = s:sub(1, Excalidraw.MAX_NAME):gsub("%s+$", "")
    if s == "" then
        s = "note"
    end
    return s
end

return Excalidraw
