local T = require("helper")
local Highlights = require("kobodraw.highlights")
local Ink = require("kobodraw.ink")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

-- KOReader's BlitBuffer.HIGHLIGHT_COLORS, as base/ffi/blitbuffer.lua has
-- them (the unit tests have no BlitBuffer).
local COLORS = {
    red = "#FF3300", orange = "#FF8800", yellow = "#FFFF33", green = "#00AA66",
    olive = "#88FF77", cyan = "#00FFEE", blue = "#0066FF", purple = "#EE00FF",
}
local real_colors = Highlights.colors
Highlights.colors = function() return COLORS end

local function clock() return 1762700500123 end

local function new_note()
    return Ink.new_note{ id = "20261218-101010-abcd", name = "p. 3", created = 1762700000,
        updated = 1762700000, clock = clock }
end

local function seq(list)
    local i = 0
    return function() i = i + 1 return list[(i - 1) % #list + 1] end
end

-- A KOReader annotation of a highlight.
local function item(pos0, pos1, extra)
    local it = { pos0 = pos0, pos1 = pos1, text = "words", drawer = "lighten", color = "yellow",
        datetime = "2026-12-18 10:00:00", chapter = "One", page = 3 }
    for k, v in pairs(extra or {}) do
        it[k] = v
    end
    return it
end

-- What on_page gives for an annotation over line boxes.
local function want(it, boxes)
    return { data = Highlights.data_of(it), shapes = Highlights.shapes(boxes or { { 10, 20, 100, 12 }, { 10, 40, 60, 12 } },
        it.drawer), fill = Highlights.hex(it.color, it.drawer) }
end

-- The copy of `wanted` put into a note quietly, as Canvas:show_highlights does.
local function show(note, wanted)
    local removed, added = Highlights.reconcile(note, wanted, clock(), seq({ 3, 7, 11, 13 }))
    note:apply_quiet(Ink.change(removed, {}))
    note:apply_quiet(Ink.change({}, added, false, Highlights.place(note)))
    return removed, added
end

T.case("the pen's colour picks the nearest KOReader highlight colour, black and grey give yellow", function()
    T.eq(Highlights.color_name("#1e1e1e"), "yellow")
    T.eq(Highlights.color_name("#868e96"), "yellow")
    T.eq(Highlights.color_name("#e03131"), "red")
    T.eq(Highlights.color_name("#1971c2"), "blue")
    T.eq(Highlights.color_name("#2f9e44"), "green")
    T.eq(Highlights.color_name("#ffec99"), "yellow")
    T.eq(Highlights.color_name("transparent"), "yellow")
    T.eq(Highlights.color_name(nil), "yellow")
    T.eq(Highlights.hex("blue", "lighten"), "#0066FF")
    -- KOReader's gray, and a name it does not know, show as its gray.
    T.eq(Highlights.hex("gray", "lighten"), Highlights.GRAY_FILL)
    T.eq(Highlights.hex("gray", "underscore"), Highlights.GRAY_LINE)
    T.eq(Highlights.hex(nil, "strikeout"), Highlights.GRAY_LINE)
    -- The owner's own colour codes in the reader come first.
    T.eq(Highlights.hex("blue", "lighten", function(n) return n == "blue" and "#123abc" or nil end), "#123ABC")
end)

T.case("each of KOReader's four styles shows: lighten and invert a fill, underline and strikeout a line", function()
    local boxes = { { 10, 20, 100, 24 } }
    T.same(Highlights.shapes(boxes, "lighten"), { { 10, 20, 100, 24 } })
    T.same(Highlights.shapes(boxes, "invert"), { { 10, 20, 100, 24 } })
    T.same(Highlights.shapes(boxes, "underscore"), { { 10, 42, 100, 2 } })
    T.same(Highlights.shapes(boxes, "strikeout"), { { 10, 31, 100, 2 } })
    T.same(Highlights.shapes({ { 0, 0, 50, 120 } }, "underscore"), { { 0, 110, 50, 10 } }, "a twelfth of a tall line")
    local note = new_note()
    local line = Highlights.rectangles(note, Highlights.shapes(boxes, "underscore"), item("a", "b", { drawer = "underscore" }),
        "#FF3300", clock())
    T.eq(line[1].opacity, 100, "a line is solid on the Mac")
end)

T.case("a highlight is one locked group of filled rectangles without outline, under the ink, carrying the annotation", function()
    local note = new_note()
    local ink = X.freedraw(note:next_id("freedraw"), "#1e1e1e", 2, { 0, 50 }, { 0, 50 }, { 0.5, 0.5 }, 1, clock())
    note:apply(Ink.change({}, { ink }))
    local it = item("/p[1].0", "/p[2].5", { color = "green", note = "my thoughts" })
    local removed, els = show(note, { want(it) })
    T.same(removed, {})
    T.eq(#els, 2)
    T.eq(note.elements[1], els[1], "the first rectangle is at the bottom")
    T.eq(note.elements[2], els[2])
    T.eq(note.elements[3], ink, "the ink stays on top")
    for _, el in ipairs(els) do
        T.eq(el.type, "rectangle")
        T.eq(el.strokeColor, "transparent")
        T.eq(el.backgroundColor, "#00AA66")
        T.eq(el.fillStyle, "solid")
        T.eq(el.opacity, Highlights.OPACITY)
        T.eq(el.locked, true)
        T.eq(#el.groupIds, 1)
        T.eq(el.groupIds[1], els[1].groupIds[1])
        T.same(Highlights.data(el), Highlights.data_of(it))
        T.eq(Highlights.data(el).note, "my thoughts")
        T.truthy(Highlights.is(el))
        T.eq(el.customData.kobodraw, true)
        T.eq(Ink.validate_element(el), true)
    end
    T.same({ els[1].x, els[1].y, els[1].width, els[1].height }, { 10, 20, 100, 12 })
    T.falsy(Highlights.is(ink))
    T.same(Highlights.ids(note), { [els[1].id] = true, [els[2].id] = true })
    T.eq(Highlights.ids(new_note()), nil)
    local b = Highlights.box(note, els)
    T.truthy(b[1] <= 10 and b[2] <= 20 and b[3] >= 110 and b[4] >= 52 and b[3] < 112, "the box around both")
    T.eq(note:can_undo(), true, "only the ink is an undo step")
    note:undo()
    T.eq(#note.elements, 2, "undo took the ink, the copy stays")
    T.eq(note:can_undo(), false)
end)

T.case("identity: the words and the time; page points are rounded", function()
    T.eq(Highlights.key("/a.0", "/b.3"), "/a.0|/b.3")
    local a = Highlights.key({ x = 10.01, y = 20, page = 2 }, { x = 30, y = 40.04, page = 2 })
    local b = Highlights.key({ x = 10.0, y = 20.0, page = 2, zoom = 1.5 }, { x = 30.0, y = 40.0, page = 2 })
    T.eq(a, b)
    T.truthy(Highlights.key({ x = 10, y = 20, page = 3 }, { x = 30, y = 40, page = 3 }) ~= b, "another page")
    T.eq(Highlights.id(item("/a", "/b")), "/a|/b|2026-12-18 10:00:00")
end)

T.case("the whole annotation goes into the note file and comes back the same", function()
    local it = setmetatable(item({ x = 1, y = 2, page = 4 }, { x = 9, y = 2, page = 5 }, {
        note = "my thoughts", pboxes = { { x = 1, y = 1, w = 8, h = 3 } }, epubcfi = "x", datetime_updated = "later",
        ext = { [4] = { pos0 = { x = 1, y = 2, page = 4 }, pos1 = { x = 5, y = 2, page = 4 }, pboxes = {} },
            [5] = { pos0 = { x = 1, y = 1, page = 5 }, pos1 = { x = 9, y = 2, page = 5 }, pboxes = {} } } }), {})
    local d = Highlights.data_of(it)
    T.eq(getmetatable(d), nil)
    T.eq(#d.ext, 2)
    T.eq(d.ext[1].ext_page, 4)
    -- Through the file and back.
    local back = Highlights.item_of(codec.decode(codec.encode(d)))
    local want_back = {}
    for k, v in pairs(it) do want_back[k] = v end
    T.same(back, want_back)
    T.eq(back.ext[5].pos1.x, 9)
end)

T.case("showing a page: KOReader's highlights come, go and change in the copy, never as an undo step", function()
    local note = new_note()
    local a, b = item("/p[1].0", "/p[1].9"), item("/p[2].0", "/p[2].4", { datetime = "2026-12-18 10:05:00" })
    show(note, { want(a), want(b) })
    T.eq(#note.elements, 4)
    T.eq(note:can_undo(), false)
    T.eq(note:is_empty(), true, "a copy alone is no note")
    -- The same again changes nothing (also after the file and back).
    local again = Ink.note_from_table(codec.decode(codec.encode(note:to_table())), clock)
    local removed, added = Highlights.reconcile(again, { want(a), want(b) }, clock())
    T.same({ #removed, #added }, { 0, 0 })
    -- b's colour changed in the reader: new rectangles in the same group.
    local group = note.elements[3].groupIds[1]
    local red = item("/p[2].0", "/p[2].4", { datetime = "2026-12-18 10:05:00", color = "red" })
    removed, added = show(note, { want(a), want(red) })
    T.eq(#removed, 2)
    T.eq(#added, 2)
    T.eq(added[1].groupIds[1], group)
    T.eq(added[1].backgroundColor, "#FF3300")
    -- b's end moved in the reader (KOReader keeps its time): the same group.
    local moved = item("/p[2].0", "/p[2].9", { datetime = "2026-12-18 10:05:00", color = "red" })
    removed, added = show(note, { want(a), want(moved) })
    T.eq(added[1].groupIds[1], group)
    T.eq(Highlights.data(added[1]).pos1, "/p[2].9")
    -- a deleted in the reader.
    removed = show(note, { want(moved) })
    T.eq(#removed, 2)
    T.eq(Highlights.data(removed[1]).pos1, "/p[1].9")
    T.eq(#note.elements, 2)
    T.eq(note:can_undo(), false)
end)

T.case("two highlights with the same start, and overlapping ones, are each their own group", function()
    local note = new_note()
    local s1 = item("/p[1].0", "/p[1].5")
    local s2 = item("/p[1].0", "/p[1].9", { datetime = "2026-12-18 10:01:00" })
    local over = item("/p[1].3", "/p[2].2", { datetime = "2026-12-18 10:02:00", color = "blue" })
    -- The same words twice (KOReader allows it): told apart by the time.
    local twin = item("/p[1].0", "/p[1].5", { datetime = "2026-12-18 10:03:00", drawer = "underscore" })
    show(note, { want(s1), want(s2), want(over), want(twin) })
    local groups, order = Highlights.groups(note)
    T.eq(#order, 4)
    for _, id in ipairs(order) do
        T.eq(#groups[id].els, 2)
    end
    T.eq(groups[Highlights.id(twin)].els[1].height, 2, "the underline")
    -- One of the two with the same start goes: the other stays as it is.
    local keep = groups[Highlights.id(s2)].els[1]
    local removed = show(note, { want(s2), want(over), want(twin) })
    T.eq(#removed, 2)
    T.eq(Highlights.id(Highlights.data(removed[1])), Highlights.id(s1))
    T.truthy(note.by_id[keep.id], "s2's rectangles are the same ones")
end)

T.case("Clear and is_empty leave the page's highlights alone; ink makes a note", function()
    local note = new_note()
    show(note, { want(item("/a", "/b")) })
    local ink = X.freedraw(note:next_id("freedraw"), "#1e1e1e", 2, { 0, 50 }, { 0, 50 }, { 0.5, 0.5 }, 1, clock())
    note:apply(Ink.change({}, { ink }))
    T.eq(note:is_empty(), false)
    T.eq(note:summary().empty, false)
    local change = note:clear()
    T.same(change.removed, { ink })
    T.eq(#note.elements, 2)
    T.eq(note:is_empty(), true)
    T.eq(note:summary().empty, true)
end)

-- A reader with KOReader's highlight, annotation and bookmark modules, as
-- far as highlights.lua uses them.
local function reader(rolling)
    local ui = { document = { configurable = {} }, annotation = { annotations = {} }, bookmark = {}, events = {},
        view = { highlight = { saved_color = "yellow" } } }
    if rolling then ui.rolling = {} else ui.paging = {} end
    local hl = { cleared = 0, writes = {} }
    function hl:saveHighlight()
        local s = self.selected_text
        local it = { pos0 = s.pos0, pos1 = s.pos1, text = s.text, drawer = s.drawer, color = s.color,
            datetime = s.datetime or "2026-12-18 11:11:11", chapter = "Ch", page = rolling and s.pos0 or s.pos0.page,
            pboxes = s.pboxes }
        table.insert(ui.annotation.annotations, it)
        return #ui.annotation.annotations
    end
    function hl:clear() self.cleared = self.cleared + 1 end
    function hl:writePdfAnnotation(action, it) self.writes[#self.writes + 1] = { action, it } end
    function ui.bookmark:removeItemByIndex(i) table.remove(ui.annotation.annotations, i) end
    function ui.bookmark.getBookmarkType(it) return it.note and "note" or "highlight" end
    function ui.annotation:addItem(it)
        table.insert(self.annotations, it)
        return #self.annotations
    end
    function ui:handleEvent(ev) self.events[#self.events + 1] = ev end
    ui.highlight = hl
    return ui
end

T.case("KOReader's highlight: made the way its dialog makes one, deleted and given back whole", function()
    package.loaded["ui/event"] = package.loaded["ui/event"] or { new = function(_, name, args) return { name = name, args = args } end }
    local ui = reader(false)
    local own = item({ x = 1, y = 2, page = 3 }, { x = 5, y = 2, page = 3 }, { note = "typed in KOReader" })
    table.insert(ui.annotation.annotations, own)
    local pos0 = { x = 10, y = 20, page = 3 }
    local it = Highlights.save(ui, { text = "two words", pos0 = pos0, pos1 = { x = 40, y = 20, page = 3 },
        pboxes = { { x = 10, y = 18, w = 30, h = 6 } } }, "red")
    T.eq(it.text, "two words")
    T.eq(it.drawer, "lighten")
    T.eq(it.color, "red")
    T.truthy(it.pos0 ~= pos0 and it.pos0.x == 10, "a copy of the position")
    T.eq(ui.highlight.selected_text, nil)
    T.eq(ui.highlight.cleared, 1)
    T.truthy(Highlights.taken(ui, own.pos0, own.pos1), "a hand-made one counts as taken")
    T.falsy(Highlights.taken(ui, own.pos0, it.pos1))
    -- Removed (Remove highlight in the canvas): by its identity only.
    local d = Highlights.data_of(own)
    local other_time = Highlights.data_of(own)
    other_time.datetime = "1999-01-01 00:00:00"
    T.falsy(Highlights.remove(ui, other_time), "the same words of another time are another highlight")
    T.truthy(Highlights.remove(ui, d))
    T.same(ui.annotation.annotations, { it })
    T.eq(ui.highlight.writes[1][1], "delete")
    T.falsy(Highlights.remove(ui, d), "only once")
    -- Undo gives it back whole, with the note typed on it, once.
    local back = Highlights.restore(ui, codec.decode(codec.encode(d)))
    T.eq(back.note, "typed in KOReader")
    T.eq(back.datetime, own.datetime)
    T.eq(#ui.annotation.annotations, 2)
    T.eq(ui.highlight.writes[2][1], "save")
    local ev = ui.events[#ui.events]
    T.eq(ev.name, "AnnotationsModified")
    T.eq(ev.args.nb_notes_added, 1)
    T.eq(Highlights.restore(ui, d), nil, "not twice")
    T.eq(#ui.annotation.annotations, 2)
end)

T.case("a reader without highlights, or a reflowed PDF, takes none", function()
    local ui = reader(false)
    T.truthy(Highlights.supported(ui))
    ui.document.configurable.text_wrap = 1
    T.falsy(Highlights.supported(ui))
    T.same(Highlights.on_page(ui, { n = 1, w = 600, h = 800 }), {})
    local bare = reader(true)
    bare.annotation = nil
    T.falsy(Highlights.supported(bare))
    T.same(Highlights.on_page(bare, { n = 1, w = 600, h = 800 }), {})
    T.falsy(Highlights.supported(nil))
end)

T.case("fixed pages: the page's highlights as the reader draws them; a part of one over two pages carries all of it", function()
    local ui = reader(false)
    local whole = item({ x = 1, y = 2, page = 4 }, { x = 9, y = 2, page = 5 }, { ext = {} })
    local mine = item({ x = 3, y = 3, page = 4 }, { x = 6, y = 3, page = 4 }, { drawer = "strikeout", color = "blue" })
    ui.annotation.annotations = { whole, mine }
    ui.highlight.getPageSavedHighlights = function(_, n)
        T.eq(n, 4)
        return { { pos0 = { x = 1, y = 2, page = 4 }, pos1 = { x = 5, y = 2, page = 4 }, parent = 1, drawer = "lighten" }, mine }
    end
    ui.highlight.getHighlightColorCode = function(_, name) return COLORS[name] end
    ui.document.getNativePageDimensions = function() return { w = 300, h = 400 } end
    ui.document.getPageBoxesFromPositions = function(_, n, p0, p1)
        return { { x = p0.x * 10, y = p0.y * 10, w = 30, h = 12 } }
    end
    local out = Highlights.on_page(ui, { n = 4, w = 600, h = 800 })
    T.eq(#out, 2)
    T.same(out[1].data, Highlights.data_of(whole), "the whole highlight")
    T.same(out[1].shapes, { { 20, 40, 60, 24 } }, "note units: twice the page's")
    T.eq(out[1].fill, "#FFFF33")
    T.same(out[2].shapes, { { 60, 60 + 11, 60, 2 } })
    T.eq(out[2].fill, "#0066FF")
end)

T.case("with_page in scroll mode: page mode and one page wide for the call, calls inside it too, and all back at the same place, also after an error", function()
    local calls, mode, pos, columns = {}, 0, 777, 2
    local cre = {}
    function cre:getCurrentPos() calls[#calls + 1] = "at" return pos end
    function cre:gotoPage(n) calls[#calls + 1] = "page" pos = mode * n * 100 end
    function cre:gotoPos(p) calls[#calls + 1] = "pos" pos = p end
    function cre:setViewMode(m) calls[#calls + 1] = "mode" .. m mode = m end
    function cre:getVisiblePageCount() return mode == 1 and columns or 1 end
    function cre:setVisiblePageCount(n) calls[#calls + 1] = "columns" .. n columns = n end
    local doc = { _document = cre, _view_mode = 0, SCROLL_VIEW_MODE = 0, PAGE_VIEW_MODE = 1 }
    local ok, out = Highlights.with_page(doc, 3, function(c, extra)
        T.same({ mode, pos, columns, extra }, { 1, 300, 1, "more" })
        Highlights.with_page(doc, 5, function() T.eq(pos, 500) end)
        T.same({ mode, pos }, { 1, 300 }, "a call inside goes back to the page")
        return "found"
    end, "more")
    T.same({ ok, out }, { true, "found" })
    T.same({ mode, pos, columns, doc._view_mode }, { 0, 777, 2, 0 })
    T.same(calls, { "at", "mode1", "columns1", "at", "page", "at", "page", "pos", "mode0", "columns2", "at", "pos" },
        "each switch settled before a goto")
    ok, out = Highlights.with_page(doc, 3, function() error("broken", 0) end)
    T.same({ ok, out }, { false, "broken" })
    T.same({ mode, pos, columns, doc._view_mode }, { 0, 777, 2, 0 })
    T.falsy(Highlights.scrolls({}), "a book with fixed pages")
end)

T.case("a flowing book: the highlights that reach onto the page, the part on it; one over a page break shows on both", function()
    local ui = reader(true)
    -- Pages of 800 units; the raw document turns to page n at y 800 * (n - 1).
    local cur = 0
    local cre = {}
    function cre:getCurrentPos() return cur end
    function cre:gotoPage(n) cur = 800 * (n - 1) end
    function cre:gotoPos(p) cur = p end
    -- An xpointer "/y<doc y>": its rect is 20 high.
    local function y_of(xp) return tonumber(xp:match("/y(%d+)")) end
    function cre:getPosFromXPointer(xp) local y = y_of(xp) return y, 0, y + 20 end
    function cre:getWordBoxesFromPositions(p0, p1)
        local out = {}
        for y = y_of(p0), y_of(p1), 20 do
            out[#out + 1] = { x0 = 10, y0 = y - cur, x1 = 200, y1 = y - cur + 20 }
        end
        return out
    end
    ui.document._document = cre
    function ui.document:getPosFromXPointer(xp) return cre:getPosFromXPointer(xp) end
    local before = item("/y100", "/y140", { datetime = "a" })
    local over_break = item("/y760", "/y820", { datetime = "b" })
    local after = item("/y1700", "/y1720", { datetime = "c" })
    ui.annotation.annotations = { before, over_break, { pos0 = "/y900", page = "/y900" }, after }
    cur = 4321
    local p2 = Highlights.on_page(ui, { n = 2, w = 600, h = 800 })
    T.eq(cur, 4321, "the reader's page is back")
    T.eq(#p2, 1)
    T.same(p2[1].data, Highlights.data_of(over_break))
    T.same(p2[1].shapes, { { 10, 0, 190, 20 }, { 10, 20, 190, 20 } }, "its lines on page 2 only")
    local p1 = Highlights.on_page(ui, { n = 1, w = 600, h = 800 })
    T.eq(#p1, 2)
    T.same(p1[2].shapes, { { 10, 760, 190, 20 }, { 10, 780, 190, 20 } }, "its lines on page 1")
    -- Removing it from either page removes it from KOReader: both copies
    -- carry the same identity.
    T.eq(Highlights.id(p1[2].data), Highlights.id(p2[1].data))
    -- Only a bookmark left: nothing to turn to the page for.
    ui.annotation.annotations = { { pos0 = "/y900", page = "/y900" } }
    function cre:gotoPage() error("a trip to the page") end
    T.same(Highlights.on_page(ui, { n = 2, w = 600, h = 800 }), {})
end)

T.case("PDF: the words from the first point on a word to the last, in reading order, from the text layer", function()
    -- fake_document.lua draws with BlitBuffer, which this test does not
    -- need: a stand-in only while it loads.
    local had = package.loaded["ffi/blitbuffer"]
    package.loaded["ffi/blitbuffer"] = had or {}
    local FakeDocument = dofile(debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]+$") .. "/fake_document.lua")
    package.loaded["ffi/blitbuffer"] = had
    local ui = reader(false)
    local doc = { getPageTextBoxes = function() return FakeDocument.text_lines() end,
        getNativePageDimensions = function() return { w = 300, h = 420 } end,
        getTextFromPositions = function(_, p0, p1) return FakeDocument.text_between(p0, p1) end }
    ui.document = doc
    ui.view = { state = { zoom = 1.5, rotation = 0 } }
    -- The note's page is 600 wide: twice the page's points.
    local page = { n = 4, w = 600, h = 840 }
    -- From the margin, over the first two words of the first line, right
    -- to left, ending in the margin again (note units).
    local xs = { 590, 300, 200, 60, 10 }
    local ys = { 70, 70, 70, 70, 70 }
    local found = Highlights.find(ui, page, xs, ys, #xs)
    T.eq(found.text, "0.0 0.1")
    T.same(found.pos0, { x = 30, y = 35, page = 4, zoom = 1.5, rotation = 0 }, "the first word in reading order")
    T.eq(found.pos1.x, 100)
    T.same(found.boxes, { { 40, 60, 240, 20 } })
    T.same(found.pboxes, { { x = 20, y = 30, w = 120, h = 10 } })
    -- Across lines.
    found = Highlights.find(ui, page, { 200, 100 }, { 70, 130 }, 2)
    T.eq(found.text, "0.1 0.2 0.3 1.0")
    T.eq(#found.boxes, 2)
    -- Between two parentheses. Words are 100 wide from x 40 on, one each
    -- 140, lines 20 high from y 60 on, one each 60 (note units).
    local X = require("kobodraw.excalidraw")
    local note = { page = page, elements = {} }
    local function mark(kind, x, y, h)
        local pts, mxs, mys, ps = T.paren(kind, x, y, h or 26), {}, {}, {}
        for i = 1, #pts, 2 do
            mxs[#mxs + 1], mys[#mys + 1], ps[#ps + 1] = pts[i], pts[i + 1], 0.5
        end
        local el = X.freedraw("m" .. #note.elements, "#1e1e1e", 2, mxs, mys, ps, 1, 1000)
        note.elements[#note.elements + 1] = el
        return el
    end
    local saved
    ui.annotation.annotations = {}
    ui.highlight = { clear = function() end, saveHighlight = function(hl)
        saved = hl.selected_text
        ui.annotation.annotations[1] = { text = saved.text, pos0 = saved.pos0, pos1 = saved.pos1, drawer = "lighten" }
        return 1
    end }
    local function pair(list)
        note.elements, saved = {}, nil
        local el
        for _, m in ipairs(list) do el = mark(m[1], m[2], m[3], m[4]) end
        local item, words, marks = Highlights.parentheses(ui, note, el)
        ui.annotation.annotations = {}
        return item and item.text, marks, words
    end
    local text, marks, words = pair{ { "(", 172, 70 }, { ")", 428, 70 } }
    T.eq(text, "0.1 0.2")
    T.eq(marks[1], note.elements[2], "the stroke that lifted")
    T.eq(marks[2], note.elements[1], "and its partner")
    T.same(words.boxes, { { 180, 60, 240, 20 } })
    T.eq(pair{ { ")", 428, 70 }, { "(", 172, 70 } }, "0.1 0.2", "in either order")
    T.eq(pair{ { "(", 185, 70 }, { ")", 415, 70 } }, "0.1 0.2", "over the edges of the words")
    T.eq(pair{ { "(", 30, 70 }, { ")", 150, 130 } }, "0.0 0.1 0.2 0.3 1.0", "over lines, from the margin")
    T.eq(pair{ { "(", 30, 70 }, { "(", 172, 130 }, { ")", 428, 130 } }, "1.1 1.2", "the nearest partner")
    T.eq(pair{ { ")", 150, 70 }, { ")", 428, 70 }, { "(", 30, 70 } }, "0.0", "the nearest partner, the ( last")
    for name, list in pairs({
        ["alone"] = { { "(", 172, 70 } },
        ["two of a kind"] = { { "(", 172, 70 }, { "(", 312, 70 } },
        ["the wrong way round"] = { { ")", 172, 70 }, { "(", 312, 70 } },
        ["no word between"] = { { "(", 168, 70 }, { ")", 174, 70 } },
        ["too high"] = { { "(", 172, 70, 80 }, { ")", 428, 70 } },
        ["between two lines"] = { { "(", 172, 100 }, { ")", 428, 100 } },
        ["far below the text"] = { { "(", 172, 800 }, { ")", 428, 800 } },
        ["in the far margins, facing away"] = { { ")", 20, 70 }, { "(", 580, 70 } },
    }) do
        T.eq(pair(list), nil, name)
        T.eq(saved, nil, name .. ": nothing saved")
    end
    -- The words have this highlight already.
    local a = Highlights.find(ui, page, { 230, 370 }, { 70, 70 }, 2)
    ui.annotation.annotations = { { drawer = "lighten", pos0 = a.pos0, pos1 = a.pos1 } }
    T.eq(pair{ { "(", 172, 70 }, { ")", 428, 70 } }, nil, "no second highlight")
    -- KOReader fails: nothing, no error.
    ui.highlight.saveHighlight = function() error("not kept") end
    T.eq(pair{ { "(", 172, 70 }, { ")", 428, 70 } }, nil)
    -- Only margins.
    T.eq(Highlights.find(ui, page, { 5, 590 }, { 70, 70 }, 2), nil)
    -- A scan without a text layer.
    doc.getPageTextBoxes = function() return {} end
    T.eq(Highlights.find(ui, page, xs, ys, #xs), nil)
end)

Highlights.colors = real_colors
