local T = require("helper")
local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")
local Places = require("kobodraw.places")
local codec = require("kobodraw.jsoncodec")

local function note()
    return Ink.new_note{ id = "n1", name = "Places", clock = function() return 1762700500123 end }
end

local function ids(elements)
    local out = {}
    for i, el in ipairs(elements) do out[i] = el.id end
    return table.concat(out, ",")
end

T.case("places list frames by y then x and calls unnamed frames Frame", function()
    local n = note()
    n:apply(Ink.change({}, {
        Excalidraw.frame("right", "Right", 200, 10, 80, 60, 2, 1),
        Excalidraw.frame("below", "Later", 0, 100, 80, 60, 3, 1),
        Excalidraw.frame("left", "Left", 20, 10, 80, 60, 4, 1),
        Excalidraw.frame("plain", codec.null, 0, 0, 80, 60, 5, 1),
    }))
    local list = Places.list(n)
    T.eq(#list, 4)
    T.eq(list[1].id, "plain")
    T.eq(list[1].name, "Frame")
    T.eq(list[2].id, "left")
    T.eq(list[3].id, "right")
    T.eq(list[4].id, "below")
    T.same({ list[2].x, list[2].y, list[2].w, list[2].h }, { 20, 10, 80, 60 })
end)

T.case("place names trim, allow letters from different scripts and refuse bad or duplicate names", function()
    local n = note()
    n:apply(Ink.change({}, { Excalidraw.frame("f1", "Budget", 0, 0, 100, 50, 1, 1) }))
    local ok, clean = Places.valid_name(n, "  Budget_2026  ")
    T.truthy(ok)
    T.eq(clean, "Budget_2026")
    T.truthy(Places.valid_name(n, "Бюджет 予算"), "Cyrillic and CJK letters")
    local valid, why = Places.valid_name(n, "Budget")
    T.eq(valid, nil)
    T.truthy(why:find("already in use", 1, true))
    T.eq(select(1, Places.valid_name(n, "Budget", "f1")), true, "the renamed frame is excepted")
    T.eq(select(1, Places.valid_name(n, "Bad/name")), nil)
    T.eq(select(1, Places.valid_name(n, "नाम।")), nil, "Unicode punctuation is refused")
    T.eq(select(1, Places.valid_name(n, "Smile 😀")), nil)
    for _, good in ipairs({ "Café crème", "Ελλάδα", "Привет", "Հայ", "עברית", "العربية ١٢٣", "हिन्दी",
        "ไทย", "ქართ", "日本語 カタカナ", "한국어", "Ｆｕｌｌ１" }) do
        T.eq(select(1, Places.valid_name(n, good)), true, good)
    end
    for _, bad in ipairs({ "a.b", "a!", "a#b", "a(b)", "a,b", "a'b", "a:b", "x→y", "5€", "©", "«a»", "¿a",
        "a·b", "a–b", "𝐀", "a×b", "a；b", "a。b", "a、b", "♥" }) do
        T.eq(select(1, Places.valid_name(n, bad)), nil, bad)
    end
    T.eq(select(1, Places.valid_name(n, string.rep("a", 61))), nil)
    T.eq(select(1, Places.valid_name(n, "   ")), nil)
end)

T.case("frame constructor keeps the name and normal Excalidraw fields", function()
    local el = Places.frame("f3", "Plan", { 5, 8, 205, 88 }, 1762700500123, 9)
    T.eq(el.type, "frame")
    T.eq(el.name, "Plan")
    T.same({ el.x, el.y, el.width, el.height }, { 5, 8, 200, 80 })
    T.eq(el.strokeWidth, 1)
    T.eq(el.frameId, codec.null)
    T.eq(el.customData.kobodraw, true)
end)

T.case("renaming a place is a revised, undoable element change", function()
    local n = note()
    n:apply(Ink.change({}, { Places.frame("f1", "Old", { 0, 0, 100, 50 }, 1, 1) }))
    local old = n.by_id.f1
    n:apply(Places.rename(old, "  New name  ", 1762700500123))
    T.eq(n.by_id.f1.name, "New name")
    T.truthy(n.by_id.f1.version > old.version)
    n:undo()
    T.eq(n.by_id.f1.name, "Old")
end)

T.case("removing a place unbinds its children in one undoable change and keeps their order", function()
    local n = note()
    local a = Excalidraw.box("a", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 1)
    local c1 = Excalidraw.box("c1", "rectangle", "#1e1e1e", 2, 20, 0, 30, 10, 1, 1)
    local middle = Excalidraw.box("m", "rectangle", "#1e1e1e", 2, 40, 0, 50, 10, 1, 1)
    local c2 = Excalidraw.box("c2", "rectangle", "#1e1e1e", 2, 60, 0, 70, 10, 1, 1)
    local frame = Places.frame("f1", "Budget", { 0, 0, 100, 80 }, 1, 1)
    c1.frameId, c2.frameId = frame.id, frame.id
    local z = Excalidraw.box("z", "rectangle", "#1e1e1e", 2, 80, 0, 90, 10, 1, 1)
    n:apply(Ink.change({}, { a, c1, middle, c2, frame, z }))
    n:apply(Places.remove(n, frame.id))
    T.eq(ids(n.elements), "a,c1,m,c2,z")
    T.truthy(codec.is_null(n.by_id.c1.frameId))
    T.truthy(codec.is_null(n.by_id.c2.frameId))
    T.eq(n:undo() and true, true)
    T.eq(ids(n.elements), "a,c1,m,c2,f1,z")
    T.eq(n.by_id.c1.frameId, "f1")
    T.eq(n.by_id.c2.frameId, "f1")
end)
