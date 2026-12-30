local T = require("helper")
local DocJson = require("kobodraw.docjson")
local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")
local codec = require("kobodraw.jsoncodec")

local function new_note()
    local note = Ink.new_note{ id = "20261208-120000-abcd", name = "Doc", created = 1765000000,
        updated = 1765000000, clock = function() return 1765000000123 end }
    note:apply(Ink.change({}, {
        Excalidraw.freedraw("f1", "#1e1e1e", 1, { 10, 12.5, 20 }, { 5, 6, 9.25 }, { 0.5, 0.6, 0.7 }, 3, 1765000000000),
        Excalidraw.box("r1", "rectangle", "#e03131", 2, 0, 0, 40, 30, 4, 1765000000000),
        Excalidraw.text("t1", "#1e1e1e", 5, 5, "Hi \"there\"\nnext", 20, 5, 1765000000000),
    }))
    return note
end

-- The document as decoded data, for comparing two encodings.
local function same_doc(a, b)
    T.same(codec.decode(a), codec.decode(b))
end

T.case("a document encodes to the same data as codec.encode", function()
    DocJson.forget()
    local note = new_note()
    note.app_state.custom = { elements = {}, note = "kobodraw:docjson:elements" }
    same_doc(DocJson.encode(note:to_table()), codec.encode(note:to_table()))
    -- Again, from kept element JSON.
    same_doc(DocJson.encode(note:to_table()), codec.encode(note:to_table()))
    local empty = Ink.new_note{ id = "e", name = "Empty", created = 1, updated = 1 }
    local text = DocJson.encode(empty:to_table())
    same_doc(text, codec.encode(empty:to_table()))
    T.truthy(text:find('"elements":[]', 1, true))
end)

T.case("a changed element is encoded again: a revised copy, a revive, a deletion mark", function()
    DocJson.forget()
    local note = new_note()
    DocJson.encode(note:to_table())
    -- A revised copy replaces the element.
    local old = note.elements[2]
    local moved = Excalidraw.revised(old, 1765000001000)
    moved.x = 99
    note:apply(Ink.change({ old }, { moved }))
    same_doc(DocJson.encode(note:to_table()), codec.encode(note:to_table()))
    -- Changes made in place to fields the guard watches.
    local el = note.elements[1]
    el.updated = el.updated + 5
    same_doc(DocJson.encode(note:to_table()), codec.encode(note:to_table()))
    el.isDeleted = true
    same_doc(DocJson.encode(note:to_table()), codec.encode(note:to_table()))
    el.version = 7
    el.versionNonce = 1234
    same_doc(DocJson.encode(note:to_table()), codec.encode(note:to_table()))
    -- Undo brings back the old table, whose JSON is still right.
    note:undo()
    same_doc(DocJson.encode(note:to_table()), codec.encode(note:to_table()))
end)

T.case("a frame keeps its name and extra fields in the saved document", function()
    local note = new_note()
    local frame = Excalidraw.frame("fr1", "Budget 現在", 30, 40, 200, 100, 8, 1765000000000)
    frame.extraMacField = { retained = true }
    note:apply(Ink.change({}, { frame }))
    local saved = codec.decode(DocJson.encode(note:to_table()))
    T.eq(saved.elements[#saved.elements].name, "Budget 現在")
    T.same(saved.elements[#saved.elements].extraMacField, { retained = true })
    local loaded = Ink.note_from_table(saved)
    local again = codec.decode(DocJson.encode(loaded:to_table()))
    T.eq(again.elements[#again.elements].name, "Budget 現在")
    T.same(again.elements[#again.elements].extraMacField, { retained = true })
end)

T.case("an element that cannot be encoded fails the whole save", function()
    DocJson.forget()
    local note = new_note()
    local t = note:to_table()
    t.elements[1] = { id = "bad", fn = function() end }
    T.falsy(pcall(DocJson.encode, t))
    T.eq(t.elements[1].id, "bad")
end)

T.case("a dot is written as two points, which Excalidraw keeps, and is still one dot when read", function()
    DocJson.forget()
    local note = new_note()
    local dot = Excalidraw.freedraw("dot", "#1e1e1e", 4, { 30 }, { 40 }, { 0.7 }, 3, 1765000000000)
    note:apply(Ink.change({}, { dot }))
    local saved = codec.decode(DocJson.encode(note:to_table()))
    local el = saved.elements[#saved.elements]
    T.same(el.points, { { 0, 0 }, { 0, 0 } })
    T.same(el.pressures, { 0.7, 0.7 })
    T.eq(#dot.points, 1, "the note's own element stays as it is")
    local back = Ink.note_from_table(saved)
    T.eq(#back.unread, 0)
    T.eq(back:sum(), note:sum())
    T.truthy(back:hit_test(30, 40, 1), "found where it is")
end)
