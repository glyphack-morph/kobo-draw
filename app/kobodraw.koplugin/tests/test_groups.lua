local T = require("helper")
local BoundText = require("kobodraw.boundtext")
local Groups = require("kobodraw.groups")
local Ink = require("kobodraw.ink")
local P = require("kobodraw.protocol")
local Selection = require("kobodraw.selection")
local Store = require("kobodraw.store")
local Style = require("kobodraw.style")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local function clock() return 1762700500123 end

local function new_note()
    return Ink.new_note{ id = "20261109-143012-k7x2", name = "Test", created = 1762700000,
        updated = 1762700000, clock = clock }
end

local function box(note, x1, y1, x2, y2, groups)
    local el = X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, x1, y1, x2, y2, 1, clock())
    el.groupIds = codec.array(groups or {})
    note:apply(Ink.change({}, { el }))
    return el
end

local function stroke(note, xs, ys, groups)
    local ps = {}
    for i = 1, #xs do ps[i] = 0.5 end
    local el = X.freedraw(note:next_id("freedraw"), "#1e1e1e", 2, xs, ys, ps, 1, clock())
    el.groupIds = codec.array(groups or {})
    note:apply(Ink.change({}, { el }))
    return el
end

-- A rectangle with a text inside, both in group g1, a stroke in g1, a
-- stroke on its own, and a stroke in g2 nested inside g1.
local function grouped_note()
    local note = new_note()
    local r = box(note, 100, 100, 200, 160, { "g1" })
    local text = BoundText.new_text(note:next_id("text"), r, "hi", 20, "#1e1e1e", 1, clock())
    text.groupIds = codec.array({ "g1" })
    r.boundElements = BoundText.links(r, text.id)
    BoundText.fit(r, text)
    note:apply(Ink.change({}, { text }))
    local s1 = stroke(note, { 110, 150 }, { 110, 120 }, { "g1" })
    local alone = stroke(note, { 400, 450 }, { 400, 420 })
    local nested = stroke(note, { 120, 130 }, { 140, 150 }, { "g2", "g1" })
    return note, r, text, s1, alone, nested
end

T.case("a new group id has 20 letters and digits", function()
    local id = Groups.new_id()
    T.eq(#id, 20)
    T.truthy(id:match("^[a-z0-9]+$"))
    local n = 0
    T.eq(Groups.new_id(function() n = n + 1; return 1 end), string.rep("a", 20))
    T.eq(n, 20)
end)

T.case("group ids are read deepest first and the last one is the outermost", function()
    T.same(Groups.ids({ groupIds = codec.array({ "a", "b" }) }), { "a", "b" })
    T.same(Groups.ids({ groupIds = codec.null }), {})
    T.same(Groups.ids({}), {})
    T.same(Groups.ids({ groupIds = { "a", 3, "" } }), { "a" })
    T.eq(Groups.outermost({ groupIds = codec.array({ "a", "b" }) }), "b")
    T.eq(Groups.outermost({ groupIds = codec.array({}) }), nil)
    T.truthy(Groups.has({ groupIds = { "a", "b" } }, "a"))
    T.falsy(Groups.has({ groupIds = { "a", "b" } }, "c"))
end)

T.case("a copy of group ids is a fresh array that encodes as one", function()
    local ids = { "a" }
    local copy = Groups.copy(ids)
    copy[2] = "b"
    T.eq(#ids, 1)
    T.eq(codec.encode(Groups.copy({})), "[]")
    T.eq(codec.encode(Groups.copy({ "a", "b" })), '["a","b"]')
end)

T.case("expanding adds every member of the outermost groups in drawing order", function()
    local note, r, text, s1, alone, nested = grouped_note()
    local ids = {}
    for i, el in ipairs(Groups.expand(note, { s1 })) do ids[i] = el.id end
    T.same(ids, { s1.id, r.id, text.id, nested.id })
    T.eq(#Groups.expand(note, { alone }), 1)
    T.eq(#Groups.members(note, "g2"), 1)
    T.eq(#Groups.members(note, "g1"), 4)
end)

T.case("selecting one member selects the whole outermost group", function()
    local note, r, text, s1, alone, nested = grouped_note()
    for __, start in ipairs({ r.id, text.id, s1.id, nested.id }) do
        local sel = Selection.new(note, { start })
        T.eq(#sel.ids, 3, "from " .. start)
        local set = {}
        for __, id in ipairs(sel.ids) do set[id] = true end
        T.truthy(set[r.id] and set[s1.id] and set[nested.id], "from " .. start)
        T.falsy(set[text.id], "the text follows its shape")
        T.falsy(set[alone.id])
    end
    T.same(Selection.new(note, { alone.id }).ids, { alone.id })
end)

T.case("an inner group alone selects the outer group around it", function()
    local note = new_note()
    local a = stroke(note, { 0, 10 }, { 0, 10 }, { "inner", "outer" })
    local b = stroke(note, { 20, 30 }, { 0, 10 }, { "inner", "outer" })
    local c = stroke(note, { 40, 50 }, { 0, 10 }, { "outer" })
    local d = stroke(note, { 60, 70 }, { 0, 10 }, { "inner" })
    T.same(Selection.new(note, { c.id }).ids, { c.id, a.id, b.id })
    T.same(Selection.new(note, { d.id }).ids, { d.id })
end)

T.case("moving a group moves every member and the text", function()
    local note, r, text, s1, alone, nested = grouped_note()
    local sel = Selection.new(note, { s1.id })
    sel:begin_drag("inside", 150, 130)
    sel:drag_to(160, 135, 16, clock())
    local out = sel:end_drag()
    T.eq(#out, 4)
    for __, pair in ipairs(out) do
        T.near(pair.new.x, pair.old.x + 10, 1e-9)
        T.near(pair.new.y, pair.old.y + 5, 1e-9)
        T.same(Groups.ids(pair.new), Groups.ids(pair.old))
    end
end)

T.case("resizing a group stretches every member and keeps the groups", function()
    local note, r, text, s1 = grouped_note()
    local sel = Selection.new(note, { r.id })
    local from = sel:box()
    sel:begin_drag("se", from[3], from[4])
    sel:drag_to(from[3] + 50, from[4] + 30, 16, clock())
    local out = sel:end_drag()
    T.eq(#out, 4)
    for __, pair in ipairs(out) do
        T.same(Groups.ids(pair.new), Groups.ids(pair.old))
    end
    T.truthy(out[1].new.width > r.width)
end)

T.case("restyling a group reaches every member through the selection", function()
    local note, r, text, s1, alone, nested = grouped_note()
    local sel = Selection.new(note, { nested.id })
    local n = 0
    for __, el in ipairs(sel:elements()) do
        if Style.restyled(el, "strokeColor", "#e03131", clock()) then
            n = n + 1
        end
    end
    T.eq(n, 3)
end)

T.case("the write target is the held box, or the only box in the selection", function()
    local note, r, text, s1 = grouped_note()
    T.eq(Selection.new(note, { r.id }):write_target(), r)
    T.eq(Selection.new(note, { s1.id }):write_target(), r)
    T.eq(Selection.new(note, { text.id }):write_target(), r)
    local other = box(note, 300, 300, 350, 350, { "g1" })
    T.eq(Selection.new(note, { other.id }):write_target(), other)
    T.eq(Selection.new(note, { s1.id }):write_target(), nil)
    local lone = stroke(note, { 0, 1 }, { 0, 1 })
    T.eq(Selection.new(note, { lone.id }):write_target(), nil)
end)

T.case("revised, moved and resized copies keep their groups", function()
    local note = new_note()
    local s = stroke(note, { 0, 10 }, { 0, 10 }, { "a", "b" })
    T.same(Groups.ids(X.revised(s, 5)), { "a", "b" })
    T.same(Groups.ids(X.moved(s, 1, 2, 5)), { "a", "b" })
    T.same(Groups.ids(X.resized(s, { 0, 0, 10, 10 }, { 0, 0, 20, 20 }, 5)), { "a", "b" })
    local copy = Groups.with_ids(s, { "c" }, 5)
    T.same(Groups.ids(copy), { "c" })
    T.same(Groups.ids(s), { "a", "b" })
    T.truthy(copy.version > s.version)
end)

T.case("the pixel eraser leaves the pieces of a stroke in its groups", function()
    local note = new_note()
    stroke(note, { 0, 10, 20, 30, 40 }, { 0, 0, 0, 0, 0 }, { "a", "b" })
    local changes = note:erase_pixels(20, 0, 3)
    T.eq(#changes, 1)
    local added = changes[1].added
    T.eq(#added, 2)
    T.same(Groups.ids(added[1]), { "a", "b" })
    T.same(Groups.ids(added[2]), { "a", "b" })
    T.truthy(added[1].groupIds ~= added[2].groupIds, "each piece has its own list")
end)

T.case("the begin message of a grouped stroke carries its groups", function()
    local src = P.PointBuffer.new()
    local b = P.StrokeBatcher.new()
    local el = X.freedraw("s1", "#1e1e1e", 0.36, { 0 }, { 0 }, { 0.5 }, 1, 5)
    el.groupIds = codec.array({ "g1" })
    b:start("n1", el, 0)
    src:push(1, 2, 0.5)
    local m = b:poll(0, src)
    T.eq(m.t, "begin")
    T.same(Groups.ids(m.el), { "g1" })
    T.eq(m.el.strokeWidth, 0.36)
    T.truthy(codec.encode(m):find('"groupIds":["g1"]', 1, true))
    b = P.StrokeBatcher.new()
    b:start("n1", X.freedraw("s2", "#1e1e1e", 2, { 0 }, { 0 }, { 0.5 }, 1, 5), 0)
    T.truthy(codec.encode(b:poll(0, src)):find('"groupIds":[]', 1, true))
end)

T.case("groups survive the saved file, a snapshot and a merge", function()
    local note, r, text, s1 = grouped_note()
    local store = Store.new{ dir = "/nonexistent", clock = clock }
    local back = assert(Ink.note_from_table(codec.decode(store:encode(note)), clock))
    T.same(Groups.ids(back.by_id[s1.id]), { "g1" })
    T.same(Groups.ids(back.by_id[r.id]), { "g1" })
    T.truthy(codec.encode(back:to_table()):find('"groupIds":["g2","g1"]', 1, true))
    local other = new_note()
    T.truthy(other:merge_document(codec.decode(codec.encode(note:to_table()))))
    T.same(Groups.ids(other.by_id[text.id]), { "g1" })
end)

T.case("protocol messages for a grouped change carry the groups", function()
    local note = new_note()
    local r = box(note, 0, 0, 10, 10)
    local change = note:apply(Ink.change({ r }, { Groups.with_ids(r, { "g9" }, clock()) }, true))
    local msgs = Ink.change_messages(note, { change })
    T.eq(#msgs, 1)
    T.eq(msgs[1].t, "update")
    T.truthy(codec.encode(msgs[1]):find('"groupIds":["g9"]', 1, true))
end)
