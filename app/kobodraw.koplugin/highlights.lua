--[[
Highlights made with the Highlighter tool in a canvas beside a book page
(canvas_highlight.lua has the tool): each is a real KOReader highlight and,
in the page's note, one group of see-through rectangles over its lines.

The rectangles. One per line box, filled with the highlight's colour, no
outline, locked, in one group, put under all the ink of the note, above
the highlights before it (place). Each carries customData.kobodraw_highlight = { text, pos0, pos1,
chapter, page, datetime, color } (and pboxes for a book with fixed
pages): what KOReader keeps of the highlight, so it can be made again
(redo, undo of Remove highlight). The canvas paints their fill multiplied
into the page, as KOReader paints a highlight (render.lua); on the Mac they
are rectangles at OPACITY. The reader's page notes overlay leaves them out
(page_overlay.lua): KOReader paints its own highlight there.

Which KOReader highlights are the plugin's. When it makes one it adds
MARK to the annotation, holding the id of the page note it belongs to
(KOReader keeps the annotation table as it is in the book's settings, as
it keeps BookUI.MARK_FIELD). Only annotations with this note's id in
MARK are ever deleted, and only when their group was in the note and went
(plan): one the owner made by hand has no MARK; one the owner changed in
KOReader so that it covers other words no longer matches any group the
note had, and stays; one the owner wrote a note on in KOReader stays too.
A group and an annotation match when their pos0 and pos1 are the same
(key).

Keeping both in step happens in one place, Canvas:keep_highlights, from
plan() below: while the canvas is open the note is the truth, so after
every change (the tool, undo, redo, Remove highlight, Clear, the Mac) a
group that went takes its annotation with it and a group that came back
gets one again. When a page note opens, KOReader is the truth: a group
whose annotation is gone (deleted in the reader) leaves the note
(missing), as one change, which can be undone.

Finding the words (find), once, when the pen lifts. From the first point
of the stroke that lies on a word to the last one that does, in reading
order. A flowing book (EPUB): crengine's own calls on the raw document
(getTextFromPositions with two points, getWordBoxesFromPositions for the
line boxes), on the canvas's page through gotoPage and back with gotoPos,
as flowing_page.lua draws it, without the call cache of CreDocument; note
units are crengine's window pixels on that page. A book with fixed pages
(PDF): the page's text layer (getPageTextBoxes, never the slow search for
word shapes in a scan) for the words under the points, and
getTextFromPositions with the two points in page units for the text and
pboxes. A page without text (a margin, a picture, a scan without a text
layer) gives nothing.
]]

local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local Groups = require("kobodraw.groups")
local codec = require("kobodraw.jsoncodec")

local Highlights = {}

-- The customData field of a highlight's rectangles.
Highlights.FIELD = "kobodraw_highlight"
-- The field of a KOReader annotation the plugin made: the page note's id.
Highlights.MARK = "kobodraw_highlight"
-- How KOReader draws the highlights the tool makes.
Highlights.DRAWER = "lighten"
-- The opacity of the rectangles, for the Mac; the tablet multiplies.
Highlights.OPACITY = 40
-- A pen colour whose channels lie closer together than this is black or
-- grey, which gives yellow.
Highlights.GREY_SPREAD = 48
Highlights.DEFAULT_COLOR = "yellow"

-- KOReader's highlight colours, name to "#RRGGBB" (BlitBuffer).
function Highlights.colors()
    return require("ffi/blitbuffer").HIGHLIGHT_COLORS
end

local function rgb(hex)
    local r, g, b = tostring(hex or ""):match("^#(%x%x)(%x%x)(%x%x)$")
    if not r then
        return nil
    end
    return tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
end

-- The KOReader highlight colour nearest to a pen colour "#rrggbb": black,
-- grey and anything unreadable give yellow.
function Highlights.color_name(hex)
    local r, g, b = rgb(hex)
    if not r or math.max(r, g, b) - math.min(r, g, b) < Highlights.GREY_SPREAD then
        return Highlights.DEFAULT_COLOR
    end
    local colors = Highlights.colors()
    local names = {}
    for name in pairs(colors) do
        names[#names + 1] = name
    end
    table.sort(names)
    local best, gap = Highlights.DEFAULT_COLOR, math.huge
    for _, name in ipairs(names) do
        local cr, cg, cb = rgb(colors[name])
        if cr then
            local d = (cr - r) ^ 2 + (cg - g) ^ 2 + (cb - b) ^ 2
            if d < gap then
                best, gap = name, d
            end
        end
    end
    return best
end

-- The "#RRGGBB" of a highlight colour name, yellow's for an unknown one.
function Highlights.hex(name)
    local colors = Highlights.colors()
    return colors[name] or colors[Highlights.DEFAULT_COLOR]
end

-- What a highlight's rectangle carries (customData.kobodraw_highlight),
-- or nil for any other element.
function Highlights.data(el)
    local custom = el.customData
    local d = type(custom) == "table" and custom[Highlights.FIELD]
    return type(d) == "table" and d or nil
end

function Highlights.is(el)
    return Highlights.data(el) ~= nil
end

-- The ids of a note's highlight rectangles as a set, nil when it has none.
function Highlights.ids(note)
    local out
    for _, el in ipairs(note.elements) do
        if Highlights.is(el) then
            out = out or {}
            out[el.id] = true
        end
    end
    return out
end

local function pos_key(p)
    if type(p) == "table" then
        return string.format("%s:%.1f,%.1f", tostring(p.page), tonumber(p.x) or 0, tonumber(p.y) or 0)
    end
    return tostring(p)
end

-- What a group and an annotation match by: their pos0 and pos1 (xpointers
-- in a flowing book, page points in one with fixed pages).
function Highlights.key(pos0, pos1)
    return pos_key(pos0) .. "|" .. pos_key(pos1)
end

-- The highlight groups of a note by key: { els (in drawing order), data }.
function Highlights.groups(note)
    local out = {}
    for _, el in ipairs(note.elements) do
        local d = Highlights.data(el)
        if d then
            local k = Highlights.key(d.pos0, d.pos1)
            local g = out[k]
            if not g then
                g = { els = {}, data = d }
                out[k] = g
            end
            g.els[#g.els + 1] = el
        end
    end
    return out
end

local function sorted_keys(t)
    local keys = {}
    for k in pairs(t) do
        keys[#keys + 1] = k
    end
    table.sort(keys)
    return keys
end

local function has_note(item)
    return type(item.note) == "string" and item.note:find("%S") ~= nil
end

--[[
Keeps the note's groups (groups()) and the annotations of this note
(items(), a list) in step while the note is the truth. `known` is the set
of keys the note had after the last time. Returns
  delete  the annotations whose group went: in known, not in the note,
          and without a note written on them in KOReader
  create  the data of the groups that have no annotation
  known   the keys the note has now
]]
function Highlights.plan(groups, items, known)
    local by_key = {}
    for _, item in ipairs(items) do
        by_key[Highlights.key(item.pos0, item.pos1)] = item
    end
    local delete, create, now = {}, {}, {}
    for _, item in ipairs(items) do
        local k = Highlights.key(item.pos0, item.pos1)
        if not groups[k] and known[k] and not has_note(item) then
            delete[#delete + 1] = item
        end
    end
    for _, k in ipairs(sorted_keys(groups)) do
        now[k] = true
        if not by_key[k] then
            create[#create + 1] = groups[k].data
        end
    end
    return { delete = delete, create = create, known = now }
end

-- The rectangles of the groups that have no annotation among `items`:
-- what leaves the note when it opens (KOReader is the truth then).
function Highlights.missing(groups, items)
    local have = {}
    for _, item in ipairs(items) do
        have[Highlights.key(item.pos0, item.pos1)] = true
    end
    local out = {}
    for _, k in ipairs(sorted_keys(groups)) do
        if not have[k] then
            for _, el in ipairs(groups[k].els) do
                out[#out + 1] = el
            end
        end
    end
    return out
end

local function copy(v)
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, x in pairs(v) do
        out[k] = copy(x)
    end
    return out
end

-- What a group carries of an annotation: plain copies, without
-- KOReader's metatables.
function Highlights.data_of(item)
    return {
        text = item.text, pos0 = copy(item.pos0), pos1 = copy(item.pos1), chapter = item.chapter,
        page = copy(item.page), datetime = item.datetime, color = item.color, pboxes = copy(item.pboxes),
    }
end

-- The rectangles of a new highlight: one per box { x, y, w, h } in note
-- units, carrying `data`, in a new group.
function Highlights.rectangles(note, boxes, data, now_ms, random)
    local group = Groups.new_id(random)
    local fill = Highlights.hex(data.color)
    local out = {}
    for _, b in ipairs(boxes) do
        local el = Excalidraw.box(note:next_id("rectangle"), "rectangle", "transparent", 1,
            b[1], b[2], b[1] + b[3], b[2] + b[4], note:next_seed(), now_ms)
        el.backgroundColor = fill
        el.fillStyle = "solid"
        el.opacity = Highlights.OPACITY
        el.roughness = 0
        el.roundness = codec.null
        el.locked = true
        el.groupIds = codec.array({ group })
        el.customData = codec.object({ kobodraw = true, [Highlights.FIELD] = data })
        out[#out + 1] = el
    end
    return out
end

-- Where a new highlight goes in a note's drawing order: above the
-- highlights at the bottom, under everything else.
function Highlights.place(note)
    local n = 1
    while note.elements[n] and Highlights.is(note.elements[n]) do
        n = n + 1
    end
    return n
end

-- The canvas box around elements.
function Highlights.box(note, els)
    local box
    for _, el in ipairs(els) do
        box = Geometry.box_union(box, note:bbox(el))
    end
    return box
end

-- KOReader.

-- True when the reader `ui` can take highlights from the tool: it has
-- KOReader's highlight and annotation modules, and its pages are the
-- document's own (not a reflowed PDF).
function Highlights.supported(ui)
    local doc = ui and ui.document
    if not (doc and ui.highlight and ui.annotation and ui.bookmark and type(ui.annotation.annotations) == "table") then
        return false
    end
    if ui.rolling then
        return true
    end
    return ui.paging ~= nil and not (doc.configurable and doc.configurable.text_wrap == 1)
end

-- The annotations the plugin made for the page note `note_id`, in
-- KOReader's order; nil when the reader keeps none.
function Highlights.items(ui, note_id)
    if not Highlights.supported(ui) then
        return nil
    end
    local out = {}
    for _, item in ipairs(ui.annotation.annotations) do
        if item[Highlights.MARK] == note_id and item.pos0 and item.pos1 then
            out[#out + 1] = item
        end
    end
    return out
end

-- True when the reader already has a highlight (anyone's) at `key`.
function Highlights.taken(ui, key)
    for _, item in ipairs(ui.annotation.annotations) do
        if item.pos0 and item.pos1 and Highlights.key(item.pos0, item.pos1) == key then
            return true
        end
    end
    return false
end

-- Makes a KOReader highlight the way its highlight dialog does (selected_text,
-- saveHighlight, clear) from `data` ({ text, pos0, pos1, pboxes, color,
-- datetime }) and marks it as the note's. KOReader adds the chapter, the
-- page and, for a new one, the time. The reader paints it when it shows
-- again. Returns the annotation, or nil.
function Highlights.save(ui, data, note_id)
    local hl = ui.highlight
    hl.selected_text = { text = data.text, pos0 = copy(data.pos0), pos1 = copy(data.pos1), pboxes = copy(data.pboxes),
        drawer = Highlights.DRAWER, color = data.color, datetime = data.datetime }
    local ok, index = pcall(hl.saveHighlight, hl)
    hl.selected_text = nil
    pcall(hl.clear, hl)
    local item = ok and index and ui.annotation.annotations[index]
    if not item then
        require("logger").warn("kobodraw: the highlight was not saved:", ok and "no index" or index)
        return nil
    end
    item[Highlights.MARK] = note_id
    return item
end

-- Deletes a KOReader highlight as its dialog does (deleteHighlight),
-- without asking the reader under the canvas to repaint.
function Highlights.remove(ui, item)
    for i, a in ipairs(ui.annotation.annotations) do
        if a == item then
            ui.highlight:writePdfAnnotation("delete", item)
            ui.bookmark:removeItemByIndex(i)
            return true
        end
    end
    return false
end

-- Finding the words under a stroke.

-- From both ends of the stroke's points (xs, ys, n of them), the first
-- point for which on(i) gives a word: i, its word, and j, w for the last.
local function ends(n, on)
    for i = 1, n do
        local a = on(i)
        if a then
            for j = n, i, -1 do
                local b = j == i and a or on(j)
                if b then
                    return i, a, j, b
                end
            end
        end
    end
    return nil
end

local function has_text(s)
    return type(s) == "string" and s:find("%S") ~= nil
end

local function flowing_words(cre, page, xs, ys, n)
    local function on(i)
        local x, y = xs[i], ys[i]
        if x < 0 or y < 0 or x >= page.w or y >= page.h then
            return nil
        end
        local r = cre:getTextFromPositions(x, y, x, y, false, false)
        if not (r and r.pos0 and has_text(r.text)) then
            return nil
        end
        -- crengine gives the nearest word on the line, also from the
        -- margin: only a point on the word counts.
        for _, w in ipairs(cre:getWordBoxesFromPositions(r.pos0, r.pos1, true) or {}) do
            if x >= w.x0 and x <= w.x1 and y >= w.y0 and y <= w.y1 then
                return r
            end
        end
        return nil
    end
    local i, a, j, b = ends(n, on)
    if not i then
        return nil
    end
    if cre:compareXPointers(a.pos0, b.pos0) == -1 then
        i, j = j, i
    end
    local r = cre:getTextFromPositions(xs[i], ys[i], xs[j], ys[j], false, false)
    if not (r and r.pos0 and r.pos1 and has_text(r.text)) then
        return nil
    end
    local boxes = {}
    for _, w in ipairs(cre:getWordBoxesFromPositions(r.pos0, r.pos1, true) or {}) do
        boxes[#boxes + 1] = { w.x0, w.y0, w.x1 - w.x0, w.y1 - w.y0 }
    end
    return { text = r.text, pos0 = r.pos0, pos1 = r.pos1, boxes = boxes }
end

local function fixed_words(ui, page, xs, ys, n)
    local doc = ui.document
    local lines = doc:getPageTextBoxes(page.n)
    if type(lines) ~= "table" or #lines == 0 then
        return nil
    end
    local native = doc:getNativePageDimensions(page.n)
    local k = native.w / page.w
    -- The line and word index of the word under point i, as one number
    -- in reading order.
    local function on(i)
        local x, y = xs[i] * k, ys[i] * k
        for li, line in ipairs(lines) do
            if line.y0 and y >= line.y0 and y <= line.y1 then
                for wi, w in ipairs(line) do
                    if x >= w.x0 and x <= w.x1 and has_text(w.word) then
                        return li * 100000 + wi
                    end
                end
            end
        end
        return nil
    end
    local i, a, j, b = ends(n, on)
    if not i then
        return nil
    end
    if b < a then
        i, j = j, i
    end
    local state = ui.view and ui.view.state or {}
    local function at(m)
        return { x = xs[m] * k, y = ys[m] * k, page = page.n, zoom = state.zoom, rotation = state.rotation }
    end
    local sel = doc:getTextFromPositions(at(i), at(j))
    if not (sel and sel.pos0 and sel.pos1 and has_text(sel.text)) then
        return nil
    end
    local boxes = {}
    for _, p in ipairs(sel.pboxes or {}) do
        boxes[#boxes + 1] = { p.x / k, p.y / k, p.w / k, p.h / k }
    end
    return { text = sel.text, pos0 = sel.pos0, pos1 = sel.pos1, pboxes = copy(sel.pboxes), boxes = boxes }
end

--[[
The words a stroke went over on `page` (a page note's page block): xs, ys
are its n points in note units. Returns { text, pos0, pos1, pboxes (fixed
pages), boxes } with boxes the line boxes { x, y, w, h } in note units, or
nil when no point of the stroke lies on a word.
]]
function Highlights.find(ui, page, xs, ys, n)
    local doc = ui.document
    if not ui.rolling then
        return fixed_words(ui, page, xs, ys, n)
    end
    local cre = doc._document
    local pos = cre:getCurrentPos()
    cre:gotoPage(page.n)
    local ok, found = pcall(flowing_words, cre, page, xs, ys, n)
    cre:gotoPos(pos)
    if not ok then
        require("logger").warn("kobodraw: no words under the highlighter:", found)
        return nil
    end
    return found
end

return Highlights
