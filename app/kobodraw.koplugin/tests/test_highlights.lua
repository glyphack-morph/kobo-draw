local T = require("helper")
local Highlights = require("kobodraw.highlights")
local Ink = require("kobodraw.ink")
local X = require("kobodraw.excalidraw")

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

-- A highlight's rectangles added to a note the way the tool adds them.
local function add(note, pos0, pos1, boxes, color)
    local data = { text = "words", pos0 = pos0, pos1 = pos1, chapter = "One", page = 3,
        datetime = "2026-12-18 10:00:00", color = color or "yellow" }
    local els = Highlights.rectangles(note, boxes or { { 10, 20, 100, 12 }, { 10, 40, 60, 12 } }, data, clock(),
        seq({ 3, 7, 11 }))
    note:apply(Ink.change({}, els, false, 1))
    return els, data
end

local function item(pos0, pos1, mark, extra)
    local it = { pos0 = pos0, pos1 = pos1, text = "words", [Highlights.MARK] = mark }
    for k, v in pairs(extra or {}) do
        it[k] = v
    end
    return it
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
    T.eq(Highlights.hex("blue"), "#0066FF")
    T.eq(Highlights.hex("nonsense"), "#FFFF33")
end)

T.case("a highlight is one locked group of filled rectangles without outline, under the ink, carrying its data", function()
    local note = new_note()
    local ink = X.freedraw(note:next_id("freedraw"), "#1e1e1e", 2, { 0, 50 }, { 0, 50 }, { 0.5, 0.5 }, 1, clock())
    note:apply(Ink.change({}, { ink }))
    local els, data = add(note, "/p[1].0", "/p[2].5", nil, "green")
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
        T.eq(Highlights.data(el), data)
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
end)

T.case("groups and annotations match by pos0 and pos1; page points are rounded", function()
    T.eq(Highlights.key("/a.0", "/b.3"), "/a.0|/b.3")
    local a = Highlights.key({ x = 10.01, y = 20, page = 2 }, { x = 30, y = 40.04, page = 2 })
    local b = Highlights.key({ x = 10.0, y = 20.0, page = 2, zoom = 1.5 }, { x = 30.0, y = 40.0, page = 2 })
    T.eq(a, b)
    T.truthy(Highlights.key({ x = 10, y = 20, page = 3 }, { x = 30, y = 40, page = 3 }) ~= b, "another page")
    local note = new_note()
    add(note, "/p[1].0", "/p[1].9")
    add(note, "/p[1].0", "/p[3].4")
    local g = Highlights.groups(note)
    T.same(T.keys(g), { "/p[1].0|/p[1].9", "/p[1].0|/p[3].4" })
    T.eq(#g["/p[1].0|/p[1].9"].els, 2)
end)

T.case("while the note is the truth: a group that went takes its annotation, one that came back gets one", function()
    local note = new_note()
    add(note, "A", "B")
    local mine = item("A", "B", note.id)
    local gone = item("C", "D", note.id)
    local p = Highlights.plan(Highlights.groups(note), { mine, gone }, { ["A|B"] = true, ["C|D"] = true })
    T.same(p.delete, { gone })
    T.same(p.create, {})
    T.same(p.known, { ["A|B"] = true })
    -- Redo: the group is back, its annotation is not.
    add(note, "C", "D")
    p = Highlights.plan(Highlights.groups(note), { mine }, p.known)
    T.same(p.delete, {})
    T.eq(#p.create, 1)
    T.eq(p.create[1].pos0, "C")
    T.same(p.known, { ["A|B"] = true, ["C|D"] = true })
end)

T.case("an annotation whose group the note never had, or with a note written on it, is never deleted", function()
    local note = new_note()
    -- Changed in KOReader so it covers other words: its key is new.
    local moved = item("A", "Z", note.id)
    local with_note = item("C", "D", note.id, { note = "my thoughts" })
    local p = Highlights.plan(Highlights.groups(note), { moved, with_note }, { ["A|B"] = true, ["C|D"] = true })
    T.same(p.delete, {})
    -- A colour changed or a note added in KOReader keeps the match.
    add(note, "C", "D")
    local recoloured = item("C", "D", note.id, { color = "red", note = "later" })
    p = Highlights.plan(Highlights.groups(note), { recoloured }, { ["C|D"] = true })
    T.same(p.delete, {})
    T.same(p.create, {})
end)

T.case("when the note opens, groups without an annotation leave it; two with the same start are told apart", function()
    local note = new_note()
    local a = add(note, "S", "E1")
    local b = add(note, "S", "E2")
    local gone = Highlights.missing(Highlights.groups(note), { item("S", "E1", note.id) })
    T.same(gone, b)
    T.same(Highlights.missing(Highlights.groups(note), { item("S", "E1", note.id), item("S", "E2", note.id) }), {})
    T.eq(#Highlights.missing(Highlights.groups(note), {}), #a + #b)
end)

-- A reader with KOReader's highlight, annotation and bookmark modules, as
-- far as highlights.lua uses them.
local function reader(rolling)
    local ui = { document = { configurable = {} }, annotation = { annotations = {} }, bookmark = {}, events = {} }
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
    ui.highlight = hl
    return ui
end

T.case("KOReader's highlight is saved the way its dialog saves one, marked, and deleted without a repaint", function()
    local ui = reader(false)
    local own = { pos0 = { x = 1, y = 2, page = 3 }, pos1 = { x = 5, y = 2, page = 3 }, text = "mine" }
    table.insert(ui.annotation.annotations, own)
    local pos0 = { x = 10, y = 20, page = 3 }
    local it = Highlights.save(ui, { text = "two words", pos0 = pos0, pos1 = { x = 40, y = 20, page = 3 },
        pboxes = { { x = 10, y = 18, w = 30, h = 6 } }, color = "red" }, "note-1")
    T.eq(it.text, "two words")
    T.eq(it.drawer, "lighten")
    T.eq(it.color, "red")
    T.eq(it[Highlights.MARK], "note-1")
    T.truthy(it.pos0 ~= pos0 and it.pos0.x == 10, "a copy of the position")
    T.eq(ui.highlight.selected_text, nil)
    T.eq(ui.highlight.cleared, 1)
    T.same(Highlights.items(ui, "note-1"), { it })
    T.same(Highlights.items(ui, "note-2"), {})
    T.truthy(Highlights.taken(ui, Highlights.key(own.pos0, own.pos1)), "a hand-made one counts as taken")
    local d = Highlights.data_of(it)
    T.same(d, { text = "two words", pos0 = it.pos0, pos1 = it.pos1, chapter = "Ch", page = 3,
        datetime = "2026-12-18 11:11:11", color = "red", pboxes = it.pboxes })
    T.truthy(d.pos0 ~= it.pos0, "plain copies")
    T.truthy(Highlights.remove(ui, it))
    T.same(ui.annotation.annotations, { own })
    T.eq(ui.highlight.writes[1][1], "delete")
    T.falsy(Highlights.remove(ui, it), "only once")
end)

T.case("a reader without highlights, or a reflowed PDF, takes none", function()
    local ui = reader(false)
    T.truthy(Highlights.supported(ui))
    ui.document.configurable.text_wrap = 1
    T.falsy(Highlights.supported(ui))
    T.eq(Highlights.items(ui, "n"), nil)
    local bare = reader(true)
    bare.annotation = nil
    T.falsy(Highlights.supported(bare))
    T.eq(Highlights.items(bare, "n"), nil)
    T.falsy(Highlights.supported(nil))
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
    -- Only margins.
    T.eq(Highlights.find(ui, page, { 5, 590 }, { 70, 70 }, 2), nil)
    -- A scan without a text layer.
    doc.getPageTextBoxes = function() return {} end
    T.eq(Highlights.find(ui, page, xs, ys, #xs), nil)
end)

Highlights.colors = real_colors
