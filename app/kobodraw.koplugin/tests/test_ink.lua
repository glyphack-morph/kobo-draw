local T = require("helper")
local Ink = require("kobodraw.ink")
local X = require("kobodraw.excalidraw")
local G = require("kobodraw.geometry")
local codec = require("kobodraw.jsoncodec")

local function clock() return 1762700500123 end

local function new_note()
    return Ink.new_note{ id = "20261109-143012-k7x2", name = "Test", created = 1762700000,
        updated = 1762700000, clock = clock }
end

local function stroke(note, xs, ys)
    local ps = {}
    for i = 1, #xs do ps[i] = 0.5 end
    return X.freedraw(note:next_id("freedraw"), "#1e1e1e", 2, xs, ys, ps, note:next_seed(), clock())
end

local function ids(list)
    local out = {}
    for i, el in ipairs(list) do out[i] = el.id end
    return table.concat(out, ",")
end

local function remote_box(id, x, updated)
    return { id = id, type = "rectangle", x = x, y = 0, width = 10, height = 10,
        strokeColor = "#e03131", strokeWidth = 2, updated = updated }
end

local function doc_of(elements, deleted)
    return { type = "excalidraw", version = 2, elements = elements, appState = {}, files = {},
        kobodraw = { format = 2, id = "n1", created = 1, updated = 2, deleted = deleted } }
end

-- Ids of a document's elements, in their order.
local function doc_ids(t)
    return ids(t.elements)
end

T.case("note ids look like date-time-rand", function()
    local id = Ink.new_note_id(os.time{ year = 2026, month = 11, day = 9, hour = 14, min = 30, sec = 12 },
        function() return 1 end)
    T.eq(id, "20261109-143012-aaaa")
end)

T.case("freedraw bounding box uses absolute points and half width", function()
    local note = new_note()
    local el = stroke(note, { 10, 20, 15 }, { 10, 5, 30 })
    local box = Ink.element_bbox(el)
    T.same(box, { 9, 4, 21, 31 })
end)

T.case("shape and text bounding boxes", function()
    local r = X.box("r1", "rectangle", "#1e1e1e", 4, 0, 0, 100, 50, 1, 1)
    T.same(Ink.element_bbox(r), { -2, -2, 102, 52 })
    local a = X.linear("a1", "arrow", "#1e1e1e", 2, 0, 0, 10, 0, 1, 1)
    T.same(Ink.element_bbox(a), { -17, -17, 27, 17 })
    local t = X.text("t1", "#1e1e1e", 5, 5, "ab", 10, 1, 1)
    T.same(Ink.element_bbox(t), { 5, 5, 5 + 12, 5 + 12.5 })
    T.same(Ink.element_bbox(t, function() return 30, 14 end), { 5, 5, 35, 19 })
end)

T.case("undo and redo restore order and ids", function()
    local note = new_note()
    local a = stroke(note, { 0, 10 }, { 0, 0 })
    local b = stroke(note, { 0, 10 }, { 20, 20 })
    note:apply(Ink.change({}, { a }))
    note:apply(Ink.change({}, { b }))
    T.eq(ids(note.elements), "s1,s2")
    local eff = note:undo()
    T.eq(ids(note.elements), "s1")
    T.eq(eff[1].removed[1].id, "s2")
    note:undo()
    T.eq(#note.elements, 0)
    T.eq(note:undo(), nil)
    note:redo()
    note:redo()
    T.eq(ids(note.elements), "s1,s2")
    T.falsy(note:can_redo())
end)

T.case("a new change clears redo and history is capped", function()
    local note = new_note()
    for i = 1, 105 do
        note:apply(Ink.change({}, { stroke(note, { i, i + 1 }, { 0, 0 }) }))
    end
    T.eq(#note.undo_stack, Ink.HISTORY_LIMIT)
    note:undo()
    T.truthy(note:can_redo())
    note:apply(Ink.change({}, { stroke(note, { 0, 1 }, { 0, 0 }) }))
    T.falsy(note:can_redo())
end)

T.case("stroke eraser removes whole elements touched", function()
    local note = new_note()
    note:apply(Ink.change({}, { stroke(note, { 0, 100 }, { 0, 0 }) }))
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 200, 0, 300, 100, 1, 1) }))
    T.eq(note:erase_whole(50, 30, 12), nil)
    local ch = note:erase_whole(50, 8, 12)
    T.eq(ch.removed[1].id, "s1")
    -- Inside the rectangle but far from its outline: no hit.
    T.eq(note:erase_whole(250, 50, 12), nil)
    T.truthy(note:erase_whole(205, 50, 12))
    T.eq(#note.elements, 0)
end)

T.case("both erasers leave the spared ids alone, a shape and its text together", function()
    local BoundText = require("kobodraw.boundtext")
    local note = new_note()
    local box = X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 100, 100, 1, 1)
    local text = BoundText.new_text("t1", box, "hi", 20, "#1e1e1e", 1, 1)
    box.boundElements = BoundText.links(box, text.id)
    BoundText.fit(box, text)
    local s = stroke(note, { 0, 100 }, { 50, 50 })
    note:apply(Ink.change({}, { box, text, s }))
    local spare = { r1 = true, t1 = true }
    T.eq(note:erase_whole(0, 10, 6, spare), nil, "the outline")
    T.eq(note:erase_whole(text.x + 2, text.y + 2, 6, spare), nil, "the text")
    T.eq(note:erase_pixels(100, 10, 6, spare), nil, "the outline, pixel eraser")
    local ch = note:erase_whole(0, 50, 6, spare)
    T.eq(ids(ch.removed), s.id, "the stroke on the outline goes, the box stays")
    T.eq(ids(note.elements), "r1,t1")
    T.truthy(note:erase_whole(0, 10, 6), "without spares the box goes")
    T.eq(#note.elements, 0, "with its text")
end)

-- Elements of kinds the tablet does not draw, as the computer's
-- Excalidraw makes them.
local function undrawn(note)
    local out = {}
    for i, t in ipairs({ "frame", "magicframe", "embeddable", "iframe", "sticker" }) do
        out[i] = X.complete({ id = t, type = t, x = (i - 1) * 300, y = 0, width = 200, height = 100, name = "F",
            strokeWidth = 2 })
    end
    note:apply(Ink.change({}, out))
    return out
end

T.case("elements the tablet does not draw (frames, embeds, unknown kinds) are never hit, erased or cleared", function()
    local note = new_note()
    local hidden = undrawn(note)
    for i, el in ipairs(hidden) do
        local x = (i - 1) * 300
        T.eq(#note:hit_test(x + 100, 50, 10), 0, el.type .. ": inside")
        T.eq(#note:hit_test(x + 100, 2, 10), 0, el.type .. ": on its outline")
        T.falsy(Ink.touchable(el), el.type)
    end
    T.eq(note:erase_whole(100, 2, 10), nil, "the eraser takes nothing")
    T.eq(note:erase_pixels(100, 2, 10), nil, "the pixel eraser takes nothing")
    -- Ink inside a frame is found on its own.
    local s = stroke(note, { 50, 150 }, { 50, 50 })
    note:apply(Ink.change({}, { s }))
    T.eq(ids(note:hit_test(100, 50, 5)), s.id)
    T.truthy(Ink.touchable(s))
    -- Clear takes what the tablet shows and leaves the rest.
    local change = note:clear()
    T.eq(ids(change.removed), s.id)
    T.eq(#note.elements, #hidden)
    T.eq(note:clear(), nil, "nothing shown is left")
end)

T.case("an element moved out of its Excalidraw frame on the tablet leaves the frame", function()
    local note = new_note()
    local frame = X.complete({ id = "f1", type = "frame", x = 0, y = 0, width = 200, height = 100, name = "F" })
    local function child(id, x1, y1, x2, y2)
        local el = X.box(id, "rectangle", "#1e1e1e", 2, x1, y1, x2, y2, 1, 1)
        el.frameId = "f1"
        return el
    end
    local inside, edge = child("c1", 20, 20, 60, 60), child("c2", 150, 20, 260, 60)
    note:apply(Ink.change({}, { frame, inside, edge }))
    local function moved(el, dx, dy)
        local copy = X.revised(el, 2)
        copy.x, copy.y = el.x + dx, el.y + dy
        return copy
    end
    -- Still wholly inside: it stays in the frame.
    local copy = moved(inside, 50, 10)
    note:fit_frame(inside, copy)
    T.eq(copy.frameId, "f1")
    -- Partly out: Excalidraw would show only the part inside the frame.
    copy = moved(inside, 150, 0)
    note:fit_frame(inside, copy)
    T.truthy(codec.is_null(copy.frameId), "out of the frame")
    -- Moved up into the name label above the frame: Excalidraw clips the
    -- label strip like the rest outside.
    copy = moved(inside, 0, -25)
    note:fit_frame(inside, copy)
    T.truthy(codec.is_null(copy.frameId), "in the label strip")
    -- A copy in the same place (a new colour) stays, also where it was
    -- partly outside already.
    copy = X.revised(edge, 2)
    copy.strokeColor = "#e03131"
    note:fit_frame(edge, copy)
    T.eq(copy.frameId, "f1")
    -- A frame the tablet does not hold: a moved copy leaves it.
    local orphan = child("c3", 20, 20, 60, 60)
    orphan.frameId = "gone"
    copy = moved(orphan, 1, 0)
    note:fit_frame(orphan, copy)
    T.truthy(codec.is_null(copy.frameId))
    -- No frame, nothing changes.
    local plain = X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 1)
    copy = moved(plain, 500, 0)
    note:fit_frame(plain, copy)
    T.eq(copy.frameId, plain.frameId)
end)

T.case("pixel eraser splits a stroke into new pieces in place", function()
    local note = new_note()
    local xs, ys = {}, {}
    for i = 0, 10 do xs[#xs + 1] = i * 10; ys[#ys + 1] = 0 end
    local s = stroke(note, xs, ys)
    local r = X.box("r9", "rectangle", "#1e1e1e", 2, 0, 50, 10, 60, 1, 1)
    note:apply(Ink.change({}, { s, r }))
    local changes = note:erase_pixels(50, 0, 12)
    T.eq(#changes, 1)
    local added = changes[1].added
    T.eq(#added, 2)
    -- Samples at 40 and 60 lie within 12 of x = 50 and are removed.
    T.eq(added[1].x, 0); T.eq(#added[1].points, 4)
    T.eq(added[2].x, 70); T.eq(#added[2].points, 4)
    T.same(added[2].points[1], { 0, 0 })
    T.eq(added[1].type, "freedraw")
    T.truthy(added[1].id ~= s.id and added[2].id ~= s.id)
    -- Pieces sit where the old stroke was, before the rectangle.
    T.eq(ids(note.elements), added[1].id .. "," .. added[2].id .. ",r9")
    local msgs = Ink.change_messages(note, changes)
    T.eq(msgs[1].t, "delete"); T.same(msgs[1].ids, { s.id })
    T.eq(msgs[1].at, note.deleted[s.id])
    T.eq(msgs[2].t, "add"); T.eq(msgs[2].el, added[1]); T.eq(msgs[2].after, "")
    T.eq(msgs[3].t, "add"); T.eq(msgs[3].el, added[2]); T.eq(msgs[3].after, added[1].id)
end)

T.case("pixel eraser pieces keep the stroke's look, groups and other fields", function()
    local note = new_note()
    local xs, ys = {}, {}
    for i = 0, 10 do xs[#xs + 1] = i * 10; ys[#ys + 1] = 0 end
    local s = stroke(note, xs, ys)
    s.opacity = 50
    s.strokeColor = "#e03131"
    s.strokeWidth = 4
    s.groupIds = codec.array({ "g1", "g2" })
    s.link = "https://example.com"
    s.customData = codec.object({ kobodraw = true, kobodraw_role = "x" })
    note:apply(Ink.change({}, { s }))
    local added = note:erase_pixels(50, 0, 12)[1].added
    T.eq(#added, 2)
    for _, piece in ipairs(added) do
        T.eq(piece.opacity, 50)
        T.eq(piece.strokeColor, "#e03131")
        T.eq(piece.strokeWidth, 4)
        T.same(piece.groupIds, { "g1", "g2" })
        T.truthy(piece.groupIds ~= s.groupIds, "a list of its own")
        T.eq(piece.link, "https://example.com")
        T.eq(piece.customData.kobodraw_role, "x")
        T.truthy(piece.id ~= s.id)
        T.truthy(piece.seed ~= s.seed)
    end
    T.eq(added[2].x, 70)
    T.eq(added[2].width, 30)
    T.eq(#added[2].pressures, 4)
end)

T.case("pixel eraser cuts a segment that crosses the circle", function()
    local note = new_note()
    local s = stroke(note, { 0, 100 }, { 0, 0 })
    local pieces = Ink.split_stroke(s, 50, 0, 5)
    T.eq(#pieces, 2)
    T.eq(pieces[1].xs[1], 0); T.eq(pieces[2].xs[1], 100)
    T.eq(Ink.split_stroke(s, 50, 40, 5), nil)
end)

T.case("pixel eraser removes shapes whole and a fully erased stroke", function()
    local note = new_note()
    local dot = stroke(note, { 5 }, { 5 })
    local t = X.text("t1", "#1e1e1e", 0, 20, "hey", 20, 1, 1)
    note:apply(Ink.change({}, { dot, t }))
    note:begin_group()
    note:erase_pixels(5, 5, 12)
    note:erase_pixels(10, 30, 12)
    note:end_group()
    T.eq(#note.elements, 0)
    -- One undo step brings back both, in order.
    note:undo()
    T.eq(ids(note.elements), dot.id .. ",t1")
end)

T.case("grouped pixel erasing undoes exactly", function()
    local note = new_note()
    local xs, ys = {}, {}
    for i = 0, 20 do xs[#xs + 1] = i * 5; ys[#ys + 1] = 0 end
    note:apply(Ink.change({}, { stroke(note, xs, ys) }))
    local function drawing()
        local out = {}
        for i, el in ipairs(note.elements) do
            out[i] = { el.id, el.x, el.y, el.points }
        end
        return codec.encode(out)
    end
    local before = drawing()
    note:begin_group()
    for x = 10, 90, 7 do note:erase_pixels(x, 0, 4) end
    note:end_group()
    T.truthy(#note.elements ~= 1)
    note:undo()
    T.eq(drawing(), before)
    note:redo()
    note:undo()
    T.eq(drawing(), before)
end)

T.case("a removed element is remembered as deleted until it comes back", function()
    local note = new_note()
    local r = X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, clock() + 500)
    note:apply(Ink.change({}, { r }))
    note:apply(Ink.change({ r }, {}))
    T.eq(note.deleted.r1, clock() + 501)
    T.eq(note:to_table().kobodraw.deleted.r1, clock() + 501)
    note:undo()
    T.eq(note.deleted.r1, nil)
    T.eq(r.updated, clock() + 502)
    T.eq(note:to_table().kobodraw.deleted, nil)
end)

T.case("a new element never takes the id of a deleted one", function()
    local note = new_note()
    local a = stroke(note, { 0, 1 }, { 0, 1 })
    note:apply(Ink.change({}, { a }))
    note:apply(Ink.change({ a }, {}))
    note:reindex()
    T.eq(note:next_id("freedraw"), "s2")
end)

T.case("the deleted list survives saving and loading and drops old ids", function()
    local note = new_note()
    note.deleted = { gone = clock() - 5, ancient = clock() - Ink.DELETED_LIFE_MS - 1 }
    local t = codec.decode(codec.encode(note:to_table()))
    local loaded = Ink.note_from_table(t, clock)
    T.eq(loaded.deleted.gone, clock() - 5)
    T.eq(loaded.deleted.ancient, nil)
end)

T.case("an element from the hub replaces an older copy in place", function()
    local note = new_note()
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 100),
        X.box("r2", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 100) }))
    local stored, old = note:put_remote(remote_box("r1", 7, 200))
    T.truthy(stored)
    T.eq(old.x, 0)
    T.eq(ids(note.elements), "r1,r2")
    T.eq(note.by_id.r1.x, 7)
    T.eq(note.by_id.r1.roughness, 1)
    T.truthy(note:put_remote(remote_box("m1", 1, 5)))
    T.eq(ids(note.elements), "r1,r2,m1")
    T.eq(#note.undo_stack, 1)
end)

T.case("an element from the hub loses against a newer copy or a later deletion", function()
    local note = new_note()
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 300) }))
    T.eq(note:put_remote(remote_box("r1", 7, 200)), false)
    T.eq(note.by_id.r1.x, 0)
    note.deleted.x1 = 500
    T.eq(note:put_remote(remote_box("x1", 7, 500)), false)
    T.truthy(note:put_remote(remote_box("x1", 7, 501)))
    T.eq(note.deleted.x1, nil)
    -- One the tablet cannot read is kept apart, never shown.
    T.eq(note:put_remote({ id = "bad", type = "rectangle", x = 0, y = 0 }), true)
    T.eq(note.by_id.bad, nil)
    T.truthy(note.unread_by_id.bad)
end)

T.case("ids the hub deleted are removed and remembered", function()
    local note = new_note()
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 100),
        X.box("r2", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 100) }))
    local removed = note:delete_remote({ "r1", "nope" })
    T.eq(ids(removed), "r1")
    T.eq(ids(note.elements), "r2")
    T.eq(note.deleted.r1, clock())
    T.eq(note.by_id.r1, nil)
end)

T.case("merging the hub's copy keeps the newer of each element", function()
    local note = new_note()
    local mine = X.box("mine", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 100)
    local both = X.box("both", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 100)
    local newer = X.box("newer", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 900)
    local erased = X.box("erased", "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 100)
    note:apply(Ink.change({}, { mine, both, newer, erased }))
    note.deleted.dead = 700
    local doc = {
        type = "excalidraw",
        elements = { remote_box("mac", 1, 50), remote_box("newer", 5, 800), remote_box("both", 9, 400),
            remote_box("dead", 1, 600) },
        kobodraw = { id = note.id, updated = 1762700999, deleted = { erased = 150 } },
    }
    T.truthy(note:merge_document(doc))
    T.eq(ids(note.elements), "mac,newer,both,mine")
    T.eq(note.by_id.newer.x, 0)
    T.eq(note.by_id.both.x, 9)
    T.eq(note.deleted.erased, 150)
    T.eq(note.deleted.dead, 700)
    T.eq(note.updated, 1762700999)
    T.eq(note:next_id("rectangle"), "r1")
    T.eq(note:merge_document(codec.decode(codec.encode(note:to_table()))), false)
    T.eq(note:merge_document({ kobodraw = { id = "other" }, elements = {} }), false)
end)

T.case("clear removes everything as one undo step", function()
    local note = new_note()
    local a = note:apply(Ink.change({}, { stroke(note, { 0, 10 }, { 0, 10 }) })).added[1]
    local b = note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 4, 0, 0, 10, 10, 1, 1) })).added[1]
    local change = note:clear()
    T.eq(#note.elements, 0)
    T.eq(ids(change.removed), a.id .. "," .. b.id)
    local msgs = Ink.change_messages(note, { change })
    T.eq(#msgs, 1)
    T.eq(msgs[1].t, "delete")
    T.eq(table.concat(msgs[1].ids, ","), a.id .. "," .. b.id)
    T.eq(note:clear(), nil)
    note:undo()
    T.eq(ids(note.elements), a.id .. "," .. b.id)
    note:redo()
    T.eq(#note.elements, 0)
end)

T.case("change messages use update when an id is replaced", function()
    local note = new_note()
    local el = X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 1, 1, 1, 1)
    local el2 = X.box("r1", "rectangle", "#1e1e1e", 2, 5, 5, 6, 6, 1, 1)
    note:apply(Ink.change({}, { el }))
    local msgs = Ink.change_messages(note, { note:apply(Ink.change({ el }, { el2 }, true)) })
    T.eq(#msgs, 1); T.eq(msgs[1].t, "update"); T.eq(msgs[1].el.x, 5)
    T.eq(msgs[1].after, nil)
end)

T.case("the add of an element that comes back by undo says what lies below it", function()
    local note = new_note()
    local function box(id)
        return note:apply(Ink.change({}, { X.box(id, "rectangle", "#1e1e1e", 2, 0, 0, 9, 9, 1, 1) })).added[1]
    end
    local a, b, c = box("a"), box("b"), box("c")
    local gone = Ink.change_messages(note, { note:apply(Ink.change({ a, b }, {})) })
    T.eq(#gone, 1)
    T.eq(gone[1].at, note.deleted.a)
    local at = gone[1].at
    local msgs = Ink.change_messages(note, note:undo())
    T.eq(#msgs, 2)
    T.eq(msgs[1].t, "add"); T.eq(msgs[1].el.id, "a"); T.eq(msgs[1].after, "")
    T.eq(msgs[2].t, "add"); T.eq(msgs[2].el.id, "b"); T.eq(msgs[2].after, "a")
    T.truthy(msgs[1].el.updated > at and msgs[2].el.updated > at, "later than the deletion the hub remembers")
    -- One on top says nothing, one above an element the tablet cannot read
    -- names it.
    note:apply(Ink.change({ c }, {}))
    msgs = Ink.change_messages(note, note:undo())
    T.eq(msgs[1].el.id, "c"); T.eq(msgs[1].after, nil)
    note:put_remote({ id = "odd", type = "sticker", updated = 5 })
    local d = box("d")
    box("e")
    note:apply(Ink.change({ d }, {}))
    msgs = Ink.change_messages(note, note:undo())
    T.eq(msgs[1].el.id, "d"); T.eq(msgs[1].after, "odd")
end)

T.case("several effects of one change make one message per element", function()
    local note = new_note()
    local function box(id, x) return X.box(id, "rectangle", "#1e1e1e", 2, x, 0, x + 9, 9, 1, 1) end
    local a = note:apply(Ink.change({}, { box("a", 0) })).added[1]
    local added = note:apply(Ink.change({}, { box("b", 0) }))
    local grown = note:apply(Ink.change({ added.added[1] }, { box("b", 5) }, true))
    local passing = note:apply(Ink.change({}, { box("c", 0) }))
    local gone = note:apply(Ink.change({ passing.added[1], a }, {}))
    local msgs = Ink.change_messages(note, { added, grown, passing, gone })
    T.eq(#msgs, 2)
    T.eq(msgs[1].t, "delete"); T.same(msgs[1].ids, { "a" }, "one that came and went is not told")
    T.eq(msgs[2].t, "add"); T.eq(msgs[2].el.x, 5, "as it is now")
end)

T.case("the sum of a note is the one the hub computes (tests/sum_vectors.json)", function()
    local dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]+$") or "."
    local f = assert(io.open(dir .. "/../../../tests/sum_vectors.json", "rb"))
    local vectors = codec.decode(f:read("*a"))
    f:close()
    local cases = vectors.cases or vectors
    T.truthy(#cases > 0)
    for _, v in ipairs(cases) do
        local note = new_note()
        -- Straight into the note's list: the vectors are not whole elements.
        note.elements = {}
        for i, el in ipairs(v.elements) do
            local updated = el.updated
            if updated == codec.null then updated = nil end
            note.elements[i] = { id = el.id, updated = updated }
        end
        T.eq(note:sum(), v.sum, v.name)
    end
end)

T.case("the sum counts what the tablet cannot read, in its place, and survives the file", function()
    local note = Ink.note_from_table(doc_of({
        { id = "a", type = "rectangle", x = 0, y = 0, width = 5, height = 5, updated = 10 },
        { id = "odd", type = "sticker", updated = 7 },
        { id = "b", type = "rectangle", x = 0, y = 0, width = 5, height = 5, updated = 10 },
    }), clock)
    T.truthy(note:sum():find("^3:%x%x%x%x%x%x%x%x$"), note:sum())
    T.eq(note:summary().sum, note:sum())
    T.eq(Ink.note_from_table(codec.decode(codec.encode(note:to_table())), clock):sum(), note:sum())
end)

T.case("undo and redo never bring back an element the hub brought back meanwhile", function()
    local note = new_note()
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 9, 9, 1, 1) }))
    note:apply(Ink.change({}, { X.box("r2", "rectangle", "#1e1e1e", 2, 0, 0, 9, 9, 1, 2) }))
    local function theirs(x, at)
        T.truthy(note:put_remote(remote_box("r1", x, at)))
    end
    note:apply(Ink.change({ note.by_id.r1 }, {}))
    theirs(7, 1e15)
    local msgs = Ink.change_messages(note, note:undo())
    T.eq(ids(note.elements), "r2,r1")
    T.eq(note.by_id.r1.x, 7, "the later copy stays")
    T.eq(#msgs, 1)
    T.eq(msgs[1].el, note.by_id.r1, "and is what the hub hears")
    note:redo()
    T.eq(ids(note.elements), "r2")
    note:undo()
    T.eq(ids(note.elements), "r2,r1")
    note:undo()
    note:undo()
    theirs(8, 1e16)
    note:redo()
    T.eq(ids(note.elements), "r1")
    T.eq(note.by_id.r1.x, 8)
    T.falsy(note.deleted.r1)
end)

T.case("the sum follows every change of the note, whatever it kept from the last time", function()
    local note = new_note()
    local function same(label)
        T.eq(note:sum(), Ink.note_from_table(codec.decode(codec.encode(note:to_table())), clock):sum(), label)
    end
    for i = 1, 5 do
        note:apply(Ink.change({}, { X.box("r" .. i, "rectangle", "#1e1e1e", 2, 0, 0, 9, 9, 1, i) }))
        same("added " .. i)
    end
    note:apply(Ink.change({ note.by_id.r2, note.by_id.r5 }, {}))
    same("deleted")
    note:undo()
    same("back, with new times")
    note:redo()
    same("deleted again")
    note:put_remote(remote_box("r3", 7, 1e12))
    same("replaced in place")
end)

T.case("after the hub's merged copy is folded in both hold the same, highlight copies in their places", function()
    local function rect(id, updated) return { id = id, type = "rectangle", x = 0, y = 0, width = 5, height = 5, updated = updated } end
    local function mark(id, updated)
        local el = rect(id, updated)
        el.customData = { kobodraw = true, kobodraw_highlight = { key = id } }
        return el
    end
    T.truthy(require("kobodraw.highlights").is(mark("h", 1)))
    local note = Ink.note_from_table(doc_of({ mark("h1", 10), rect("a", 10), mark("h2", 10), rect("b", 10) }), clock)
    -- The Mac changed b and added c: the hub keeps the tablet's order.
    local hub = doc_of({ mark("h1", 10), rect("a", 10), mark("h2", 10), rect("b", 20), rect("c", 20) })
    T.truthy(note:merge_document(hub))
    T.eq(doc_ids(note:to_table()), "h1,a,h2,b,c")
    T.eq(note:sum(), Ink.note_from_table(hub, clock):sum())
    -- A highlight copy the document lacks stays, under the ink.
    T.truthy(note:merge_document(doc_of({ mark("h1", 10), rect("a", 10), rect("b", 30), rect("c", 20) })))
    T.eq(doc_ids(note:to_table()), "h1,h2,a,b,c")
end)

T.case("a delete line's time is remembered, never before the element's own", function()
    local note = new_note()
    note:apply(Ink.change({}, { X.box("a", "rectangle", "#1e1e1e", 2, 0, 0, 9, 9, 1, 100),
        X.box("b", "rectangle", "#1e1e1e", 2, 0, 0, 9, 9, 1, 900), X.box("c", "rectangle", "#1e1e1e", 2, 0, 0, 9, 9, 1, 1) }))
    note:apply_remote({ t = "delete", note = note.id, ids = { "a", "b" }, at = 500 })
    T.eq(note.deleted.a, 500)
    T.eq(note.deleted.b, 901)
    note:apply_remote({ t = "delete", note = note.id, ids = { "c" } })
    T.eq(note.deleted.c, clock(), "an older hub does not say when")
end)

T.case("a change always gives a newer time, also when the Mac's clock is ahead", function()
    local note = new_note()
    note.updated = 1762700100
    note:touch(1762700200)
    T.eq(note.updated, 1762700200)
    note:touch(1762700200)
    T.eq(note.updated, 1762700200, "the same second")
    note:touch(1762700050)
    T.eq(note.updated, 1762700201)
end)

T.case("note document round trip matches the spec", function()
    local note = new_note()
    note.view = G.Viewport.new(100, -50, 2)
    note:apply(Ink.change({}, { stroke(note, { 1, 2 }, { 3, 4 }) }))
    note:apply(Ink.change({}, { X.text(note:next_id("text"), "#e03131", 5, 5, "hi", 28, note:next_seed(), clock()) }))
    note:touch(1762700500)
    local s = codec.encode(note:to_table())
    T.falsy(s:find("\n", 1, true))
    T.truthy(s:find('"files":{}', 1, true))
    T.truthy(s:find('"gridSize":null', 1, true))
    local doc = codec.decode(s)
    T.same(T.keys(doc), { "appState", "elements", "files", "kobodraw", "source", "type", "version" })
    T.eq(doc.type, "excalidraw"); T.eq(doc.version, 2); T.eq(doc.source, "kobo-draw")
    T.same(doc.kobodraw, { format = 2, id = note.id, created = 1762700000, updated = 1762700500,
        device = "kobo-libra-colour" })
    T.eq(doc.appState.name, "Test")
    T.eq(doc.appState.viewBackgroundColor, "#ffffff")
    T.eq(doc.appState.scrollX, -100); T.eq(doc.appState.scrollY, 50)
    T.same(doc.appState.zoom, { value = 2 })
    T.eq(#doc.elements, 2)
    local back = Ink.note_from_table(doc, clock)
    T.eq(back.id, note.id); T.eq(back.name, "Test"); T.eq(back.updated, 1762700500)
    T.near(back.view.x, 100); T.near(back.view.y, -50); T.near(back.view.scale, 2)
    T.same(codec.decode(codec.encode(back:to_table())), codec.decode(s))
    T.eq(back:next_id("freedraw"), "s3")
end)

T.case("an id of another program that ends in twenty digits does not stop the count of new ids", function()
    local note = new_note()
    note:apply(Ink.change({}, { X.box("made-elsewhere-0.12345678901234567890", "rectangle", "#1e1e1e", 2, 0, 0, 50, 50, 1, 5) }))
    local back = assert(Ink.note_from_table(note:to_table()))
    T.eq(back:next_id("freedraw"), "s1")
end)

T.case("frames load as readable elements, keep their names and stay untouchable", function()
    local frame = X.frame("f1", "Notes", 20, 30, 200, 80, 2, 10)
    frame.macField = "keep me"
    local doc = { type = "excalidraw", version = 2, elements = { frame }, appState = {}, files = {},
        kobodraw = { format = 2, id = "n1", created = 1, updated = 2 } }
    local note = Ink.note_from_table(doc, clock)
    T.eq(#note.unread, 0)
    T.eq(note.by_id.f1.name, "Notes")
    T.eq(note.by_id.f1.macField, "keep me")
    T.falsy(Ink.DRAWN.frame)
    T.falsy(Ink.touchable(note.by_id.f1))
    local saved = codec.decode(codec.encode(note:to_table()))
    T.eq(saved.elements[1].name, "Notes")
    T.eq(saved.elements[1].macField, "keep me")

    local remote = new_note()
    local changed, box = remote:apply_remote({ t = "add", note = remote.id, el = frame })
    T.truthy(changed)
    T.eq(remote.by_id.f1.name, "Notes", "a frame from the hub is stored in the visible element list")
    T.truthy(box[1] <= frame.x and box[2] < frame.y, "the redraw box includes the label above the frame")
end)

T.case("loading drops deleted elements, keeps unreadable ones apart and completes the rest", function()
    local doc = {
        type = "excalidraw", version = 2, elements = {
            { id = "a", type = "rectangle", x = 0, y = 0, width = 5, height = 5, strokeColor = "#1e1e1e", strokeWidth = 2 },
            { id = "b", type = "rectangle", x = 0, y = 0, width = 5, height = 5, isDeleted = true },
            { id = "c", type = "freedraw", x = 0, y = 0 },
            { id = "d", type = "diamond", x = 1, y = 2, width = 3, height = 4 },
            { type = "freedraw", x = 0, y = 0 },
        },
        appState = {}, files = {}, kobodraw = { format = 2, id = "n1", created = 1, updated = 2 },
    }
    local note, dropped = Ink.note_from_table(doc)
    T.eq(dropped, 2, "the deleted one and the one without an id")
    T.eq(ids(note.elements), "a,d")
    T.eq(note.elements[1].opacity, 100)
    T.eq(note.elements[1].roughness, 1)
    T.eq(#note.unread, 1)
    T.eq(note.unread[1].el.id, "c")
    T.eq(Ink.note_from_table({ type = "excalidraw", elements = {} }), nil)
end)

-- A document holding `elements`, of the note "n1".
T.case("elements the tablet cannot read stay unchanged in their place in the file, never shown or hit", function()
    local odd = { id = "s1", type = "freedraw", x = 1000, y = 1000, points = {}, customField = { deep = { 1, 2 } },
        updated = 50, strokeWidth = 2 }
    local future = { id = "z9", type = "hologram", x = "here", y = 0, updated = 60 }
    local doc = doc_of({
        future,
        { id = "a", type = "rectangle", x = 0, y = 0, width = 50, height = 50, strokeWidth = 2 },
        odd,
        { id = "d", type = "diamond", x = 100, y = 100, width = 30, height = 40, strokeWidth = 2 },
    })
    local note = Ink.note_from_table(doc, clock)
    T.eq(ids(note.elements), "a,d", "only what the tablet reads is shown")
    T.eq(note.by_id.s1, nil)
    T.eq(#note:hit_test(1000, 1000, 20), 0, "never hit")
    T.same(note:content_box(), { -1, -1, 131, 141 }, "not counted as content")
    T.eq(note:summary().files[1], nil)
    local t = note:to_table()
    T.eq(doc_ids(t), "z9,a,s1,d", "written back in their place")
    T.eq(t.elements[3], odd, "unchanged: the very table read")
    T.eq(t.elements[1], future)
    T.eq(odd.opacity, nil, "never completed with defaults")
    T.truthy(note:next_id("freedraw") ~= "s1", "a new element never takes its id")
    -- New ink goes after the last element, and the unreadable ones stay put.
    note:apply(Ink.change({}, { stroke(note, { 0, 5 }, { 0, 5 }) }))
    T.eq(doc_ids(note:to_table()):match("^z9,a,s1,d,"), "z9,a,s1,d,")
    -- An element they followed goes: they come before the one after it.
    note:apply(Ink.change({ note.by_id.a }, {}))
    T.eq(doc_ids(note:to_table()):match("^z9,s1,d,"), "z9,s1,d,")
    -- Clear and undo leave them alone.
    note:clear()
    T.eq(doc_ids(note:to_table()), "z9,s1")
    note:undo()
    T.eq(doc_ids(note:to_table()):match("^z9,s1,d,"), "z9,s1,d,")
    -- A round trip through the codec keeps them.
    local back = Ink.note_from_table(codec.decode(codec.encode(note:to_table())), clock)
    T.eq(doc_ids(back:to_table()):match("^z9,s1,d,"), "z9,s1,d,")
    T.eq(back.unread[2].el.customField.deep[2], 2)
end)

T.case("two elements with one id: the newer stays, the readable one on a tie, never both", function()
    local function rect(id, x, updated) return { id = id, type = "rectangle", x = x, y = 0, width = 5, height = 5,
        updated = updated } end
    local function odd(id, updated) return { id = id, type = "freedraw", x = 0, y = 0, updated = updated } end
    local note = Ink.note_from_table(doc_of({
        rect("old_first", 1, 10), rect("old_first", 2, 20),
        rect("tie", 3, 10), rect("tie", 4, 10),
        odd("bad_newer", 30), rect("bad_newer", 5, 20),
        rect("good_tie", 6, 10), odd("good_tie", 10),
        odd("good_newer", 10), rect("good_newer", 7, 40),
    }), clock)
    T.eq(note.by_id.old_first.x, 2, "the newer of two readable ones")
    T.eq(note.by_id.tie.x, 3, "the first of two equal ones")
    T.eq(note.by_id.bad_newer, nil, "an unreadable newer one wins")
    T.eq(note.unread_by_id.bad_newer.el.type, "freedraw")
    T.eq(note.by_id.good_tie.x, 6, "the readable one on a tie")
    T.eq(note.unread_by_id.good_tie, nil)
    T.eq(note.by_id.good_newer.x, 7)
    local seen = {}
    for _, el in ipairs(note:to_table().elements) do
        T.falsy(seen[el.id], "one element per id: " .. el.id)
        seen[el.id] = true
    end
end)

T.case("the hub's copy of an unreadable element: the newer or readable one wins, a delete takes it", function()
    local function odd(id, updated, tag) return { id = id, type = "freedraw", x = 0, y = 0, updated = updated, tag = tag } end
    local note = Ink.note_from_table(doc_of({
        { id = "a", type = "rectangle", x = 0, y = 0, width = 5, height = 5, updated = 10 },
        odd("u1", 100, "first"),
        { id = "b", type = "rectangle", x = 9, y = 0, width = 5, height = 5, updated = 10 },
    }), clock)
    -- An older readable copy loses; an equal or newer one takes its place.
    T.eq(note:put_remote(remote_box("u1", 1, 99)), false)
    T.eq(note.unread_by_id.u1.el.tag, "first")
    local stored, old = note:put_remote(remote_box("u1", 1, 100))
    T.truthy(stored)
    T.eq(old, nil, "nothing shown was replaced")
    T.eq(note.unread_by_id.u1, nil)
    T.eq(ids(note.elements), "a,u1,b", "where the unreadable one was")
    T.eq(doc_ids(note:to_table()), "a,u1,b")
    -- A newer unreadable copy from the hub replaces a readable one, which
    -- leaves the screen; an older one is ignored.
    T.eq(note:put_remote(odd("u1", 50, "older")), false)
    T.eq(note.by_id.u1.x, 1)
    stored, old = note:put_remote(odd("u1", 200, "newer"))
    T.truthy(stored)
    T.eq(old.x, 1, "the shown copy it replaced")
    T.eq(note.by_id.u1, nil)
    T.eq(ids(note.elements), "a,b")
    T.eq(doc_ids(note:to_table()), "a,u1,b", "in the same place")
    T.eq(note:put_remote(odd("u1", 200, "tie")), true, "a tie between two unreadable copies: the hub's")
    T.eq(note.unread_by_id.u1.el.tag, "tie")
    -- A new unreadable element from the hub is kept at the end.
    T.truthy(note:put_remote(odd("u2", 5, "new")))
    T.eq(doc_ids(note:to_table()), "a,u1,b,u2")
    -- Neither is ever shown; deleted ids stay deleted.
    note.deleted.u3 = 500
    T.eq(note:put_remote(odd("u3", 400)), false)
    T.eq(note:put_remote({ type = "freedraw", x = 0, y = 0 }), false, "no id")
    T.eq(note:put_remote(odd("u4", 1, nil)) and note.unread_by_id.u4 ~= nil, true)
    -- The hub deletes an unreadable element: it goes and is remembered.
    local removed, changed = note:delete_remote({ "u2", "nope" })
    T.eq(#removed, 0, "nothing shown went")
    T.eq(changed, true)
    T.eq(note.unread_by_id.u2, nil)
    T.eq(note.deleted.u2, clock())
    T.eq(doc_ids(note:to_table()), "a,u1,b,u4")
    removed, changed = note:delete_remote({ "nope" })
    T.eq(changed, false)
    -- A readable element that comes back by undo takes the place of an
    -- unreadable copy with its id: never two with one id.
    local c = X.box("c1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 10)
    note:apply(Ink.change({}, { c }))
    note:apply(Ink.change({ c }, {}))
    T.truthy(note:put_remote(odd("c1", 1e15)))
    note:undo()
    T.eq(note.by_id.c1, c)
    T.eq(note.unread_by_id.c1, nil)
end)

T.case("merging the hub's copy keeps unreadable elements of both sides by the same rules", function()
    local function odd(id, updated, tag) return { id = id, type = "freedraw", x = 0, y = 0, updated = updated, tag = tag } end
    local note = Ink.note_from_table(doc_of({
        { id = "a", type = "rectangle", x = 0, y = 0, width = 5, height = 5, updated = 10 },
        odd("mine", 10, "mine"),
        odd("both", 10, "tablet"),
        odd("fixed", 10, "tablet"),
        odd("erased", 10, "tablet"),
        { id = "spoilt", type = "rectangle", x = 0, y = 0, width = 5, height = 5, updated = 10 },
    }), clock)
    local doc = doc_of({
        odd("mac", 5, "mac"),
        { id = "a", type = "rectangle", x = 0, y = 0, width = 5, height = 5, updated = 10 },
        odd("both", 20, "hub"),
        { id = "fixed", type = "rectangle", x = 3, y = 0, width = 5, height = 5, updated = 10 },
        odd("spoilt", 30, "hub"),
    }, { erased = 50 })
    T.truthy(note:merge_document(doc))
    T.eq(note.unread_by_id.mac.el.tag, "mac", "new from the hub")
    T.eq(note.unread_by_id.both.el.tag, "hub", "the newer copy")
    T.eq(note.by_id.fixed.x, 3, "a readable copy wins a tie")
    T.eq(note.unread_by_id.fixed, nil)
    T.eq(note.unread_by_id.erased, nil, "deleted on the hub after its time")
    T.eq(note.by_id.spoilt, nil, "a newer unreadable copy replaces a readable one")
    T.eq(note.unread_by_id.spoilt.el.tag, "hub")
    T.eq(note.unread_by_id.mine.el.tag, "mine", "only the tablet's")
    local t = note:to_table()
    local seen = {}
    for _, el in ipairs(t.elements) do
        T.falsy(seen[el.id], "one element per id: " .. el.id)
        seen[el.id] = true
    end
    T.eq(doc_ids(t), "mac,a,both,fixed,spoilt,mine", "the tablet's own one after the document's")
    T.eq(note:merge_document(codec.decode(codec.encode(note:to_table()))), false, "nothing new the second time")
end)

T.case("the pictures of unreadable image elements count for keeping their files", function()
    local shown, hidden = string.rep("ab", 20), string.rep("cd", 20)
    local note = Ink.note_from_table(doc_of({
        X.image("i1", shown, 0, 0, 10, 10, 1, 1),
        { id = "i2", type = "image", x = 0, y = 0, width = 0, height = 10, fileId = hidden },
        { id = "i3", type = "image", x = 0, y = 0, width = 5, height = 10, fileId = "../bad" },
    }), clock)
    T.eq(table.concat(note:file_ids(), ","), shown, "the note shows one picture")
    T.eq(table.concat(note:file_ids(true), ","), shown .. "," .. hidden, "and keeps the file of another")
end)

T.case("pictures: validated, locked against the eraser, placed below, files kept", function()
    local X = require("kobodraw.excalidraw")
    local codec = require("kobodraw.jsoncodec")
    local file_id = string.rep("0f", 20)
    local pic = X.image("i1", file_id, 0, 0, 100, 50, 1, 1, { kobodraw_role = "screen" })
    T.truthy(Ink.validate_element(pic))
    T.eq(pic.locked, true)
    T.eq(pic.status, "saved")
    T.falsy(Ink.validate_element(X.image("i2", "../etc", 0, 0, 1, 1, 1, 1)))
    T.falsy(Ink.validate_element(X.image("i3", file_id, 0, 0, 0, 1, 1, 1)))
    T.falsy(Ink.element_hit(pic, 50, 25, 10))

    local note = Ink.new_note{ id = "n", name = "n", created = 1, updated = 1 }
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1) }))
    note:apply(Ink.change({}, { pic }, false, 1))
    T.eq(note.elements[1].id, "i1")
    note:undo()
    T.eq(#note.elements, 1)
    note:redo()
    T.eq(note.elements[1].id, "i1")
    note.files[file_id] = { mimeType = "image/png", id = file_id, created = 5 }

    local t = codec.decode(codec.encode(note:to_table()))
    T.eq(t.files[file_id].mimeType, "image/png")
    t.files[file_id].dataURL = "data:image/png;base64,AAAA"
    local back = Ink.note_from_table(t)
    T.eq(back.files[file_id].dataURL, nil)
    T.eq(back:file_ids()[1], file_id)
    T.eq(back:summary().files[1], file_id)

    local other = string.rep("1e", 20)
    local fresh = Ink.new_note{ id = "n", name = "n", created = 1, updated = 1 }
    fresh:merge_document({ elements = {}, files = { [other] = { mimeType = "image/jpeg", id = other } },
        kobodraw = { id = "n" } })
    T.eq(fresh.files[other].mimeType, "image/jpeg")
end)

T.case("the summary of a page of a flowing book says what ink follows a word and where the page ends; other notes say neither", function()
    local WordAnchor = require("kobodraw.word_anchor")
    local note = Ink.new_note{ id = "n", name = "n", created = 1, updated = 1,
        page = { n = 3, w = 600, h = 800, layout = "1012 30 600x800",
            anchor = { from = "/body/p[1]", to = "/body/p[2]", text = "words" } } }
    local s = note:summary()
    T.same({ s.placed, s.loose, s.unplaced, s.anchor, s.anchor_to }, { 0, 0, 0, "/body/p[1]", "/body/p[2]" })
    local a, b = X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1), X.box("r2", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1)
    WordAnchor.fresh(a, WordAnchor.make(a, nil))
    note:apply(Ink.change({}, { a, b }))
    s = note:summary()
    T.same({ s.placed, s.loose, s.unplaced }, { 2, 1, 0 }, "on a page without words the other keeps its place too")
    note.page.layout, note.page.anchor = nil, nil
    s = note:summary()
    T.eq(s.placed, nil, "a page of a PDF")
    T.eq(s.loose, nil)
end)

T.case("finding the word of old ink never beats an edit or a deletion made elsewhere, which keep or lose the word", function()
    local WordAnchor = require("kobodraw.word_anchor")
    local word = { from = "/body/p[1]/text().5", to = "/body/p[1]/text().9", box = { 0, 0, 5, 5 } }
    local function els()
        return { X.box("a", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 100), X.box("b", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 100),
            X.box("c", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 100) }
    end
    -- The tablet found the words long after the Mac moved a and deleted b.
    local function tablet()
        local note = Ink.new_note{ id = "n", name = "n", created = 1, updated = 1, elements = {}, clock = function() return 9000 end }
        note:apply(Ink.change({}, els()))
        local old, new = {}, {}
        for i, el in ipairs(note.elements) do
            old[i], new[i] = el, WordAnchor.with(el, WordAnchor.make(el, word))
        end
        note:apply_quiet(Ink.change(old, new, true))
        return note
    end
    local mac = els()
    mac[1] = X.moved(mac[1], 40, 0, 200)
    local note = tablet()
    note:merge_document({ elements = { mac[1], mac[3] }, files = {}, kobodraw = { id = "n", updated = 2, deleted = { b = 200 } } })
    T.eq(note.by_id.a.x, 40, "the move stays")
    T.eq(note.by_id.b, nil, "the deleted one stays away")
    T.eq(WordAnchor.of(note.by_id.a).from, word.from, "the moved one keeps its old word")
    T.truthy(WordAnchor.loose(note.by_id.a), "until it is asked for again")
    T.eq(WordAnchor.of(note.by_id.c).from, word.from, "the same version on both sides: the one with the word")
    note = tablet()
    T.truthy((note:put_remote(X.moved(els()[1], 40, 0, 200))), "one change at a time")
    T.eq(note.by_id.a.x, 40)
    T.eq(WordAnchor.of(note.by_id.a).from, word.from)
end)
