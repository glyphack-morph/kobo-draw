local T = require("helper")
local Highlights = require("kobodraw.highlights")
local Ink = require("kobodraw.ink")
local WordAnchor = require("kobodraw.word_anchor")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local FIELD = WordAnchor.FIELD
local PAGE = { w = 600, h = 800 }
local MARGINS = { left = 20, right = 30 }

-- The word at (100, 200), 50 by 20.
local function word(extra)
    local w = { from = "/body/p[1]/text().5", to = "/body/p[1]/text().9", box = { 100, 200, 50, 20 } }
    for k, v in pairs(extra or {}) do
        w[k] = v
    end
    return w
end

local function stroke(id, points)
    local xs, ys, ps = {}, {}, {}
    for i, p in ipairs(points) do
        xs[i], ys[i], ps[i] = p[1], p[2], 0.5
    end
    return X.freedraw(id, "#1e1e1e", 2, xs, ys, ps, 1, 1)
end

-- A loop round that word, 10 units off it on every side.
local function loop()
    return stroke("s1", { { 90, 190 }, { 160, 190 }, { 160, 230 }, { 90, 230 }, { 90, 190 } })
end

-- An element carrying `a` as it is.
local function carrying(a)
    local el = loop()
    el.customData = codec.object({ kobodraw = true, [FIELD] = a })
    return el
end

local function round_trip(el)
    return assert(codec.decode(codec.encode(el)))
end

T.case("an anchor is written into customData beside what is there, and read back from the file", function()
    local el = loop()
    el.customData = codec.object({ kobodraw = true, mine = "kept" })
    WordAnchor.fresh(el, WordAnchor.make(el, word()))
    local back = round_trip(el)
    T.eq(back.customData.kobodraw, true)
    T.eq(back.customData.mine, "kept")
    local a = WordAnchor.of(back)
    T.eq(a.from, "/body/p[1]/text().5")
    T.eq(a.to, "/body/p[1]/text().9")
    T.same({ a.box[1], a.box[2], a.box[3], a.box[4] }, { 100, 200, 50, 20 })
    T.eq(a.x, 90)
    T.eq(a.y, 190)
    T.eq(a.split, nil)
    T.eq(a.side, nil)
    T.falsy(WordAnchor.stale(back, a))
    T.falsy(WordAnchor.loose(back))
    local newer = WordAnchor.with(el, WordAnchor.make(el, nil), 99)
    T.eq(WordAnchor.of(newer).page, true, "no word: the page")
    T.truthy(newer.version > el.version and newer ~= el, "a changed copy")
    T.eq(WordAnchor.of(el).from, "/body/p[1]/text().5", "the element itself as it was")
    T.eq(WordAnchor.of(WordAnchor.with(el, nil, 99)), nil, "taken out")
end)

T.case("a bad anchor is none, never an error", function()
    local good = { from = "/a.1", to = "/a.2", box = { 1, 2, 3, 4 }, x = 1, y = 2 }
    T.truthy(WordAnchor.of(carrying(good)))
    local function without(k, v)
        local a = {}
        for key, value in pairs(good) do a[key] = value end
        a[k] = v
        return a
    end
    for _, bad in ipairs({ "text", 5, true, {}, without("from", nil), without("from", "p[1]"), without("to", nil),
        without("to", 7), without("from", "/" .. string.rep("x", 2000)), without("box", nil), without("box", { 1, 2, 3 }),
        without("box", { 1, 2, 0, 4 }), without("box", { 1, 2, 3, "4" }), without("box", { 0 / 0, 2, 3, 4 }),
        without("x", nil), without("y", "2"), { page = true }, { page = false, x = 1, y = 1 } }) do
        T.eq(WordAnchor.of(carrying(bad)), nil)
    end
    local el = loop()
    for _, custom in ipairs({ codec.null, "text", 5 }) do
        el.customData = custom
        T.eq(WordAnchor.of(el), nil)
        T.truthy(WordAnchor.of(WordAnchor.with(el, WordAnchor.make(el, word()), 5)), "one can still be written")
    end
end)

T.case("the point asked for is the middle, kept on the page; the side is the margin or beyond", function()
    local x, y, side = WordAnchor.point({ 100, 200, 140, 260 }, PAGE, MARGINS)
    T.same({ x, y, side }, { 120, 230 })
    x, y, side = WordAnchor.point({ -300, 700, -100, 1000 }, PAGE, MARGINS)
    T.same({ x, y, side }, { 0, 799, "left" }, "beside the page and past its end")
    x, y, side = WordAnchor.point({ 700, -90, 900, -10 }, PAGE, MARGINS)
    T.same({ x, y, side }, { 599, 0, "right" })
    T.eq(select(3, WordAnchor.point({ 5, 10, 20, 30 }, PAGE, MARGINS)), "left", "up to the text's edge")
    T.eq(select(3, WordAnchor.point({ 5, 10, 21, 30 }, PAGE, MARGINS)), nil, "into the text")
    T.eq(select(3, WordAnchor.point({ 570, 10, 590, 30 }, PAGE, MARGINS)), "right")
    T.eq(select(3, WordAnchor.point({ 569, 10, 590, 30 }, PAGE, MARGINS)), nil)
end)

T.case("a flat stroke in the top quarter of a word is the underline of the line above", function()
    local w = { 100, 200, 50, 20 }
    T.truthy(WordAnchor.flat({ 90, 200, 160, 204 }, w))
    T.falsy(WordAnchor.flat({ 90, 208, 160, 212 }, w), "through the word")
    T.falsy(WordAnchor.flat({ 90, 195, 160, 212 }, w), "not flat")
    T.falsy(WordAnchor.flat({ 120, 200, 126, 204 }, w), "a dot")
end)

T.case("placed: the ink follows its word's box and grows with it", function()
    local el = loop()
    local a = WordAnchor.make(el, word())
    -- The word half as wide again and a quarter higher, elsewhere.
    local copy = WordAnchor.placed(el, a, { 300, 400, 75, 25 }, false, PAGE, PAGE, "note1")
    T.eq(copy.id, "note1_s1")
    local b = Ink.element_frame(copy)
    T.near(b[1], 300 - 15, 0.02)
    T.near(b[3], 375 + 15, 0.02)
    T.near(b[2], 400 - 12.5, 0.02)
    T.near(b[4], 425 + 12.5, 0.02)
    T.eq(el.x, 90, "the element itself stays")
    -- The same box: exactly where it was drawn.
    b = Ink.element_frame(WordAnchor.placed(el, a, a.box, false, PAGE, PAGE, "n"))
    T.same(b, { 90, 190, 160, 230 })
end)

T.case("placed: at most twice and at least half the size; a split word scales by its height alone", function()
    local el = loop()
    local a = WordAnchor.make(el, word())
    local b = Ink.element_frame(WordAnchor.placed(el, a, { 0, 0, 500, 200 }, false, PAGE, PAGE, "n"))
    T.near(b[3] - b[1], 140, 0.02)
    T.near(b[4] - b[2], 80, 0.02)
    b = Ink.element_frame(WordAnchor.placed(el, a, { 0, 0, 5, 2 }, false, PAGE, PAGE, "n"))
    T.near(b[3] - b[1], 35, 0.02)
    T.near(b[4] - b[2], 20, 0.02)
    b = Ink.element_frame(WordAnchor.placed(el, a, { 0, 0, 20, 25 }, true, PAGE, PAGE, "n"))
    T.near(b[3] - b[1], 87.5, 0.02, "split now")
    a = WordAnchor.make(el, word({ split = true }))
    b = Ink.element_frame(WordAnchor.placed(el, a, { 0, 0, 20, 25 }, false, PAGE, PAGE, "n"))
    T.near(b[3] - b[1], 87.5, 0.02, "split then")
end)

T.case("placed: ink in a margin keeps its distance from its edge and follows up and down only", function()
    local left = stroke("s1", { { 2, 205 }, { 12, 215 } })
    local b = Ink.element_frame(WordAnchor.placed(left, WordAnchor.make(left, word({ side = "left" })),
        { 300, 400, 100, 40 }, false, PAGE, { w = 800, h = 600 }, "n"))
    T.same(b, { 2, 410, 12, 430 })
    local right = stroke("s1", { { 640, 200 }, { 700, 220 } })
    b = Ink.element_frame(WordAnchor.placed(right, WordAnchor.make(right, word({ side = "right" })),
        { 300, 400, 50, 20 }, false, PAGE, { w = 800, h = 600 }, "n"))
    T.same(b, { 840, 400, 900, 420 }, "40 right of the page before and after")
end)

T.case("placed: without a word it keeps its place on the page, shrunk to fit it", function()
    local el = loop()
    local b = Ink.element_frame(WordAnchor.placed(el, WordAnchor.make(el, nil), nil, false, PAGE, { w = 800, h = 400 }, "n"))
    T.same(b, { 45, 95, 80, 115 })
end)

T.case("a moved element is stale and still goes by its old word, with its new distance", function()
    local el = loop()
    WordAnchor.fresh(el, WordAnchor.make(el, word()))
    T.falsy(WordAnchor.stale(X.moved(el, 0.004, 0, 5), WordAnchor.of(el)), "a rounding is no move")
    local moved = X.moved(el, 0, 60, 5)
    local a = WordAnchor.of(moved)
    T.truthy(WordAnchor.stale(moved, a))
    T.truthy(WordAnchor.loose(moved))
    local b = Ink.element_frame(WordAnchor.placed(moved, a, { 300, 400, 50, 20 }, false, PAGE, PAGE, "n"))
    T.same(b, { 290, 450, 360, 490 })
end)

T.case("counts: how much ink follows a word and how much is loose; highlights, pictures and frames are neither", function()
    local note = Ink.new_note{ id = "n", elements = {} }
    local one = loop()
    WordAnchor.fresh(one, WordAnchor.make(one, word()))
    local two = X.moved(one, 5, 5, 5)
    two.id = "s2"
    local three = X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1)
    local hl = X.box("h1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1)
    hl.customData = codec.object({ [Highlights.FIELD] = { pos0 = "a", pos1 = "b" } })
    note:apply(Ink.change({}, { one, two, three, hl, X.image("i1", "file", 0, 0, 10, 10, 1, 1),
        X.frame("f1", "Here", 0, 0, 10, 10, 1, 1) }))
    local placed, loose = WordAnchor.counts(note)
    T.eq(placed, 2)
    T.eq(loose, 2)
end)

T.case("joins: remarks off the words stay in one piece, marks on words do not", function()
    local function a_of(el, extra)
        return WordAnchor.make(el, word(extra))
    end
    -- Two letters written right of the page beside the word's line.
    local e1, e2 = stroke("s1", { { 620, 205 }, { 630, 215 } }), stroke("s2", { { 640, 225 }, { 650, 235 } })
    local b1, b2 = Ink.element_bbox(e1), Ink.element_bbox(e2)
    T.truthy(WordAnchor.joins(e2, b2, a_of(e2), e1, b1, a_of(e1)))
    local far = stroke("s3", { { 640, 285 }, { 650, 295 } })
    T.falsy(WordAnchor.joins(far, Ink.element_bbox(far), a_of(far), e1, b1, a_of(e1)), "far below it")
    -- A loop round the word right after them, and one round the next word.
    local mark = loop()
    T.falsy(WordAnchor.joins(mark, Ink.element_bbox(mark), a_of(mark), e1, b1, a_of(e1)))
    T.falsy(WordAnchor.joins(e1, b1, a_of(e1), mark, Ink.element_bbox(mark), a_of(mark)))
    T.falsy(WordAnchor.joins(e2, b2, a_of(e2), e1, b1, WordAnchor.make(e1, nil)), "not with ink that has no word")
    -- Grouped, or the text of a shape: always.
    local shape, text = loop(), stroke("t1", { { 120, 205 }, { 130, 210 } })
    text.containerId = "s1"
    T.truthy(WordAnchor.joins(text, Ink.element_bbox(text), a_of(text), shape, Ink.element_bbox(shape), a_of(shape)))
    text.containerId = codec.null
    T.falsy(WordAnchor.joins(text, Ink.element_bbox(text), a_of(text), shape, Ink.element_bbox(shape), a_of(shape)))
    text.groupIds, shape.groupIds = codec.array({ "in", "g" }), codec.array({ "g" })
    T.truthy(WordAnchor.joins(text, Ink.element_bbox(text), a_of(text), shape, Ink.element_bbox(shape), a_of(shape)))
end)
