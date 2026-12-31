--[[
The highlights of a book page in the page's note (canvas_highlight.lua
has the tool and the canvas side). KOReader's annotation list decides
which highlights exist, whoever made them: by hand in the reader or with
the Highlighter tool. The note holds a copy of the highlights of its page,
for the canvas, the Mac file and selecting one.

The copy. One group of locked rectangles per highlight, under all the
ink, in KOReader's order. Each carries customData.kobodraw_highlight: the
whole KOReader annotation (data_of: its text, KOReader note, colour,
style, time, chapter, page, positions, boxes), so that undo of Remove
highlight and redo of a new one give KOReader back exactly what it had.
The shape follows KOReader's style (shapes): lighten and invert a
see-through fill of the line box (KOReader's invert has no colour of its
own; the copy shows the highlight's colour, like lighten), underline a
line under the text, strikeout a line through it. The canvas multiplies
their colour into the page, as KOReader paints a highlight (render.lua);
on the Mac they are rectangles, the fills at OPACITY. The reader's page
notes overlay leaves them out (page_overlay.lua): KOReader paints its own
highlights there. A note holding nothing else counts as empty
(Note:is_empty): the canvas does not write it and no list shows it; the
pages with highlights (highlight_pages.lua) write it for the Mac.

A highlight's identity (id): its pos0, pos1 and creation time. KOReader
keeps the time when the owner moves the start or end of a highlight, so
reconcile keeps the group (its group id) of a highlight changed that way.

Keeping both in step, in one place each way:
- KOReader to the note (update, with reconcile): when a page shows in
  the canvas (Canvas:show_highlights) the copy is made equal to
  KOReader's highlights of the page (on_page), not as an undo step and
  without marking the note changed; with no canvas open the notes on
  disk are made equal and saved (highlight_pages.lua).
- The note to KOReader (Canvas:highlight_effects) for each change the
  owner makes in the canvas (the tool, Remove highlight, undo, redo): a
  highlight whose last rectangle went is deleted in KOReader (remove), one
  whose rectangles came back is given back to KOReader (restore). Nothing
  else ever deletes a KOReader highlight.

Finding the words (find), once, when the pen lifts. From the first point
of the stroke that lies on a word to the last one that does, in reading
order. A flowing book (EPUB): crengine's own calls on the raw document
(getTextFromPositions with two points, getWordBoxesFromPositions for the
line boxes), on the canvas's page (with_page, which goes there and
back), without the call cache of CreDocument; note
units are crengine's window pixels on that page. A book with fixed pages
(PDF): the page's text layer (getPageTextBoxes, never the slow search for
word shapes in a scan) for the words under the points, and
getTextFromPositions with the two points in page units for the text and
pboxes. A page without text (a margin, a picture, a scan without a text
layer) gives nothing.

Between two parentheses written on the page (parentheses; paren_marks.lua
says what one is): from the first word right of the "(" to the last one
left of the ")", with the same calls. The marks stand in a gap or in the
margin, so the word is looked for along the line, from the mark towards
the text (beside).
]]

local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local Groups = require("kobodraw.groups")
local ParenMarks = require("kobodraw.paren_marks")
local codec = require("kobodraw.jsoncodec")

local Highlights = {}

-- The customData field of a highlight's rectangles.
Highlights.FIELD = "kobodraw_highlight"
-- How KOReader draws the highlights the tool makes.
Highlights.DRAWER = "lighten"
-- The opacity of a fill on the Mac; the tablet multiplies.
Highlights.OPACITY = 40
-- The thickness of an underline or strikeout: this share of the line's
-- height, at least LINE_MIN note units.
Highlights.LINE = 1 / 12
Highlights.LINE_MIN = 2
-- A pen colour whose channels lie closer together than this is black or
-- grey, which gives yellow.
Highlights.GREY_SPREAD = 48
Highlights.DEFAULT_COLOR = "yellow"
-- How far a parenthesis may stand from its word, in line heights.
Highlights.BESIDE = 2
-- KOReader's gray highlight: a fill darkens the page by a fifth, a line is
-- dark grey.
Highlights.GRAY_FILL = "#CCCCCC"
Highlights.GRAY_LINE = "#444444"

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

local function is_line(drawer)
    return drawer == "underscore" or drawer == "strikeout"
end

-- The "#RRGGBB" a highlight of colour `name` with `drawer` shows in: the
-- reader's own code for the name (`code`, ReaderHighlight's, which knows
-- the owner's custom colours), else BlitBuffer's, else KOReader's gray.
function Highlights.hex(name, drawer, code)
    local hex = code and code(name) or Highlights.colors()[name]
    if rgb(hex) then
        return hex:upper()
    end
    return is_line(drawer) and Highlights.GRAY_LINE or Highlights.GRAY_FILL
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

-- The words a highlight covers: its pos0 and pos1 (xpointers in a flowing
-- book, page points in one with fixed pages).
function Highlights.key(pos0, pos1)
    return pos_key(pos0) .. "|" .. pos_key(pos1)
end

-- A highlight's identity: the words and its creation time. `h` is a
-- KOReader annotation or what a rectangle carries.
function Highlights.id(h)
    return Highlights.key(h.pos0, h.pos1) .. "|" .. tostring(h.datetime)
end

-- The highlight groups of a note by id: { els (in drawing order), data,
-- group (its group id) }, and the ids in drawing order.
function Highlights.groups(note)
    local out, order = {}, {}
    for _, el in ipairs(note.elements) do
        local d = Highlights.data(el)
        if d then
            local id = Highlights.id(d)
            local g = out[id]
            if not g then
                g = { els = {}, data = d, group = type(el.groupIds) == "table" and el.groupIds[1] or nil }
                out[id] = g
                order[#order + 1] = id
            end
            g.els[#g.els + 1] = el
        end
    end
    return out, order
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

-- The whole annotation as plain data a note file can hold: copies without
-- KOReader's metatables, and `ext` (a highlight over several pages of a
-- PDF, by page number) as a list.
function Highlights.data_of(item)
    local out = {}
    for k, v in pairs(item) do
        if type(k) == "string" and k ~= "ext" and type(v) ~= "function" then
            out[k] = copy(v)
        end
    end
    if type(item.ext) == "table" then
        local ext = {}
        for page, part in pairs(item.ext) do
            local e = copy(part)
            e.ext_page = page
            ext[#ext + 1] = e
        end
        table.sort(ext, function(a, b) return a.ext_page < b.ext_page end)
        out.ext = ext
    end
    return out
end

-- The KOReader annotation of what a rectangle carries (data_of back).
function Highlights.item_of(d)
    local item = {}
    for k, v in pairs(d) do
        if k ~= "ext" and not codec.is_null(v) then
            item[k] = copy(v)
        end
    end
    if type(d.ext) == "table" then
        item.ext = {}
        for _, e in ipairs(d.ext) do
            local part = copy(e)
            part.ext_page = nil
            item.ext[e.ext_page] = part
        end
    end
    return item
end

-- The rectangles { x, y, w, h } that show a highlight with `drawer` over
-- its line boxes { x, y, w, h } in note units (KOReader's drawHighlightRect).
function Highlights.shapes(boxes, drawer)
    local out = {}
    for _, b in ipairs(boxes) do
        local x, y, w, h = b[1], b[2], b[3], b[4]
        if is_line(drawer) then
            local t = math.max(Highlights.LINE_MIN, h * Highlights.LINE)
            local top = drawer == "underscore" and y + h - t or y + (h - t) / 2
            out[#out + 1] = { x, top, w, t }
        else
            out[#out + 1] = { x, y, w, h }
        end
    end
    return out
end

-- The rectangles of a highlight: one per shape, filled with `fill`,
-- carrying `data`, in the group `group` (a new one when nil).
function Highlights.rectangles(note, shapes, data, fill, now_ms, group, random)
    group = group or Groups.new_id(random)
    local line = is_line(data.drawer)
    local out = {}
    for _, b in ipairs(shapes) do
        local el = Excalidraw.box(note:next_id("rectangle"), "rectangle", "transparent", 1,
            b[1], b[2], b[1] + b[3], b[2] + b[4], note:next_seed(), now_ms)
        el.backgroundColor = fill
        el.fillStyle = "solid"
        el.opacity = line and 100 or Highlights.OPACITY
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

local function near(a, b)
    return math.abs(a - b) < 0.5
end

-- Deep equality of plain data; a JSON null counts as missing.
local function equal(a, b)
    if codec.is_null(a) and codec.is_null(b) then
        return true
    end
    if type(a) ~= type(b) then
        return false
    end
    if type(a) == "number" then
        return math.abs(a - b) < 1e-6
    end
    if type(a) ~= "table" then
        return a == b
    end
    for k, v in pairs(a) do
        if not equal(v, b[k]) then
            return false
        end
    end
    for k, v in pairs(b) do
        if a[k] == nil and not codec.is_null(v) then
            return false
        end
    end
    return true
end

-- True when a group's rectangles are the ones `w` (a wanted highlight)
-- gives: the same shapes, fill and data.
local function same(g, w)
    if #g.els ~= #w.shapes or g.els[1].backgroundColor ~= w.fill then
        return false
    end
    for i, el in ipairs(g.els) do
        local s = w.shapes[i]
        if not (near(el.x, s[1]) and near(el.y, s[2]) and near(el.width, s[3]) and near(el.height, s[4])) then
            return false
        end
    end
    return equal(g.data, w.data)
end

--[[
The change that makes a note's copy equal to KOReader's highlights of its
page. `wanted` is on_page's list: { data, shapes, fill } in KOReader's
order. A group whose highlight is the same stays as it is; one whose
highlight changed (colour, style, KOReader note, text, a moved start or
end, found by its creation time then) is replaced by new rectangles in the
same group; groups without a highlight go, highlights without a group
come. Returns removed, added (in KOReader's order, for the bottom of the
note: Highlights.place).
]]
function Highlights.reconcile(note, wanted, now_ms, random)
    local groups, order = Highlights.groups(note)
    local by_time = {}
    for _, id in ipairs(order) do
        local t = groups[id].data.datetime
        if t ~= nil then
            by_time[t] = by_time[t] or {}
            table.insert(by_time[t], id)
        end
    end
    local kept, used = {}, {}
    local plans = {}
    for i, w in ipairs(wanted) do
        local id = Highlights.id(w.data)
        if groups[id] and not used[id] then
            used[id] = true
            plans[i] = id
        end
    end
    for i, w in ipairs(wanted) do
        if not plans[i] then
            for _, id in ipairs(by_time[w.data.datetime] or {}) do
                if not used[id] then
                    used[id] = true
                    plans[i] = id
                    break
                end
            end
        end
    end
    local removed, added = {}, {}
    for i, w in ipairs(wanted) do
        local g = plans[i] and groups[plans[i]]
        if g and same(g, w) then
            kept[plans[i]] = true
        else
            for _, el in ipairs(Highlights.rectangles(note, w.shapes, w.data, w.fill, now_ms, g and g.group, random)) do
                added[#added + 1] = el
            end
        end
    end
    for _, id in ipairs(order) do
        if not kept[id] then
            for _, el in ipairs(groups[id].els) do
                removed[#removed + 1] = el
            end
        end
    end
    return removed, added
end

-- Makes the copy in `note` equal to `wanted` (reconcile) without an undo
-- step: the removed rectangles go and the added ones go under all the ink
-- (place). Returns removed, added. The one place the copy is changed
-- from KOReader's side, for the canvas and for highlight_pages.lua.
function Highlights.update(note, wanted, now_ms, random)
    -- ink.lua needs this module first, so it is asked for here.
    local Ink = require("kobodraw.ink")
    local removed, added = Highlights.reconcile(note, wanted, now_ms, random)
    if removed[1] then
        note:apply_quiet(Ink.change(removed, {}))
    end
    if added[1] then
        note:apply_quiet(Ink.change({}, added, false, Highlights.place(note)))
    end
    return removed, added
end

-- KOReader.

-- True for a PDF that KOReader shows reflowed: its words lie elsewhere than on
-- the document's own page, where notes and highlights have them.
function Highlights.reflowed(document)
    local c = document.configurable
    return c ~= nil and c.text_wrap == 1
end

-- True when the reader `ui` keeps highlights the canvas can show and
-- make: it has KOReader's highlight and annotation modules, and its pages
-- are the document's own (not a reflowed PDF).
function Highlights.supported(ui)
    local doc = ui and ui.document
    if not (doc and ui.highlight and ui.annotation and ui.bookmark and type(ui.annotation.annotations) == "table") then
        return false
    end
    if ui.rolling then
        return true
    end
    return ui.paging ~= nil and not Highlights.reflowed(doc)
end

-- The colour of a highlight in the reader `ui`.
function Highlights.fill(ui, item)
    local hl = ui.highlight
    local name = item.color or (ui.view and ui.view.highlight and ui.view.highlight.saved_color)
    local code = hl.getHighlightColorCode and function(n) return hl:getHighlightColorCode(n) end
    return Highlights.hex(name, item.drawer, code)
end

-- True for an annotation of KOReader's that is a highlight, no bookmark.
local function is_highlight(item)
    return item.drawer and item.pos0 and item.pos1
end

local function wanted_of(ui, item, boxes)
    if not boxes[1] then
        return nil
    end
    return { data = Highlights.data_of(item), shapes = Highlights.shapes(boxes, item.drawer), fill = Highlights.fill(ui, item) }
end

-- Fixed pages: KOReader's highlights of page n (getPageSavedHighlights,
-- which gives each page of a highlight over several pages as a part), with
-- their boxes from the page's text (getPageBoxesFromPositions, as the
-- reader draws them) in note units.
local function fixed_page(ui, page)
    local doc, n = ui.document, page.n
    local k = doc:getNativePageDimensions(n).w / page.w
    local out = {}
    local parts = ui.highlight:getPageSavedHighlights(n) or {}
    for _, part in ipairs(parts) do
        local item = part.parent and ui.annotation.annotations[part.parent] or part
        local boxes = {}
        for _, b in ipairs(doc:getPageBoxesFromPositions(n, part.pos0, part.pos1) or {}) do
            boxes[#boxes + 1] = { b.x / k, b.y / k, b.w / k, b.h / k }
        end
        out[#out + 1] = wanted_of(ui, item, boxes)
    end
    return out
end

-- A flowing book: the highlights that reach onto page n, as the reader
-- finds those of its page (drawXPointerSavedHighlight: KOReader keeps them
-- in book order), on the raw document turned to page n and back. Only the
-- part of a highlight on this page shows.
local function flowing_highlights(ui, cre, page)
    -- Asked for every highlight up to the page: the document remembers.
    local doc = ui.document
    local top = cre:getCurrentPos()
    local bottom = top + page.h
    local out = {}
    for _, item in ipairs(ui.annotation.annotations) do
        if is_highlight(item) then
            if doc:getPosFromXPointer(item.pos0) > bottom then
                break
            end
            -- The bottom of pos1's line; KOReader 2026.07.1 and .2 give
            -- only its top, which their reader goes by too.
            local end_top, __, end_bottom = doc:getPosFromXPointer(item.pos1)
            if (end_bottom or end_top) >= top then
                local boxes = {}
                for _, b in ipairs(cre:getWordBoxesFromPositions(item.pos0, item.pos1, true) or {}) do
                    local y0, y1 = math.max(b.y0, 0), math.min(b.y1, page.h)
                    if y1 > y0 and b.x1 > b.x0 then
                        boxes[#boxes + 1] = { b.x0, y0, b.x1 - b.x0, y1 - y0 }
                    end
                end
                out[#out + 1] = wanted_of(ui, item, boxes)
            end
        end
    end
    return out
end

-- True for a flowing book crengine shows as one long strip (KOReader's
-- scroll mode); false for a book with fixed pages.
function Highlights.scrolls(document)
    return document._view_mode ~= nil and document._view_mode == document.SCROLL_VIEW_MODE
end

-- Puts the raw document in a view mode, `columns` pages side by side, and
-- returns how many there were. Asking for the position settles the switch:
-- crengine renders (it finds the same layout) and goes to the text it last
-- stood at. Left undone, the next gotoPage does that and ends there, on
-- another page than the one asked for.
local function view_as(document, mode, columns)
    local cre = document._document
    cre:setViewMode(mode)
    document._view_mode = mode
    local before = cre:getVisiblePageCount()
    if before ~= columns then
        cre:setVisiblePageCount(columns, false)
    end
    cre:getCurrentPos()
    return before
end

-- Runs fn(cre, ...) with the raw document of a flowing book turned to page
-- n, and turns it back whatever happens. Returns pcall's results. The one
-- place that does so: in scroll mode, where crengine places nothing by
-- pages, it is in page mode for the call, one page wide, and back in scroll
-- mode at the same pixel after it. KOReader hears nothing of either; its
-- own switch (SetViewMode) loses the place and changes the book's settings.
-- flowing_page.lua has it as FlowingPage.on_page; it is here so that this
-- module needs nothing of KOReader's to load.
function Highlights.with_page(document, n, fn, ...)
    local cre = document._document
    local pos = cre:getCurrentPos()
    local columns = Highlights.scrolls(document) and view_as(document, document.PAGE_VIEW_MODE, 1)
    local ok, out = pcall(cre.gotoPage, cre, n)
    if ok then
        ok, out = pcall(fn, cre, ...)
    end
    if columns then
        view_as(document, document.SCROLL_VIEW_MODE, columns)
    end
    cre:gotoPos(pos)
    return ok, out
end

-- Without a highlight in the book there is no trip to the page.
local function flowing_page(ui, page)
    local any
    for _, item in ipairs(ui.annotation.annotations) do
        any = any or is_highlight(item)
    end
    if not any then
        return {}
    end
    local ok, out = Highlights.with_page(ui.document, page.n, function(cre)
        return flowing_highlights(ui, cre, page)
    end)
    if not ok then
        error(out, 0)
    end
    return out
end

-- KOReader's highlights on the page of a page note (`page`, its page
-- block), as reconcile wants them: { data, shapes, fill } in KOReader's
-- order. Empty when the reader keeps none; nil when they could not be
-- read, so that no caller takes a failure for a page without highlights
-- and removes the copy.
function Highlights.on_page(ui, page)
    if not (page and Highlights.supported(ui)) then
        return {}
    end
    local ok, out = pcall(ui.rolling and flowing_page or fixed_page, ui, page)
    if not ok then
        require("logger").warn("kobodraw: cannot read the highlights of page", page.n, out)
        return nil
    end
    return out
end

-- The index of KOReader's annotation with this id, or nil.
function Highlights.index(ui, id)
    for i, item in ipairs(ui.annotation.annotations) do
        if is_highlight(item) and Highlights.id(item) == id then
            return i
        end
    end
    return nil
end

-- True when the reader already has a highlight (anyone's) over the words
-- pos0 to pos1.
function Highlights.taken(ui, pos0, pos1)
    local key = Highlights.key(pos0, pos1)
    for _, item in ipairs(ui.annotation.annotations) do
        if is_highlight(item) and Highlights.key(item.pos0, item.pos1) == key then
            return true
        end
    end
    return false
end

-- Makes a KOReader highlight from the tool's words (find) the way its
-- highlight dialog does (selected_text, saveHighlight, clear). KOReader
-- adds the chapter, the page and the time. Returns the annotation, or nil.
function Highlights.save(ui, found, color)
    local hl = ui.highlight
    hl.selected_text = { text = found.text, pos0 = copy(found.pos0), pos1 = copy(found.pos1),
        pboxes = copy(found.pboxes), drawer = Highlights.DRAWER, color = color }
    local ok, index = pcall(hl.saveHighlight, hl)
    hl.selected_text = nil
    pcall(hl.clear, hl)
    local item = ok and index and ui.annotation.annotations[index]
    if not item then
        require("logger").warn("kobodraw: the highlight was not saved:", ok and "no index" or index)
        return nil
    end
    return item
end

local function changed(ui, item, sign, index)
    local kind = ui.bookmark.getBookmarkType and ui.bookmark.getBookmarkType(item) or "highlight"
    local event = { item, index_modified = sign * index }
    event[kind == "note" and "nb_notes_added" or "nb_highlights_added"] = sign
    ui:handleEvent(require("ui/event"):new("AnnotationsModified", event))
    if ui.view and ui.view.footer then
        ui.view.footer:maybeUpdateFooter()
    end
end

-- Gives KOReader back a highlight a rectangle carries (redo of a new one,
-- undo of Remove highlight), the whole annotation as it was, unless it has
-- it. Returns the annotation, or nil.
function Highlights.restore(ui, d)
    if Highlights.index(ui, Highlights.id(d)) then
        return nil
    end
    local item = Highlights.item_of(d)
    if ui.paging then
        ui.highlight:writePdfAnnotation("save", item)
    end
    local index = ui.annotation:addItem(item)
    changed(ui, item, 1, index)
    return item
end

-- Deletes KOReader's highlight with the id of `d` as its dialog does
-- (deleteHighlight), without asking the reader under the canvas to
-- repaint. Returns true when there was one.
function Highlights.remove(ui, d)
    local i = Highlights.index(ui, Highlights.id(d))
    if not i then
        return false
    end
    ui.highlight:writePdfAnnotation("delete", ui.annotation.annotations[i])
    ui.bookmark:removeItemByIndex(i)
    return true
end

-- Finding the words under a stroke, or between two parentheses.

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

-- How far v lies outside lo..hi.
local function outside(v, lo, hi)
    return math.max(lo - v, v - hi, 0)
end

--[[
The text of a page as both searches ask for it, all in note units:
  at(x, y)      the word nearest a point, { x0, y0, x1, y1 } and what
                before() needs, or nil; the line nearest y counts first
  before(a, b)  true when word a comes before word b in the text
  span(x0, y0, x1, y1)  what find returns for the words from the one at the
                first point to the one at the second
]]
local function flowing_text(cre, page)
    local text = {}
    function text.at(x, y)
        if x < 0 or y < 0 or x >= page.w or y >= page.h then
            return nil
        end
        -- crengine gives a word of the line also from the margin, and in a
        -- gap the word before it or the one after.
        local r = cre:getTextFromPositions(x, y, x, y, false, false)
        if not (r and r.pos0 and has_text(r.text)) then
            return nil
        end
        local best, dy, dx
        for _, w in ipairs(cre:getWordBoxesFromPositions(r.pos0, r.pos1, true) or {}) do
            local wy, wx = outside(y, w.y0, w.y1), outside(x, w.x0, w.x1)
            if not best or wy < dy or (wy == dy and wx < dx) then
                best, dy, dx = w, wy, wx
            end
        end
        return best and { x0 = best.x0, y0 = best.y0, x1 = best.x1, y1 = best.y1, pos0 = r.pos0 } or nil
    end
    function text.before(a, b)
        return cre:compareXPointers(a.pos0, b.pos0) == 1
    end
    function text.span(x0, y0, x1, y1)
        local r = cre:getTextFromPositions(x0, y0, x1, y1, false, false)
        if not (r and r.pos0 and r.pos1 and has_text(r.text)) then
            return nil
        end
        local boxes = {}
        for _, w in ipairs(cre:getWordBoxesFromPositions(r.pos0, r.pos1, true) or {}) do
            boxes[#boxes + 1] = { w.x0, w.y0, w.x1 - w.x0, w.y1 - w.y0 }
        end
        return { text = r.text, pos0 = r.pos0, pos1 = r.pos1, boxes = boxes }
    end
    return text
end

local function fixed_text(ui, page)
    local doc = ui.document
    local lines = doc:getPageTextBoxes(page.n)
    if type(lines) ~= "table" then
        lines = {}
    end
    local k = doc:getNativePageDimensions(page.n).w / page.w
    local text = {}
    function text.at(x, y)
        x, y = x * k, y * k
        local best, dy, dx, on, order
        for li, line in ipairs(lines) do
            local ly = line.y0 and outside(y, line.y0, line.y1)
            if ly and (not best or ly <= dy) then
                for wi, w in ipairs(line) do
                    local wx = outside(x, w.x0, w.x1)
                    if has_text(w.word) and (not best or ly < dy or wx < dx) then
                        -- order: the line and word index as one number.
                        best, dy, dx, on, order = w, ly, wx, line, li * 100000 + wi
                    end
                end
            end
        end
        return best and { x0 = best.x0 / k, y0 = on.y0 / k, x1 = best.x1 / k, y1 = on.y1 / k, order = order } or nil
    end
    function text.before(a, b)
        return a.order < b.order
    end
    function text.span(x0, y0, x1, y1)
        local state = ui.view and ui.view.state or {}
        local function at(x, y)
            return { x = x * k, y = y * k, page = page.n, zoom = state.zoom, rotation = state.rotation }
        end
        local sel = doc:getTextFromPositions(at(x0, y0), at(x1, y1))
        if not (sel and sel.pos0 and sel.pos1 and has_text(sel.text)) then
            return nil
        end
        local boxes = {}
        for _, p in ipairs(sel.pboxes or {}) do
            boxes[#boxes + 1] = { p.x / k, p.y / k, p.w / k, p.h / k }
        end
        return { text = sel.text, pos0 = sel.pos0, pos1 = sel.pos1, pboxes = copy(sel.pboxes), boxes = boxes }
    end
    return text
end

-- What search(text) finds in the text of `page`; nil when crengine fails.
local function in_text(ui, page, search)
    if not ui.rolling then
        return search(fixed_text(ui, page))
    end
    local ok, found = Highlights.with_page(ui.document, page.n, function(cre)
        return search(flowing_text(cre, page))
    end)
    if not ok then
        require("logger").warn("kobodraw: the words to highlight were not found:", found)
        return nil
    end
    return found
end

--[[
The words a stroke went over on `page` (a page note's page block): xs, ys
are its n points in note units. Returns { text, pos0, pos1, pboxes (fixed
pages), boxes } with boxes the line boxes { x, y, w, h } in note units, or
nil when no point of the stroke lies on a word.
]]
function Highlights.find(ui, page, xs, ys, n)
    return in_text(ui, page, function(text)
        -- crengine gives the nearest word: only a point on it counts.
        local i, a, j, b = ends(n, function(m)
            local x, y = xs[m], ys[m]
            local w = text.at(x, y)
            return w and outside(x, w.x0, w.x1) == 0 and outside(y, w.y0, w.y1) == 0 and w or nil
        end)
        if not i then
            return nil
        end
        if text.before(b, a) then
            i, j = j, i
        end
        return text.span(xs[i], ys[i], xs[j], ys[j])
    end)
end

-- The word a parenthesis (ParenMarks.of) stands beside: the first of its
-- line whose middle lies right of "(", or the last whose middle lies left
-- of ")", so a mark that touches the edge of its word still takes it. nil
-- when it is not as high as the line, not on one, or no such word lies
-- within BESIDE line heights.
local function beside(text, mark)
    local w = text.at(mark.x, mark.y)
    local h = w and w.y1 - w.y0
    if not (w and h > 0 and ParenMarks.line_high(mark, h)) then
        return nil
    end
    local way = mark.open and 1 or -1
    -- The word nearest the mark can be the one on its other side: on from
    -- there, in steps smaller than a letter and its space.
    for i = 0, Highlights.BESIDE * 8 do
        w = i == 0 and w or text.at(mark.x + way * i * h / 8, mark.y)
        if w and ((w.x0 + w.x1) / 2 - mark.x) * way > 0 then
            local near = outside(mark.x, w.x0, w.x1) <= Highlights.BESIDE * h
            return near and outside(mark.y, w.y0, w.y1) <= h / 4 and w or nil
        end
    end
    return nil
end

-- The words between the parenthesis `mark` and the nearest in reading
-- order of `others`, all of the other kind: what find returns, with that
-- one as `partner`. nil when no word lies between it and any of them.
local function between(text, mark, others)
    local word = beside(text, mark)
    local first, last, partner
    for _, other in ipairs(word and others or {}) do
        local w = beside(text, other)
        local a, b = word, w
        if not mark.open then
            a, b = w, word
        end
        if w and not text.before(b, a) and (not partner or text.before(first, a) or text.before(b, last)) then
            first, last, partner = a, b, other
        end
    end
    if not partner then
        return nil
    end
    local found = text.span((first.x0 + first.x1) / 2, (first.y0 + first.y1) / 2,
        (last.x0 + last.x1) / 2, (last.y0 + last.y1) / 2)
    if found then
        found.partner = partner
    end
    return found
end

-- The words the stroke `el` of the note closes a pair of parentheses
-- around, as between returns them, or nil.
local function closed_pair(ui, note, el)
    local mark = ParenMarks.of(el)
    if not mark then
        return nil
    end
    local others = {}
    for _, e in ipairs(note.elements) do
        local other = ParenMarks.of(e)
        if other and other.open ~= mark.open then
            others[#others + 1] = other
        end
    end
    local found = others[1] and in_text(ui, note.page, function(text)
        return between(text, mark, others)
    end)
    return found and found.boxes[1] and not Highlights.taken(ui, found.pos0, found.pos1) and found or nil
end

--[[
The one place that decides whether the stroke `el`, which the pen just
wrote into the page note `note`, closes a pair of parentheses, for the ink
on the page in the reader (page_ink.lua) and in the canvas
(canvas_highlight.lua). Its partner is the nearest one of the other kind
among the strokes of the note, whenever and wherever that was written. The
words between them are saved as a KOReader highlight in the pen's colour.
Returns the annotation, the words (as find) and the two strokes, which the
caller takes out of the note. nil, and all ink stays, when it is no
parenthesis, has no partner or no words, when the words have this highlight
already, and when anything fails.
]]
function Highlights.parentheses(ui, note, el)
    local ok, found = pcall(closed_pair, ui, note, el)
    if not ok then
        require("logger").warn("kobodraw: no words between the parentheses:", found)
        return nil
    end
    local item = found and Highlights.save(ui, found, Highlights.color_name(el.strokeColor))
    if not item then
        return nil
    end
    return item, found, { el, found.partner.el }
end

return Highlights
