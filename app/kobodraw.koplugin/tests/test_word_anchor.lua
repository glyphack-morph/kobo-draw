local T = require("helper")
local Highlights = require("kobodraw.highlights")
local Ink = require("kobodraw.ink")
local WordAnchor = require("kobodraw.word_anchor")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local FIELD = WordAnchor.FIELD
local PAGE = { w = 600, h = 800 }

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
    local copy = WordAnchor.with(el, WordAnchor.make(el, nil))
    T.eq(WordAnchor.of(copy).page, true, "no word: the page")
    T.truthy(copy ~= el, "a copy")
    T.same({ copy.updated, copy.version, copy.versionNonce }, { el.updated, el.version, el.versionNonce },
        "of the same version: finding a word is no edit")
    T.eq(WordAnchor.of(el).from, "/body/p[1]/text().5", "the element itself as it was")
    T.eq(WordAnchor.of(WordAnchor.with(el, nil)), nil, "taken out")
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
        T.truthy(WordAnchor.of(WordAnchor.with(el, WordAnchor.make(el, word()))), "one can still be written")
    end
end)

T.case("the point asked for is the middle, kept on the page", function()
    T.same({ WordAnchor.point({ 100, 200, 140, 260 }, PAGE) }, { 120, 230 })
    T.same({ WordAnchor.point({ -300, 700, -100, 1000 }, PAGE) }, { 0, 799 }, "beside the page and past its end")
    T.same({ WordAnchor.point({ 700, -90, 900, -10 }, PAGE) }, { 599, 0 })
end)

T.case("ink in the margin keeps to its side, also in the blank part the book itself leaves; marks at a word go with it", function()
    -- A page of text from 100 to 500, its first and last word of a line.
    local column = { 100, 500 }
    local first, last = { 100, 200, 50, 20 }, { 450, 200, 50, 20 }
    for name, c in pairs({
        ["a bar in the margin"] = { { 30, 200, 34, 330 }, first, "left" },
        ["a bar close to the text"] = { { 90, 200, 97, 330 }, first, "left" },
        ["a brace that touches it"] = { { 85, 200, 103, 330 }, first, "left" },
        ["a dash in the margin"] = { { 60, 208, 80, 210 }, first, "left" },
        ["beside the page"] = { { -300, 200, -100, 230 }, first, "left" },
        ["a tick in the right margin"] = { { 520, 200, 535, 215 }, last, "right" },
        ["beside the page on the right"] = { { 700, 200, 900, 230 }, last, "right" },
        ["a parenthesis before the word"] = { { 90, 198, 97, 222 }, first, false },
        ["an arrow into the text"] = { { 60, 205, 120, 215 }, first, false },
        ["a loop round it"] = { { 80, 190, 160, 230 }, first, false },
        ["a loop round it and the lines below"] = { { 80, 190, 170, 290 }, first, false },
        ["an underline that sticks out"] = { { 85, 221, 150, 223 }, first, false },
        ["a tick after a short last line"] = { { 180, 200, 195, 215 }, first, false },
        ["far after a short last line"] = { { 380, 200, 395, 215 }, first, "right" },
    }) do
        T.eq(WordAnchor.aside(c[1], c[2], PAGE, column), c[3], name)
    end
end)

T.case("ink written before the blank margin was known keeps to its side too, a remark as one", function()
    local note = Ink.new_note{ id = "n", page = { n = 1, w = 600, h = 800 } }
    local function add(id, points, w)
        local el = stroke(id, points)
        WordAnchor.fresh(el, WordAnchor.make(el, w))
        note:apply_quiet(Ink.change({}, { el }))
        return el
    end
    local other = word({ from = "/body/p[2]/text().5", to = "/body/p[2]/text().9" })
    local bar = add("bar", { { 30, 200 }, { 30, 330 } }, word())
    -- A remark whose last letter all but touches the text.
    local letters = { add("a", { { 40, 200 }, { 50, 215 } }, other), add("b", { { 92, 200 }, { 98, 215 } }, other) }
    local third = word({ from = "/body/p[3]/text().5", to = "/body/p[3]/text().9" })
    local ring = add("ring", { { 90, 190 }, { 160, 230 } }, third)
    local fourth = word({ from = "/body/p[4]/text().5", to = "/body/p[4]/text().9", side = false })
    local asked = add("asked", { { 60, 200 }, { 62, 330 } }, fourth)
    local at = WordAnchor.places(note)
    T.eq(at[bar].side, "left")
    T.eq(at[bar].from, word().from, "still by its word")
    T.same({ at[letters[1]].side, at[letters[2]].side }, { "left", "left" })
    T.eq(at[ring].side, nil)
    T.eq(at[asked].side, false, "asked for with the text at hand: left as it is")
    T.eq(WordAnchor.of(bar).side, nil, "the ink itself is not changed")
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

T.case("counts: how much ink follows a word, how much is loose and what has no place; a picture has none, highlights and frames do not count", function()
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
    local placed, loose, unplaced = WordAnchor.counts(note)
    T.eq(placed, 2)
    T.eq(loose, 2)
    T.eq(unplaced, 2, "the rectangle far from them and the picture")
end)

T.case("places: ink without a word goes with ink it was drawn onto or a remark it goes on with, else it has none", function()
    local note = Ink.new_note{ id = "n", elements = {} }
    local mark = loop()
    WordAnchor.fresh(mark, WordAnchor.make(mark, word()))
    local remark = stroke("s2", { { 620, 405 }, { 630, 415 } })
    WordAnchor.fresh(remark, WordAnchor.make(remark, word({ side = "right", box = { 500, 400, 50, 20 } })))
    -- Added elsewhere: onto the loop, on with the remark twice, a loop round
    -- the next word, and one on nothing.
    local onto = stroke("s3", { { 150, 220 }, { 300, 260 } })
    local on, further = stroke("s4", { { 650, 405 }, { 660, 415 } }), stroke("s5", { { 685, 405 }, { 695, 415 } })
    local next_word = stroke("s6", { { 170, 190 }, { 230, 190 }, { 230, 215 }, { 170, 215 }, { 170, 190 } })
    local far = stroke("s7", { { 300, 600 }, { 340, 640 } })
    note:apply(Ink.change({}, { mark, remark, next_word, far, on, further, onto }))
    local at, lost = WordAnchor.places(note)
    T.eq(at[onto], WordAnchor.of(mark))
    T.eq(at[on], WordAnchor.of(remark))
    T.eq(at[further], WordAnchor.of(remark), "one after the other")
    T.eq(at[next_word], nil, "a mark on another word is not guessed at")
    T.eq(at[far], nil)
    T.eq(lost, 2)
    -- Ink on something that is no word has no place and is not asked for again.
    local none = WordAnchor.with(far, WordAnchor.make(far, false))
    T.eq(WordAnchor.of(round_trip(none)).none, true)
    T.falsy(WordAnchor.loose(none))
    T.truthy(WordAnchor.loose(X.moved(none, 5, 0, 9)), "until it is moved")
end)

T.case("carry: an edit from elsewhere without the anchor keeps the one of the copy it replaces", function()
    local old = loop()
    WordAnchor.fresh(old, WordAnchor.make(old, word()))
    local edit = X.moved(loop(), 0, 60, 9)
    edit.customData = codec.object({ mine = "kept" })
    WordAnchor.carry(old, edit)
    T.eq(WordAnchor.of(edit).from, WordAnchor.of(old).from)
    T.eq(edit.customData.mine, "kept")
    T.truthy(WordAnchor.loose(edit), "moved, so its word is asked for again")
    local own = loop()
    WordAnchor.fresh(own, WordAnchor.make(own, nil))
    WordAnchor.carry(old, own)
    T.eq(WordAnchor.of(own).page, true, "its own stays")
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

T.case("joins: the strokes of a line of handwriting over text share one word; loops, underlines and other lines do not", function()
    local function at(el, ms, box)
        el.updated = ms
        return el, Ink.element_bbox(el), WordAnchor.make(el, word({ box = box }))
    end
    local function joins(e2, b2, a2, e1, b1, a1)
        return WordAnchor.joins(e2, b2, a2, e1, b1, a1)
    end
    -- Two letters over two words next to each other.
    local e1, b1, a1 = at(stroke("s1", { { 130, 198 }, { 138, 222 }, { 146, 198 } }), 1000, { 100, 200, 50, 20 })
    local e2, b2, a2 = at(stroke("s2", { { 152, 200 }, { 160, 220 }, { 170, 200 } }), 1600, { 155, 200, 40, 20 })
    T.truthy(joins(e2, b2, a2, e1, b1, a1), "one after the other")
    T.falsy(joins(at(e2, 9000, { 155, 200, 40, 20 }), b2, a2, e1, b1, a1), "8 seconds later")
    -- The dot of an i over it.
    local dot, bd, ad = at(stroke("s3", { { 138, 188 }, { 140, 190 } }), 1500, { 100, 200, 50, 20 })
    T.truthy(joins(dot, bd, ad, e1, b1, a1), "a dot over it")
    local below, bb, ab = at(stroke("s4", { { 130, 230 }, { 138, 254 }, { 146, 230 } }), 1500, { 100, 230, 50, 20 })
    T.falsy(joins(below, bb, ab, e1, b1, a1), "the next line")
    local far, bf, af = at(stroke("s5", { { 200, 198 }, { 210, 222 } }), 1500, { 200, 200, 40, 20 })
    T.falsy(joins(far, bf, af, e1, b1, a1), "a word further on")
    -- Loops round two words next to each other, drawn fast, even touching.
    local l1, c1, o1 = at(stroke("l1", { { 95, 195 }, { 153, 195 }, { 153, 225 }, { 95, 225 }, { 96, 197 } }), 1000, { 100, 200, 50, 20 })
    local l2, c2, o2 = at(stroke("l2", { { 151, 195 }, { 199, 195 }, { 199, 225 }, { 151, 225 }, { 153, 197 } }), 1800, { 155, 200, 40, 20 })
    T.falsy(joins(l2, c2, o2, l1, c1, o1), "each its own word")
    T.falsy(joins(e2, b2, a2, l1, c1, o1), "nor writing after a loop")
    -- Underlines of two words.
    local u1, d1, v1 = at(stroke("u1", { { 100, 219 }, { 150, 221 } }), 1000, { 100, 200, 50, 20 })
    local u2, d2, v2 = at(stroke("u2", { { 154, 219 }, { 196, 221 } }), 1700, { 155, 200, 40, 20 })
    T.falsy(joins(u2, d2, v2, u1, d1, v1))
end)
