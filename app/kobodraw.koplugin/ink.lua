--[[
Pure note model. A note is an Excalidraw document (see the protocol spec,
version 2) with a kobodraw block holding its id and times. This module keeps
the elements with an index from id to element, a drawing order key per
element and a spatial index of their bounding boxes (spatial.lua), runs
undo and redo, implements the stroke and pixel erasers, and turns changes
into protocol messages.

No KOReader requires. Element fields and defaults come from excalidraw.lua.
]]

local Arrowhead = require("kobodraw.arrowhead")
local Book = require("kobodraw.book")
local BoundText = require("kobodraw.boundtext")
local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local Groups = require("kobodraw.groups")
local Highlights = require("kobodraw.highlights")
local Protocol = require("kobodraw.protocol")
local Spatial = require("kobodraw.spatial")
local WordAnchor = require("kobodraw.word_anchor")
local bit = require("bit")
local codec = require("kobodraw.jsoncodec")

local Ink = {}

Ink.FORMAT = 2
Ink.DEVICE = Protocol.DEVICE
Ink.PALETTE = { "#1e1e1e", "#868e96", "#e03131", "#1971c2", "#2f9e44" }
Ink.BLACK = "#1e1e1e"
Ink.WIDTHS = { 1, 2, 4 }
Ink.TEXT_SIZES = { 20, 28, 40 }
Ink.HISTORY_LIMIT = 100
-- How long the id of a deleted element is remembered, in milliseconds.
Ink.DELETED_LIFE_MS = 30 * 24 * 3600 * 1000
Ink.ID_PREFIX = { freedraw = "s", rectangle = "r", ellipse = "e", diamond = "d", line = "l", arrow = "a", text = "t",
    image = "i", frame = "f" }

local ID_CHARS = "abcdefghijklmnopqrstuvwxyz0123456789"

-- Note id like 20261109-143012-k7x2 for the given unix time.
function Ink.new_note_id(now, random)
    random = random or math.random
    local suffix = {}
    for i = 1, 4 do
        local k = random(1, #ID_CHARS)
        suffix[i] = ID_CHARS:sub(k, k)
    end
    return os.date("%Y%m%d-%H%M%S", now) .. "-" .. table.concat(suffix)
end

function Ink.default_name(now)
    return os.date("%Y-%m-%d %H:%M", now)
end

local function is_num(v)
    return type(v) == "number" and v == v
end

local function has_points(el, exact)
    local pts = el.points
    if type(pts) ~= "table" or #pts == 0 or (exact and #pts ~= exact) then
        return false
    end
    for i = 1, #pts do
        local p = pts[i]
        if type(p) ~= "table" or not is_num(p[1]) or not is_num(p[2]) then
            return false
        end
    end
    return true
end

-- Checks the fields this device reads from an element. Elements of other
-- types only need id, type and a position.
function Ink.validate_element(el)
    if type(el) ~= "table" then return false, "not a table" end
    if type(el.id) ~= "string" or el.id == "" then return false, "bad id" end
    if type(el.type) ~= "string" then return false, "bad type" end
    if not (is_num(el.x) and is_num(el.y)) then return false, "bad position" end
    local t = el.type
    if t == "freedraw" then
        if not has_points(el) then return false, "bad points" end
        return true
    end
    if t == "line" or t == "arrow" then
        if not has_points(el) or #el.points < 2 then return false, "bad points" end
        return true
    end
    if t == "rectangle" or t == "ellipse" or t == "diamond" then
        if not (is_num(el.width) and is_num(el.height)) then return false, "bad size" end
        return true
    end
    if t == "text" then
        if type(el.text) ~= "string" or not is_num(el.fontSize) then return false, "bad text" end
        return true
    end
    if t == "image" then
        if not Ink.valid_file_id(el.fileId) then return false, "bad file id" end
        if not (is_num(el.width) and is_num(el.height) and el.width > 0 and el.height > 0) then
            return false, "bad size"
        end
        return true
    end
    if t == "frame" then
        if not (is_num(el.width) and is_num(el.height)) then return false, "bad size" end
        if el.name ~= nil and not codec.is_null(el.name) and type(el.name) ~= "string" then
            return false, "bad name"
        end
        return true
    end
    return true
end

-- Kinds of element the tablet's ordinary drawing and editing paths handle.
-- Frames are painted in render.lua but stay out of this set so the pen,
-- selection tools, erasers and Clear never find them.
Ink.DRAWN = { freedraw = true, line = true, arrow = true, rectangle = true, ellipse = true, diamond = true,
    text = true, image = true }

-- True when the erasers and a resting pen find an element: one the tablet
-- draws, but not a picture nor a locked element. What the screen does not
-- show is never erased, selected or moved by mistake.
function Ink.touchable(el)
    return el.locked ~= true and el.type ~= "image" and Ink.DRAWN[el.type] == true
end

-- True for an id that can name a file on disk, a picture's or a note's:
-- letters, digits, dash and underscore, at most 128 of them.
function Ink.valid_file_id(id)
    return type(id) == "string" and #id <= 128 and id:match("^[%w_%-]+$") ~= nil
end

-- The files map of a document as a plain table of file id to metadata
-- { mimeType, id, created, lastRetrieved }. Data URLs and entries that are
-- not well formed are left out, so the bytes never live in the note.
function Ink.file_metas(t)
    local out = {}
    if type(t) ~= "table" then
        return out
    end
    for id, f in pairs(t) do
        if Ink.valid_file_id(id) and type(f) == "table" and type(f.mimeType) == "string" then
            out[id] = {
                mimeType = f.mimeType,
                id = id,
                created = is_num(f.created) and f.created or 0,
                lastRetrieved = is_num(f.lastRetrieved) and f.lastRetrieved or nil,
            }
        end
    end
    return out
end

-- Canvas box {x1, y1, x2, y2} of an element's geometry: its points, its
-- sides or its text, without the stroke width.
function Ink.element_frame(el, measure_text)
    local t = el.type
    if t == "freedraw" or t == "line" or t == "arrow" then
        local pts = el.points
        local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
        for i = 1, #pts do
            local p = pts[i]
            if p[1] < x1 then x1 = p[1] end
            if p[1] > x2 then x2 = p[1] end
            if p[2] < y1 then y1 = p[2] end
            if p[2] > y2 then y2 = p[2] end
        end
        return { el.x + x1, el.y + y1, el.x + x2, el.y + y2 }
    end
    if t == "text" then
        local w, h
        if measure_text then
            w, h = measure_text(el)
        end
        local box_w = tonumber(el.width) or 0
        if not w then
            w, h = box_w, el.height or 0
        end
        local x = el.x
        if el.textAlign == "center" then
            x = x + (box_w - w) / 2
        elseif el.textAlign == "right" then
            x = x + box_w - w
        end
        return { x, el.y, x + w, el.y + h }
    end
    if t == "frame" and type(el.name) == "string" and el.name ~= "" then
        local proxy = { text = el.name, fontSize = Excalidraw.FRAME_FONT_SIZE, lineHeight = Excalidraw.LINE_HEIGHT }
        local w, h
        if measure_text then
            w, h = measure_text(proxy)
        end
        if not w then
            w, h = Excalidraw.text_size(el.name, Excalidraw.FRAME_FONT_SIZE)
        end
        return { el.x, el.y - h, math.max(el.x + (tonumber(el.width) or 0), el.x + w),
            el.y + (tonumber(el.height) or 0) }
    end
    local w, h = tonumber(el.width) or 0, tonumber(el.height) or 0
    return { el.x, el.y, el.x + w, el.y + h }
end

-- The angle in radians an element is turned by, clockwise on screen
-- around its pivot (Ink.pivot), or nil when it is not turned.
function Ink.angle(el)
    local a = el.angle
    if type(a) ~= "number" or a ~= a or a == 0 or a == math.huge or a == -math.huge then
        return nil
    end
    return a
end

-- The canvas point an element turns around, as Excalidraw turns it: the
-- middle of its frame (`frame`, from Ink.element_frame), which is the
-- middle of x, y, width and height of a box or a picture and the middle
-- of the points of a stroke, line or arrow; for text the middle of its
-- stored box, as Excalidraw measured it.
function Ink.pivot(el, frame)
    if el.type == "text" then
        local w, h = tonumber(el.width), tonumber(el.height)
        if w and h then
            return el.x + w / 2, el.y + h / 2
        end
    end
    return (frame[1] + frame[3]) / 2, (frame[2] + frame[4]) / 2
end

-- A canvas point turned back with an element, into the frame the element
-- has before its turn (`frame`, from Ink.element_frame). The point itself
-- when the element is not turned.
function Ink.to_local(el, x, y, frame)
    local a = Ink.angle(el)
    if not a then
        return x, y
    end
    local px, py = Ink.pivot(el, frame)
    return Geometry.rotate(x, y, px, py, -a)
end

-- True when a canvas point lies inside an element's frame turned with the
-- element.
function Ink.frame_holds(el, x, y, measure_text)
    local f = Ink.element_frame(el, measure_text)
    local lx, ly = Ink.to_local(el, x, y, f)
    return Geometry.box_contains_point(f, lx, ly)
end

local LINEAR = { freedraw = true, line = true, arrow = true }

-- Canvas box {x1, y1, x2, y2} around an element's geometry as it shows,
-- turned by its angle: its points turned one by one, the corners of a
-- diamond, the outline of an ellipse, the four corners of anything else.
-- Ink.element_frame when it is not turned.
function Ink.turned_frame(el, measure_text)
    local f = Ink.element_frame(el, measure_text)
    local a = Ink.angle(el)
    if not a then
        return f
    end
    local px, py = Ink.pivot(el, f)
    local c, s = math.cos(a), math.sin(a)
    local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
    local function take(x, y)
        local dx, dy = x - px, y - py
        x, y = px + dx * c - dy * s, py + dx * s + dy * c
        if x < x1 then x1 = x end
        if x > x2 then x2 = x end
        if y < y1 then y1 = y end
        if y > y2 then y2 = y end
    end
    local t = el.type
    if LINEAR[t] then
        local pts, ox, oy = el.points, el.x, el.y
        for i = 1, #pts do
            take(ox + pts[i][1], oy + pts[i][2])
        end
    elseif t == "ellipse" then
        -- The middle is the pivot; the half extents of a turned ellipse.
        local rx, ry = (f[3] - f[1]) / 2, (f[4] - f[2]) / 2
        local ex = math.sqrt(rx * rx * c * c + ry * ry * s * s)
        local ey = math.sqrt(rx * rx * s * s + ry * ry * c * c)
        return { px - ex, py - ey, px + ex, py + ey }
    elseif t == "diamond" then
        local mx, my = (f[1] + f[3]) / 2, (f[2] + f[4]) / 2
        take(mx, f[2])
        take(f[3], my)
        take(mx, f[4])
        take(f[1], my)
    else
        take(f[1], f[2])
        take(f[3], f[2])
        take(f[3], f[4])
        take(f[1], f[4])
    end
    return { x1, y1, x2, y2 }
end

-- Shifts `copy`, an element turned like `el` whose geometry changed in
-- el's frame before the turn (a piece cut from it, a box grown), so that
-- the geometry both share shows where `el` showed it: an element turns
-- around the middle of its own frame (Ink.pivot), which moved with the
-- change. Nothing happens when `el` is not turned. Returns `copy`.
function Ink.keep_turned_place(copy, el, measure_text)
    local a = Ink.angle(el)
    if not a then
        return copy
    end
    local px, py = Ink.pivot(el, Ink.element_frame(el, measure_text))
    local qx, qy = Ink.pivot(copy, Ink.element_frame(copy, measure_text))
    local rx, ry = Geometry.rotate(qx, qy, px, py, a)
    copy.x, copy.y = copy.x + rx - qx, copy.y + ry - qy
    return copy
end

-- Canvas bounding box {x1, y1, x2, y2} of an element as it shows, turned
-- by its angle, including half its stroke width (in scene units) and an
-- arrow head as the tablet draws it (Arrowhead.reach).
function Ink.element_bbox(el, measure_text)
    local box = Ink.turned_frame(el, measure_text)
    local t = el.type
    if t == "text" then
        return box
    end
    local half = (el.strokeWidth or 0) / 2
    if t == "arrow" then
        half = half + Arrowhead.reach()
    end
    return Geometry.box_expand(box, half)
end

--[[
Note
]]

local Note = {}
Note.__index = Note
Ink.Note = Note

-- fields: id, name, created, updated (unix seconds), restored (unix
-- milliseconds the owner last put the note back from Recently deleted at,
-- deleted_notes.lua, or nil), view (Viewport),
-- elements, unread (see below), deleted (element id to the unix
-- milliseconds it was deleted at), app_state (extra appState keys to
-- keep), clock (returns unix milliseconds).
function Ink.new_note(fields)
    local self = setmetatable({
        id = fields.id,
        name = fields.name or fields.id,
        created = fields.created or 0,
        updated = fields.updated or fields.created or 0,
        restored = fields.restored,
        device = fields.device or Ink.DEVICE,
        view = fields.view or Geometry.Viewport.new(0, 0, 1),
        elements = fields.elements or {},
        -- The elements of the file this tablet cannot read (Ink.read_elements),
        -- carried unchanged and written back in their place, but never
        -- shown, hit, selected or counted: a list of { el, after, before },
        -- with the ids of the elements next to them in the file (nil at
        -- either end). unread_by_id finds an entry by id. An id is in
        -- by_id or in unread_by_id, never in both.
        unread = fields.unread or {},
        unread_by_id = {},
        deleted = fields.deleted or {},
        app_state = fields.app_state or {},
        -- Metadata of the note's pictures by file id, without their bytes,
        -- which the store keeps in files of their own.
        files = fields.files or {},
        -- The book this note belongs to (book.lua), or nil for a free note.
        book = fields.book,
        -- The page of the book a page note is beside (Book.page), or nil.
        page = fields.page,
        clock = fields.clock or function() return os.time() * 1000 end,
        by_id = {},
        -- Bounding boxes by element (elements are never changed in place,
        -- so a box never goes stale). Weak keys: boxes of elements that
        -- are gone everywhere are dropped with them.
        boxes = nil,
        -- The measure_text and the arrowhead factor the boxes were
        -- computed with.
        boxes_measure = nil,
        boxes_factor = nil,
        -- Drawing order: element to a number that grows along `elements`.
        keys = {},
        key_less = nil,
        -- Spatial index of the boxes, built on first use and kept up to
        -- date from then on; nil until then.
        index = nil,
        -- Reused list for hit tests.
        scratch = {},
        seq = 0,
        seed_seq = 0,
        undo_stack = {},
        redo_stack = {},
        group = nil,
        -- measure_text(el) gives the width and height of a text element and
        -- measure_line(s, font_size) the width of one line, both in canvas
        -- units. Without them sizes are estimated from the character count.
        measure_text = nil,
        measure_line = nil,
    }, Note)
    self:reindex()
    return self
end

local function updated_of(el)
    return tonumber(el.updated) or 0
end

local bxor, lshift, tobit = bit.bxor, bit.lshift, bit.tobit

-- The 32 bit FNV-1a hash `h` with the bytes of `s` taken in. The prime is
-- 2^24 + 2^8 + 147: multiplied with shifts, since the whole product is more
-- than a double holds exactly.
local function fnv(h, s)
    for i = 1, #s do
        h = bxor(h, s:byte(i))
        h = tobit(h + lshift(h, 1) + lshift(h, 4) + lshift(h, 7) + lshift(h, 8) + lshift(h, 24))
    end
    return h
end

-- The fingerprint of the note's elements that the tablet and the hub
-- compare: "<how many>:<8 hex digits>" of the id and the updated time of
-- each, in the order the note is saved and sent in. Both sides compute the
-- same (tests/sum_vectors.json); it holds nothing else of the note.
-- Every save asks for it, so the hash after each element is kept
-- (self.summed) and the elements the last time began with too, unchanged,
-- are not hashed again: that would take a quarter of the time of a save.
function Note:sum()
    local h, list, kept = tobit(0x811c9dc5), self:document_elements(), true
    local done = self.summed or { els = {}, updated = {}, hash = {} }
    self.summed = done
    for i = 1, #list do
        local el = list[i]
        local updated = type(el.updated) == "number" and el.updated or 0
        kept = kept and done.els[i] == el and done.updated[i] == updated
        if not kept then
            done.els[i], done.updated[i] = el, updated
            done.hash[i] = fnv(fnv(h, el.id), string.format("\t%.0f\n", updated))
        end
        h = done.hash[i]
    end
    return #list .. ":" .. bit.tohex(h)
end

-- True when the copy `a` of an element wins over the copy `b` with the same
-- id: it was changed later, or at the same time and the tablet reads it
-- (a_ok) while it cannot read `b` (b_ok false). On a full tie neither wins.
local function beats(a, a_ok, b, b_ok)
    local ua, ub = updated_of(a), updated_of(b)
    return ua > ub or (ua == ub and a_ok and not b_ok)
end

-- True for an element that is not marked deleted and has an id the note
-- can keep it by.
local function keepable(el)
    return type(el) == "table" and type(el.id) == "string" and el.id ~= "" and el.isDeleted ~= true
end

-- The elements of a document's list one copy per id, in their order, as
-- { el, ok, after, before }: ok when the tablet reads the element
-- (Ink.validate_element), after and before the ids of the elements next
-- to it in this list (nil at either end). Of two with one id the one that
-- beats the other stays, the first on a full tie. Left out: elements
-- marked deleted and those without an id. Returns the list and how many
-- were left out.
function Ink.read_elements(list)
    list = type(list) == "table" and list or {}
    local ok_at, winner = {}, {}
    for i, el in ipairs(list) do
        if keepable(el) then
            ok_at[i] = Ink.validate_element(el) == true
            local w = winner[el.id]
            if not w or beats(el, ok_at[i], list[w], ok_at[w]) then
                winner[el.id] = i
            end
        end
    end
    local out, dropped = {}, 0
    for i, el in ipairs(list) do
        if keepable(el) and winner[el.id] == i then
            local prev = out[#out]
            out[#out + 1] = { el = el, ok = ok_at[i], after = prev and prev.el.id }
            if prev then
                prev.before = el.id
            end
        else
            dropped = dropped + 1
        end
    end
    return out, dropped
end

-- Builds a note from a decoded document. Elements the tablet cannot read
-- are kept apart in note.unread (see Ink.new_note). Returns the note and the
-- number of elements left out (marked deleted, without an id, or an older
-- copy of another), or nil and an error.
function Ink.note_from_table(t, clock)
    if type(t) ~= "table" then return nil, "not an object" end
    if t.type ~= "excalidraw" then return nil, "not an excalidraw document" end
    local meta = t.kobodraw
    if type(meta) ~= "table" or type(meta.id) ~= "string" or meta.id == "" then
        return nil, "missing kobodraw.id"
    end
    if meta.format ~= nil and meta.format ~= Ink.FORMAT then
        return nil, "unsupported format"
    end
    local items, dropped = Ink.read_elements(t.elements)
    local elements, unread = {}, {}
    for _, item in ipairs(items) do
        if item.ok then
            elements[#elements + 1] = Excalidraw.complete(item.el)
        else
            unread[#unread + 1] = { el = item.el, after = item.after, before = item.before }
        end
    end
    local app = type(t.appState) == "table" and t.appState or {}
    local zoom = type(app.zoom) == "table" and app.zoom.value or app.zoom
    local note = Ink.new_note{
        deleted = Ink.deleted_times(meta.deleted),
        id = meta.id,
        name = type(app.name) == "string" and app.name or meta.name or meta.id,
        created = tonumber(meta.created) or 0,
        updated = tonumber(meta.updated) or 0,
        restored = tonumber(meta.restored),
        device = type(meta.device) == "string" and meta.device or Ink.DEVICE,
        view = Geometry.Viewport.from_scroll(app.scrollX, app.scrollY, zoom),
        elements = elements,
        unread = unread,
        app_state = app,
        files = Ink.file_metas(t.files),
        book = Book.block(meta.book),
        page = Book.page(meta.page),
        clock = clock,
    }
    return note, dropped
end

-- The kobodraw block of the note file `id` saved by Excalidraw's editor,
-- which leaves it out: what the note's last summary `s` (Note:summary, nil
-- for a file that was never read) says of it, with the note's name, which
-- the editor leaves out of appState too. nil for a page note whose
-- summary does not hold its page, which would turn into the note of the
-- whole book.
function Ink.block_of(id, s)
    s = s or {}
    local page
    if s.page then
        page = { n = s.page, w = s.w, h = s.h, layout = s.layout, picture = s.picture,
            anchor = s.anchor and { from = s.anchor, to = s.anchor_to } }
        if not Book.page(page) then
            return nil
        end
    end
    local title = s.page and Book.title_of_page_name(s.name) or s.name
    return { id = id, name = s.name, created = s.created, updated = s.updated, page = page,
        book = s.book and { title = title, id = s.book.id, file = s.book.file } }
end

-- The deleted map of a kobodraw block as a plain table of id to time.
-- Anything that is not a string id with a number is left out.
function Ink.deleted_times(t)
    local out = {}
    if type(t) ~= "table" then
        return out
    end
    for id, at in pairs(t) do
        if type(id) == "string" and is_num(at) then
            out[id] = at
        end
    end
    return out
end

-- Drops deleted ids older than Ink.DELETED_LIFE_MS.
function Note:forget_old_deleted()
    local limit = self.clock() - Ink.DELETED_LIFE_MS
    for id, at in pairs(self.deleted) do
        if at < limit then
            self.deleted[id] = nil
        end
    end
end

-- The full document, ready to encode.
function Note:to_table()
    local app = {}
    for k, v in pairs(self.app_state) do
        app[k] = v
    end
    local sx, sy, zoom = self.view:scroll()
    app.name = self.name
    app.viewBackgroundColor = app.viewBackgroundColor or "#ffffff"
    if app.gridSize == nil then
        app.gridSize = codec.null
    end
    app.scrollX = sx
    app.scrollY = sy
    app.zoom = codec.object({ value = zoom })
    local meta = {
        format = Ink.FORMAT,
        id = self.id,
        created = self.created,
        updated = self.updated,
        restored = self.restored,
        device = self.device,
    }
    if self.book then
        meta.book = Book.encode(self.book)
    end
    if self.page then
        meta.page = Book.encode_page(self.page)
    end
    self:forget_old_deleted()
    if next(self.deleted) then
        local deleted = {}
        for id, at in pairs(self.deleted) do
            deleted[id] = at
        end
        meta.deleted = codec.object(deleted)
    end
    return {
        type = "excalidraw",
        version = 2,
        source = Excalidraw.SOURCE,
        elements = codec.array(self:document_elements()),
        appState = codec.object(app),
        files = codec.object(self:files_table()),
        kobodraw = codec.object(meta),
    }
end

-- The files map to encode: a copy of each entry.
function Note:files_table()
    local out = {}
    for id, f in pairs(self.files) do
        out[id] = codec.object({ mimeType = f.mimeType, id = id, created = f.created, lastRetrieved = f.lastRetrieved })
    end
    return out
end

-- The elements to write to the note's file: the ones the tablet reads and,
-- in their place, the ones it cannot read (note.unread), unchanged. Such
-- an element follows the element it followed in the file; when that one
-- is gone it comes before the element that followed it, and when both
-- are gone after everything. `elements` itself when there are none it
-- cannot read.
function Note:document_elements()
    local unread = self.unread
    if #unread == 0 then
        return self.elements
    end
    local by_id, unread_by_id = self.by_id, self.unread_by_id
    local function present(id)
        return id ~= nil and (by_id[id] ~= nil or unread_by_id[id] ~= nil)
    end
    local first, after, before, last = {}, {}, {}, {}
    local function add(map, id, el)
        map[id] = map[id] or {}
        table.insert(map[id], el)
    end
    for _, entry in ipairs(unread) do
        local el = entry.el
        if not by_id[el.id] then
            if entry.after == nil then
                first[#first + 1] = el
            elseif present(entry.after) then
                add(after, entry.after, el)
            elseif present(entry.before) then
                add(before, entry.before, el)
            else
                last[#last + 1] = el
            end
        end
    end
    local out = {}
    local put
    local function put_all(list)
        for _, el in ipairs(list or {}) do
            put(el)
        end
    end
    put = function(el)
        local ahead = before[el.id]
        before[el.id] = nil
        put_all(ahead)
        out[#out + 1] = el
        local behind = after[el.id]
        after[el.id] = nil
        put_all(behind)
    end
    put_all(first)
    put_all(self.elements)
    put_all(last)
    return out
end

-- The file ids the note's pictures show, each once, in drawing order.
-- With `with_unread`, also those of the picture elements the tablet
-- cannot read (note.unread) that name a file, whose files must stay.
function Note:file_ids(with_unread)
    local out, seen = {}, {}
    local function take(el)
        if el.type == "image" and Ink.valid_file_id(el.fileId) and not seen[el.fileId] then
            seen[el.fileId] = true
            out[#out + 1] = el.fileId
        end
    end
    for _, el in ipairs(self.elements) do
        take(el)
    end
    if with_unread then
        for _, entry in ipairs(self.unread) do
            take(entry.el)
        end
    end
    return out
end

-- Short summary used for listings and the welcome comparison. files lists
-- the file ids the note's pictures show; book is { id, file } of the book
-- of a book note or page note, page the page number of a page note, w and h
-- the page's size, layout its layout, picture the file id of the picture of its page and
-- anchor the xpointer of where the page started in the text (from of
-- Book.anchor, without the text, which the index need not hold; flowing
-- books only) and anchor_to that of the next page's start, empty as
-- is_empty, sum as Note:sum, written when the owner last wrote or changed
-- something in it (the newest updated time of its elements, in
-- milliseconds; nil without any), and placed, loose and unplaced how many
-- elements have a place in other layouts, how many still have to be tied
-- to a word and how many things have no place there (WordAnchor.counts;
-- flowing books only).
function Note:summary()
    local book = self.book and { id = self.book.id, file = self.book.file } or nil
    local page = self.page or {}
    local placed, loose, unplaced
    if page.layout then
        placed, loose, unplaced = WordAnchor.counts(self)
    end
    return { id = self.id, name = self.name, created = self.created, updated = self.updated, files = self:file_ids(),
        book = book, page = page.n, w = page.w, h = page.h, layout = page.layout, picture = page.picture, anchor = page.anchor and page.anchor.from,
        anchor_to = page.anchor and page.anchor.to, placed = placed, loose = loose, unplaced = unplaced,
        written = self:written(), empty = self:is_empty(), sum = self:sum() }
end

-- When something of the owner's was last written or changed in the note, in
-- milliseconds, or nil. The note's own time also changes when the program
-- fills in its page block or the page's highlights.
function Note:written()
    local last
    for _, el in ipairs(self.elements) do
        if not Highlights.is(el) then
            last = math.max(last or 0, updated_of(el))
        end
    end
    for _, entry in ipairs(self.unread) do
        last = math.max(last or 0, updated_of(entry.el))
    end
    return last
end

-- True when the note holds nothing of the owner's: no element (also none
-- it cannot read) but the copy of its page's highlights, which are the
-- book's (highlights.lua).
function Note:is_empty()
    if #self.unread > 0 then
        return false
    end
    for _, el in ipairs(self.elements) do
        if not Highlights.is(el) then
            return false
        end
    end
    return true
end

local function weak_keys()
    return setmetatable({}, { __mode = "k" })
end

-- Numbers the elements in drawing order.
local function renumber(self)
    local keys = self.keys
    for i, el in ipairs(self.elements) do
        keys[el] = i
    end
end

function Note:reindex()
    self.by_id = {}
    self.boxes = weak_keys()
    self.boxes_measure = self.measure_text
    self.boxes_factor = Arrowhead.factor
    self.index = nil
    local keys = {}
    self.keys = keys
    self.key_less = function(a, b) return keys[a] < keys[b] end
    renumber(self)
    local seq, seed = 0, 0
    for _, el in ipairs(self.elements) do
        self.by_id[el.id] = el
        local n = tonumber(el.id:match("(%d+)$"))
        -- A longer run of digits is another program's, not a count: above
        -- 2^53 adding 1 changes nothing and next_id would never end.
        if n and n < 1e9 and n > seq then seq = n end
        if is_num(el.seed) and el.seed > seed then seed = el.seed end
    end
    self.unread_by_id = {}
    for _, entry in ipairs(self.unread) do
        self.unread_by_id[entry.el.id] = entry
    end
    self.seq = seq
    self.seed_seq = seed
end

-- Forgets the element the tablet cannot read with this id, if any.
local function drop_unread(self, id)
    local entry = self.unread_by_id[id]
    if not entry then
        return nil
    end
    self.unread_by_id[id] = nil
    for i, e in ipairs(self.unread) do
        if e == entry then
            table.remove(self.unread, i)
            break
        end
    end
    return entry
end

-- Keeps `el`, an element the tablet cannot read, between the elements
-- with the ids `after` and `before` in the file (nil: at that end), in
-- place of one with its id, which keeps its place.
local function put_unread(self, el, after, before)
    local entry = self.unread_by_id[el.id]
    if entry then
        entry.el = el
        return
    end
    entry = { el = el, after = after, before = before }
    self.unread[#self.unread + 1] = entry
    self.unread_by_id[el.id] = entry
end

-- Marks the note as changed at `now` (unix seconds). A note last changed on
-- a Mac whose clock is ahead still gets a newer time: the sync tells by it
-- that the Mac has not seen the change.
function Note:touch(now)
    if now > self.updated then
        self.updated = now
    elseif now < self.updated then
        self.updated = self.updated + 1
    end
end

function Note:now_ms()
    return self.clock()
end

-- A new element id, unique within the note.
function Note:next_id(el_type)
    local prefix = Ink.ID_PREFIX[el_type] or "x"
    local id
    repeat
        self.seq = self.seq + 1
        id = prefix .. self.seq
    until not self.by_id[id] and not self.deleted[id] and not self.unread_by_id[id]
    return id
end

-- A new positive seed for an element.
function Note:next_seed()
    self.seed_seq = self.seed_seq + 1
    return self.seed_seq
end

-- Position of the element with an id in `elements`, or nil. A binary
-- search by drawing order key.
function Note:index_of(id)
    local el = self.by_id[id]
    local list = self.elements
    local key = el and self.keys[el]
    if not key then
        return nil
    end
    local keys = self.keys
    local lo, hi = 1, #list
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local k = keys[list[mid]]
        if k == key then
            return list[mid] == el and mid or nil
        elseif k < key then
            lo = mid + 1
        else
            hi = mid - 1
        end
    end
    return nil
end

-- Drops the cached boxes and the spatial index when the text measure
-- or the arrowhead factor changed, since text and arrow boxes depend on
-- them.
local function check_measure(self)
    if self.measure_text ~= self.boxes_measure or Arrowhead.factor ~= self.boxes_factor then
        self.boxes = weak_keys()
        self.boxes_measure = self.measure_text
        self.boxes_factor = Arrowhead.factor
        self.index = nil
    end
end

function Note:bbox(el)
    check_measure(self)
    local box = self.boxes[el]
    if box then
        return box
    end
    box = Ink.element_bbox(el, self.measure_text)
    self.boxes[el] = box
    return box
end

-- The spatial index of the element boxes, built on first use.
function Note:spatial()
    check_measure(self)
    local index = self.index
    if index then
        return index
    end
    index = Spatial.new()
    for _, el in ipairs(self.elements) do
        index:insert(el, self:bbox(el))
    end
    self.index = index
    return index
end

-- Box around every element, or nil for an empty note.
function Note:content_box()
    local list = self.elements
    if #list == 0 then
        return nil
    end
    local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
    for i = 1, #list do
        local b = self:bbox(list[i])
        if b[1] < x1 then x1 = b[1] end
        if b[2] < y1 then y1 = b[2] end
        if b[3] > x2 then x2 = b[3] end
        if b[4] > y2 then y2 = b[4] end
    end
    return { x1, y1, x2, y2 }
end

-- Elements whose box meets `box`, in drawing order. The list is written
-- into `out` when given (and anything past the result cleared), so a
-- caller can reuse one table; otherwise a new one.
function Note:elements_in_box(box, out)
    out = out or {}
    local old = #out
    local index = self:spatial()
    local n = index:query(box[1], box[2], box[3], box[4], out)
    for i = n + 1, old do
        out[i] = nil
    end
    if n < 2 then
        return out
    end
    local list = self.elements
    local total = #list
    if n * 16 >= total then
        -- A large share of the note: one pass in drawing order is cheaper
        -- than sorting.
        local k = 0
        for i = 1, total do
            local el = list[i]
            if index:found(el) then
                k = k + 1
                out[k] = el
            end
        end
        return out
    end
    table.sort(out, self.key_less)
    return out
end

-- History.

-- The elements with the ids in the set `going` are about to go for good:
-- the ones the tablet cannot read (unread) name the elements next to them
-- without those, so they keep their place.
local function leave_unread(self, going)
    if #self.unread == 0 or next(going) == nil then
        return
    end
    local prev, last
    for _, el in ipairs(self:document_elements()) do
        if not going[el.id] then
            if last then
                last.before = el.id
            end
            last = self.unread_by_id[el.id]
            if last then
                last.after, last.before = prev, nil
            end
            prev = el.id
        end
    end
end

-- Takes the element `id` out of the drawing order. Returns its place and
-- the copy the note held, or nil.
local function remove_element(self, id)
    local pos = self:index_of(id)
    if not pos then
        return nil
    end
    local el = table.remove(self.elements, pos)
    self.by_id[id] = nil
    self.keys[el] = nil
    if self.index then
        self.index:remove(el)
    end
    return pos, el
end

-- Gives the element at `pos` a drawing order key between its neighbours'.
-- When the keys around it are too close to split, all are numbered again.
local function place_key(self, pos)
    local list, keys = self.elements, self.keys
    local prev, next_el = list[pos - 1], list[pos + 1]
    local before, after = prev and keys[prev], next_el and keys[next_el]
    local key
    if before and after then
        key = (before + after) / 2
        if not (before < key and key < after) then
            renumber(self)
            return
        end
    elseif before then
        key = before + 1
    elseif after then
        key = after - 1
    else
        key = 1
    end
    keys[list[pos]] = key
end

-- Puts `el` into the drawing order at `pos` (default: on top). Never two
-- elements with one id: a copy of it the tablet could not read goes, and
-- one the note already shows stays instead of `el` (an undo of an erase
-- after the hub brought back a later copy). Returns the place.
local function insert_element(self, el, pos)
    if self.by_id[el.id] then
        return self:index_of(el.id)
    end
    local n = #self.elements + 1
    if not pos or pos > n then pos = n end
    if pos < 1 then pos = 1 end
    drop_unread(self, el.id)
    table.insert(self.elements, pos, el)
    self.by_id[el.id] = el
    place_key(self, pos)
    if self.index then
        self.index:insert(el, self:bbox(el))
    end
    return pos
end

-- Remembers `el` as deleted at `at` (unix milliseconds), or right after its
-- own updated time when that is later. The hub does the same with the `at`
-- of a delete line.
function Note:mark_deleted(el, at)
    self.deleted[el.id] = math.max(self.deleted[el.id] or 0, at, updated_of(el) + 1)
end

-- Forgets that `el` was deleted. Its updated time moves past the deletion,
-- so this copy wins over the deletion wherever the two meet.
function Note:revive(el)
    local at = self.deleted[el.id]
    if not at then
        return
    end
    self.deleted[el.id] = nil
    if (tonumber(el.updated) or 0) <= at then
        el.updated = at + 1
    end
end

-- Records which elements went away and which came back.
local function record_deleted(self, removed, added)
    local back, at = {}, self.clock()
    for _, el in ipairs(added) do
        back[el.id] = true
        self:revive(el)
    end
    for _, el in ipairs(removed) do
        if not back[el.id] then
            self:mark_deleted(el, at)
        end
    end
end

-- Removes the elements `going` one by one, from the last with step -1,
-- before `coming` are put in. Returns the copies the note held, which a
-- change from the hub may have changed or taken away since, and the place
-- of each of `going` (nil for one that was gone).
local function take_out(self, going, coming, step)
    local gone = {}
    for _, el in ipairs(going) do
        gone[el.id] = true
    end
    for _, el in ipairs(coming) do
        gone[el.id] = nil
    end
    leave_unread(self, gone)
    local held, places = {}, {}
    for i = step > 0 and 1 or #going, step > 0 and #going or 1, step do
        places[i], held[#held + 1] = remove_element(self, going[i].id)
    end
    return held, places
end

-- Runs a change forward: removes `removed`, then inserts `added`. The first
-- run records positions so undo and redo restore the exact order. With
-- change.replace set, added elements go where the first removed one was, and
-- undo and redo swap them where they are by then: changes from the hub may
-- have moved them along, and an update line keeps the hub's place. Returns
-- the effect { removed, added }, removed as take_out.
local function run_forward(self, change)
    local first_run = change.removed_pos == nil
    change.removed_pos = change.removed_pos or {}
    local held, places = take_out(self, change.removed, change.added, 1)
    for i in ipairs(change.removed) do
        change.removed_pos[i] = places[i] or change.removed_pos[i]
    end
    if first_run then
        change.added_pos = {}
        local base = not change.at and change.replace and change.removed_pos[1] or change.at or #self.elements + 1
        local each = type(base) == "table"
        for i, el in ipairs(change.added) do
            -- A list without a place for this one puts it on top.
            change.added_pos[i] = insert_element(self, el, not each and base + i - 1 or base[i])
        end
    else
        local base = change.replace and change.removed_pos[1]
        for i, el in ipairs(change.added) do
            insert_element(self, el, base and base + i - 1 or change.added_pos[i])
        end
    end
    record_deleted(self, held, change.added)
    return { removed = held, added = change.added }
end

local function run_backward(self, change)
    local held, places = take_out(self, change.added, change.removed, -1)
    for i = #change.removed, 1, -1 do
        insert_element(self, change.removed[i], change.replace and places[1] or change.removed_pos[i])
    end
    record_deleted(self, held, change.removed)
    return { removed = held, added = change.removed }
end

local function push_limited(stack, entry)
    stack[#stack + 1] = entry
    while #stack > Ink.HISTORY_LIMIT do
        table.remove(stack, 1)
    end
end

-- Creates a change. `removed` and `added` are lists of elements. With a
-- numeric `at`, added elements go there in drawing order (1 is below
-- everything); a list gives each added element its insertion position.
function Ink.change(removed, added, replace, at)
    return { removed = removed or {}, added = added or {}, replace = replace or false, at = at }
end

-- Runs a change without recording it for undo, without touching the undo
-- and redo steps: the copy of a page's highlights made equal to
-- KOReader's (canvas_highlight.lua). Returns the change.
function Note:apply_quiet(change)
    run_forward(self, change)
    return change
end

-- Applies a change and records it for undo. Inside a group, the change joins
-- the group's single undo step. Returns the change.
function Note:apply(change)
    run_forward(self, change)
    self.redo_stack = {}
    if self.group then
        self.group[#self.group + 1] = change
        return change
    end
    push_limited(self.undo_stack, { change })
    return change
end

function Note:begin_group()
    if not self.group then
        self.group = {}
    end
end

function Note:end_group()
    local group = self.group
    self.group = nil
    if group and #group > 0 then
        push_limited(self.undo_stack, group)
    end
end

function Note:can_undo()
    return #self.undo_stack > 0
end

function Note:can_redo()
    return #self.redo_stack > 0
end

-- Undoes the last step. Returns the list of effects {removed, added} in the
-- order they happened, or nil when there is nothing to undo.
function Note:undo()
    self:end_group()
    local entry = table.remove(self.undo_stack)
    if not entry then
        return nil
    end
    local effects = {}
    for i = #entry, 1, -1 do
        local change = entry[i]
        effects[#effects + 1] = run_backward(self, change)
    end
    push_limited(self.redo_stack, entry)
    return effects
end

function Note:redo()
    self:end_group()
    local entry = table.remove(self.redo_stack)
    if not entry then
        return nil
    end
    local effects = {}
    for _, change in ipairs(entry) do
        effects[#effects + 1] = run_forward(self, change)
    end
    push_limited(self.undo_stack, entry)
    return effects
end

-- Changes that come from the hub. They are not part of undo and redo.
-- Elements the tablet cannot read follow the same rules as the others
-- (beats): they are kept apart in note.unread, never shown.

-- The ids of the elements before and after `el` in the drawing order
-- (nil at either end).
local function neighbours(self, el)
    local pos = self:index_of(el.id)
    local prev, next_el = pos and self.elements[pos - 1], pos and self.elements[pos + 1]
    return prev and prev.id or nil, next_el and next_el.id or nil
end

-- Stores an element the hub sent, in the place of the copy with the same
-- id or on top. It is ignored when it is marked deleted or has no id, when
-- the note deleted that id at or after the element's updated time, or
-- when the note's copy beats it. An element the tablet cannot read is
-- kept apart (note.unread), never shown; a readable copy it beats leaves
-- the drawing. A copy of a KOReader highlight (Highlights.is) is the
-- book's, not the hub's: one from the hub is ignored, and so is a change
-- to the tablet's own copy (Note:highlight_copy). Returns true when it was
-- stored, and the shown element it replaced.
function Note:put_remote(el)
    if not keepable(el) or Highlights.is(el) or self:highlight_copy(el.id) then
        return false
    end
    local at = self.deleted[el.id]
    if at and at >= updated_of(el) then
        return false
    end
    local ok = Ink.validate_element(el) == true
    local old = self.by_id[el.id]
    local unread = self.unread_by_id[el.id]
    local own = old or (unread and unread.el)
    if own and beats(own, old ~= nil, el, ok) then
        return false
    end
    self.deleted[el.id] = nil
    if not ok then
        if old then
            local after, before = neighbours(self, old)
            remove_element(self, old.id)
            put_unread(self, el, after, before)
            return true, old
        end
        local last = self.elements[#self.elements]
        put_unread(self, el, last and last.id)
        return true
    end
    Excalidraw.complete(el)
    if old then
        WordAnchor.carry(old, el)
        self.elements[self:index_of(el.id)] = el
        self.by_id[el.id] = el
        self.keys[el], self.keys[old] = self.keys[old], nil
        if self.index then
            self.index:remove(old)
            self.index:insert(el, self:bbox(el))
        end
        return true, old
    end
    -- Where the copy it could not read was, else on top.
    local pos = unread and unread.after and self:index_of(unread.after)
    if pos then
        pos = pos + 1
    else
        pos = unread and unread.before and self:index_of(unread.before)
    end
    insert_element(self, el, pos)
    return true
end

-- Removes the elements the hub says were deleted at `at` (now when nil, as
-- an older hub does not say) and remembers their ids, but never a copy of a
-- KOReader highlight. Returns the removed elements the tablet showed, and
-- true when anything was removed (also an element it could not read).
function Note:delete_remote(ids, at)
    local removed, changed = {}, false
    at = tonumber(at) or self.clock()
    for _, id in ipairs(type(ids) == "table" and ids or {}) do
        local el = self.by_id[id]
        local unread = self.unread_by_id[id]
        if self:highlight_copy(id) then
            -- KOReader decides whether a highlight goes.
            el, unread = nil, nil
        end
        if el or unread then
            leave_unread(self, { [id] = true })
        end
        if el then
            remove_element(self, id)
            self:mark_deleted(el, at)
            removed[#removed + 1] = el
            changed = true
        elseif unread then
            drop_unread(self, id)
            self:mark_deleted(unread.el, at)
            changed = true
        end
    end
    return removed, changed
end

-- True when the tablet's element `id` is a copy of a KOReader highlight
-- (shown or kept apart): changes from the hub never reach it.
function Note:highlight_copy(id)
    local el = self.by_id[id]
    local unread = self.unread_by_id[id]
    return (el ~= nil and Highlights.is(el)) or (unread ~= nil and Highlights.is(unread.el))
end

-- Applies one change the hub sent for this note, a line of the protocol:
-- an add or update with an element (put_remote), a delete with ids
-- (delete_remote) or a note with the hub's merged copy (merge_document).
-- The one place a change from the hub reaches a note, open or stored.
-- Returns true when the note changed (its file has to be written), and
-- the box in note units of what changed on screen for add, update and
-- delete (nil for a whole note: all of it may have).
function Note:apply_remote(msg)
    if msg.t == "note" then
        return self:merge_document(msg.note), nil
    end
    if msg.note ~= self.id then
        return false
    end
    local box, changed
    if msg.t == "delete" then
        local removed
        removed, changed = self:delete_remote(msg.ids, msg.at)
        for __, el in ipairs(removed) do
            box = Geometry.box_union(box, Ink.element_bbox(el, self.measure_text))
        end
    elseif (msg.t == "add" or msg.t == "update") and type(msg.el) == "table" then
        local old
        changed, old = self:put_remote(msg.el)
        if self.by_id[msg.el.id] == msg.el then
            box = self:bbox(msg.el)
        end
        if old then
            box = Geometry.box_union(box, Ink.element_bbox(old, self.measure_text))
        end
    end
    return changed == true, box
end

-- Folds a decoded document of this note into it, element by element. Of
-- two copies of an element the one that beats the other stays (the later
-- updated time, the readable one on a tie), and this note's copy when
-- neither does. An element one side deleted at or after the other side's
-- updated time stays deleted. Elements take the document's order,
-- followed by the ones only this note holds, so that both sides then hold
-- the same in the same order (Note:sum); elements the tablet cannot read
-- are kept apart (note.unread) by the same rules. The copies of KOReader
-- highlights stay the tablet's own (Note:highlight_copy), each in the place
-- the document gives it, one it lacks under the ink: the document's
-- are left out and its deletions do not reach them. Returns true when the
-- elements changed.
function Note:merge_document(t)
    local meta = type(t) == "table" and t.kobodraw
    if type(meta) ~= "table" or meta.id ~= self.id then
        return false
    end
    for id, at in pairs(Ink.deleted_times(meta.deleted)) do
        if not self:highlight_copy(id) then
            self.deleted[id] = math.max(self.deleted[id] or 0, at)
        end
    end
    -- The tablet knows the book best; a copy from elsewhere only fills in a
    -- book block this note lacks, and the page with it, so a book's own
    -- note never turns into a page note.
    if not self.book then
        self.book = Book.block(meta.book)
        if self.book and not self.page then
            self.page = Book.page(meta.page)
        end
    end
    -- A picture's bytes never change, so the files maps simply join.
    for id, f in pairs(Ink.file_metas(t.files)) do
        self.files[id] = self.files[id] or f
    end
    local function gone(el)
        local at = self.deleted[el.id]
        return at ~= nil and at >= updated_of(el)
    end
    local before = self:document_elements()
    -- The merged elements in order, as { el, ok }, ok as in Ink.read_elements.
    local merged, seen = {}, {}
    local function keep(el, ok, pos)
        self.deleted[el.id] = nil
        table.insert(merged, pos or #merged + 1, { el = el, ok = ok })
    end
    for _, item in ipairs(Ink.read_elements(t.elements)) do
        local id = item.el.id
        local old, entry = self.by_id[id], self.unread_by_id[id]
        local own = old or (entry and entry.el)
        if self:highlight_copy(id) then
            seen[id] = true
            keep(own, old ~= nil)
        elseif not Highlights.is(item.el) then
            seen[id] = true
            if own and not beats(item.el, item.ok, own, old ~= nil) then
                if not gone(own) then
                    keep(own, old ~= nil)
                end
            elseif not gone(item.el) then
                if old and item.ok then
                    WordAnchor.carry(old, item.el)
                end
                keep(item.ok and Excalidraw.complete(item.el) or item.el, item.ok)
            end
        end
    end
    local under = 1
    for _, own in ipairs(before) do
        if not seen[own.id] and not gone(own) then
            local ok = self.by_id[own.id] ~= nil
            if Highlights.is(own) then
                while merged[under] and Highlights.is(merged[under].el) do
                    under = under + 1
                end
                keep(own, ok, under)
            else
                keep(own, ok)
            end
        end
    end
    local elements, unread = {}, {}
    for i, item in ipairs(merged) do
        if item.ok then
            elements[#elements + 1] = item.el
        else
            local prev, next_item = merged[i - 1], merged[i + 1]
            unread[#unread + 1] = { el = item.el, after = prev and prev.el.id, before = next_item and next_item.el.id }
        end
    end
    local seq, seed = self.seq, self.seed_seq
    self.elements, self.unread = elements, unread
    self:reindex()
    self.seq, self.seed_seq = math.max(seq, self.seq), math.max(seed, self.seed_seq)
    self.updated = math.max(self.updated, tonumber(meta.updated) or 0)
    local after = self:document_elements()
    if #after ~= #before then
        return true
    end
    for i, el in ipairs(after) do
        if before[i] ~= el then
            return true
        end
    end
    return false
end

-- Removes every element the tablet draws (Ink.DRAWN) as one undo step;
-- what it does not show stays, and so do the page's highlights (they are
-- the book's: Remove highlight takes one away). Returns the change, or nil when nothing
-- shown is left.
function Note:clear()
    local removed = {}
    for _, el in ipairs(self.elements) do
        if Ink.DRAWN[el.type] and not Highlights.is(el) then
            removed[#removed + 1] = el
        end
    end
    if #removed == 0 then
        return nil
    end
    self:end_group()
    return self:apply(Ink.change(removed, {}))
end

-- Takes `new`, a copy of `old` made on the tablet, out of its Excalidraw
-- frame (frameId set to null) when the copy has another box than `old`
-- and does not lie wholly inside the frame: Excalidraw shows the elements
-- of a frame only inside it, so a stroke moved out would vanish on the
-- computer. A frame the note does not hold counts as one it lies outside.
-- Only the frame's own box counts, not its name label above it, which
-- Excalidraw clips away like the rest outside.
function Note:fit_frame(old, new)
    local id = new.frameId
    if type(id) ~= "string" then
        return
    end
    local b, was = self:bbox(new), self:bbox(old)
    if b[1] == was[1] and b[2] == was[2] and b[3] == was[3] and b[4] == was[4] then
        return
    end
    local frame = self.by_id[id]
    local f = frame and { frame.x, frame.y, frame.x + (tonumber(frame.width) or 0), frame.y + (tonumber(frame.height) or 0) }
    if not (f and b[1] >= f[1] and b[2] >= f[2] and b[3] <= f[3] and b[4] <= f[4]) then
        new.frameId = codec.null
    end
end

-- Canvas box of everything an effect touched, or nil.
function Note:effect_box(effect)
    local box
    for _, el in ipairs(effect.removed) do
        box = Geometry.box_union(box, self:bbox(el))
    end
    for _, el in ipairs(effect.added) do
        box = Geometry.box_union(box, self:bbox(el))
    end
    return box
end

-- The box around every element a list of effects removed or added.
function Note:effects_box(effects)
    local box
    for _, effect in ipairs(effects) do
        box = Geometry.box_union(box, self:effect_box(effect))
    end
    return box
end

-- Protocol messages that take the hub from the note before `effects` (in
-- the order they happened, all of them applied) to the note now: one delete
-- for the ids that went away, then the elements as they are now, bottom
-- first: an update for one the note had, which keeps its place, and an add
-- for a new one. Such an add names the element directly below it in
-- `after` ("" at the bottom), so the hub puts it in the same place; an
-- add without `after` goes on top. The delete carries `at`, when they were
-- deleted (Note:mark_deleted).
function Ink.change_messages(note, effects)
    -- The touched ids in order, and whether the note had each before.
    local ids, had = {}, {}
    local function take(els, before)
        for _, el in ipairs(els) do
            if had[el.id] == nil then
                ids[#ids + 1], had[el.id] = el.id, before
            end
        end
    end
    for _, effect in ipairs(effects) do
        take(effect.removed, true)
        take(effect.added, false)
    end
    local msgs, deleted, at, pos, now = {}, {}, math.huge, {}, {}
    for _, id in ipairs(ids) do
        local el = note.by_id[id]
        if el then
            now[#now + 1] = el
            pos[el] = note:index_of(id)
        elseif had[id] then
            deleted[#deleted + 1] = id
            at = math.min(at, note.deleted[id] or at)
        end
    end
    if #deleted > 0 then
        msgs[1] = { t = "delete", note = note.id, ids = deleted, at = at < math.huge and at or nil }
    end
    if #now == 0 then
        return msgs
    end
    -- The hub's order also holds what the tablet cannot read.
    local list = note:document_elements()
    if list ~= note.elements then
        for i, el in ipairs(list) do
            pos[el] = pos[el] and i
        end
    end
    table.sort(now, function(a, b) return pos[a] < pos[b] end)
    for _, el in ipairs(now) do
        local below = list[pos[el] - 1]
        msgs[#msgs + 1] = had[el.id] and { t = "update", note = note.id, el = el }
            or { t = "add", note = note.id, el = el, after = pos[el] < #list and (below and below.id or "") or nil }
    end
    return msgs
end

-- Erasers.

local dist_sq_point_segment = Geometry.dist_sq_point_segment

-- True when a point lies inside a rectangle, diamond or ellipse that has
-- a fill.
local function in_fill(el, cx, cy)
    local t = el.type
    local fill = el.backgroundColor
    if not fill or fill == "transparent" then
        return false
    end
    if t ~= "rectangle" and t ~= "ellipse" and t ~= "diamond" then
        return false
    end
    return Geometry.inside_shape(t, el.x, el.y, el.width, el.height, cx, cy)
end

-- True when the eraser circle (cx, cy, r) touches the element's geometry:
-- its outline, or its inside when it has a fill.
-- Only what Ink.touchable takes is ever hit: erasing and a resting pen
-- pass through pictures, locked elements and the kinds the tablet does not
-- draw (a frame, an embedded web page). With `any`, every kind the tablet
-- draws is hit, locked or not (a tap with Select on a locked element).
-- A turned element is tested in its own frame: the circle turns back
-- with it, the same circle there.
function Ink.element_hit(el, cx, cy, r, measure_text, any)
    if not (Ink.touchable(el) or any and Ink.DRAWN[el.type]) then
        return false
    end
    local t = el.type
    local frame
    if Ink.angle(el) then
        frame = Ink.element_frame(el, measure_text)
        cx, cy = Ink.to_local(el, cx, cy, frame)
    end
    if in_fill(el, cx, cy) then
        return true
    end
    local reach = r + (el.strokeWidth or 0) / 2
    local reach_sq = reach * reach
    if t == "freedraw" or t == "line" or t == "arrow" then
        local pts, ox, oy = el.points, el.x, el.y
        if #pts == 1 then
            local dx, dy = ox + pts[1][1] - cx, oy + pts[1][2] - cy
            return dx * dx + dy * dy <= reach_sq
        end
        for i = 1, #pts - 1 do
            local a, b = pts[i], pts[i + 1]
            if dist_sq_point_segment(cx, cy, ox + a[1], oy + a[2], ox + b[1], oy + b[2]) <= reach_sq then
                return true
            end
        end
        return false
    end
    if t == "rectangle" then
        return Geometry.dist_sq_point_rect_outline(cx, cy, el.x, el.y, el.width, el.height) <= reach_sq
    end
    if t == "ellipse" then
        local flat = Geometry.ellipse_points(el.x, el.y, el.width, el.height)
        return Geometry.dist_sq_point_polyline(cx, cy, flat) <= reach_sq
    end
    if t == "diamond" then
        local flat = Geometry.diamond_points(el.x, el.y, el.width, el.height)
        return Geometry.dist_sq_point_polyline(cx, cy, flat) <= reach_sq
    end
    -- Text: anywhere in its frame, grown by the circle.
    frame = frame or Ink.element_frame(el, measure_text)
    return Geometry.box_contains_point(Geometry.box_expand(frame, r), cx, cy)
end

-- Elements touched by the eraser circle, in drawing order.
function Note:hit_test(cx, cy, r)
    local near = self:elements_in_box({ cx - r, cy - r, cx + r, cy + r }, self.scratch)
    local out = {}
    for i = 1, #near do
        local el = near[i]
        if Ink.element_hit(el, cx, cy, r, self.measure_text) then
            out[#out + 1] = el
        end
    end
    return out
end

-- Splits a freedraw's points around the eraser circle. Returns nil when the
-- circle misses every point and segment, otherwise the remaining runs as
-- {xs, ys, ps} of absolute samples (empty when all of it is erased). A
-- segment crossing the circle with both ends outside is cut as well.
function Ink.split_stroke(el, cx, cy, r)
    local r_sq = r * r
    local pieces, cur = {}, nil
    local touched = false
    local px, py, prev_inside = nil, nil, false
    local pressures = el.pressures or {}
    for i, p in ipairs(el.points) do
        local x, y = el.x + p[1], el.y + p[2]
        local dx, dy = x - cx, y - cy
        local inside = dx * dx + dy * dy <= r_sq
        if inside then
            touched = true
            if cur then
                pieces[#pieces + 1] = cur
                cur = nil
            end
        else
            if cur and px and not prev_inside and dist_sq_point_segment(cx, cy, px, py, x, y) <= r_sq then
                touched = true
                pieces[#pieces + 1] = cur
                cur = nil
            end
            cur = cur or { xs = {}, ys = {}, ps = {} }
            local n = #cur.xs + 1
            cur.xs[n], cur.ys[n], cur.ps[n] = x, y, pressures[i] or 0.5
        end
        px, py, prev_inside = x, y, inside
    end
    if cur then
        pieces[#pieces + 1] = cur
    end
    if not touched then
        return nil
    end
    return pieces
end

-- What the eraser circle takes: the elements it touches, a shape with its
-- text and a text with its shape, leaving out the ids in the set `spare`.
local function erasable(self, cx, cy, r, spare)
    local hits = BoundText.with_partners(self, self:hit_test(cx, cy, r))
    if not spare then
        return hits
    end
    local kept = {}
    for _, el in ipairs(hits) do
        if not spare[el.id] then
            kept[#kept + 1] = el
        end
    end
    return kept
end

-- Stroke eraser: removes every element the circle touches. A shape and its
-- text go together. The ids in the set `spare` (optional) are never
-- erased, nor is a shape or text through its partner among them. Returns
-- the applied change, or nil when nothing was hit.
function Note:erase_whole(cx, cy, r, spare)
    local hits = erasable(self, cx, cy, r, spare)
    if #hits == 0 then
        return nil
    end
    return self:apply(Ink.change(hits, {}))
end

-- Pixel eraser: freedraws lose the points under the circle and split into
-- pieces with new ids that keep the stroke's look and groups
-- (Excalidraw.piece); other elements are removed whole, a shape together
-- with its text. The ids in the set `spare` are left alone, as in
-- erase_whole. Returns the list of applied changes (one per touched
-- element), or nil.
function Note:erase_pixels(cx, cy, r, spare)
    local hits = erasable(self, cx, cy, r, spare)
    if #hits == 0 then
        return nil
    end
    local changes = {}
    local now_ms = self:now_ms()
    for _, el in ipairs(hits) do
        if el.type ~= "freedraw" then
            changes[#changes + 1] = self:apply(Ink.change({ el }, {}))
        else
            -- A turned stroke is cut in its own frame, and each piece keeps
            -- the angle and the place it showed at.
            local lx, ly = cx, cy
            if Ink.angle(el) then
                lx, ly = Ink.to_local(el, cx, cy, Ink.element_frame(el))
            end
            local pieces = Ink.split_stroke(el, lx, ly, r)
            if pieces then
                local added = {}
                for _, piece in ipairs(pieces) do
                    local copy = Excalidraw.piece(el, self:next_id("freedraw"), piece.xs, piece.ys, piece.ps,
                        self:next_seed(), now_ms)
                    copy.groupIds = Groups.copy(Groups.ids(el))
                    added[#added + 1] = Ink.keep_turned_place(copy, el)
                end
                changes[#changes + 1] = self:apply(Ink.change({ el }, added, true))
            end
        end
    end
    if #changes == 0 then
        return nil
    end
    return changes
end

return Ink
