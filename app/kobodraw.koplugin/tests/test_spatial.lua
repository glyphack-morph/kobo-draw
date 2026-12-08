local T = require("helper")
local Spatial = require("kobodraw.spatial")
local Ink = require("kobodraw.ink")
local X = require("kobodraw.excalidraw")
local G = require("kobodraw.geometry")

local function clock() return 1762700500123 end

local function new_note()
    return Ink.new_note{ id = "20261109-143012-k7x2", name = "Test", created = 1762700000,
        updated = 1762700000, clock = clock }
end

-- A random box: mostly small, some wide, tall, huge or far away.
local function random_box()
    local r = math.random()
    local x, y = math.random() * 20000 - 10000, math.random() * 20000 - 10000
    local w, h
    if r < 0.6 then
        w, h = math.random() * 300, math.random() * 300
    elseif r < 0.75 then
        w, h = math.random() * 5000, math.random() * 40
    elseif r < 0.9 then
        w, h = math.random() * 40, math.random() * 5000
    elseif r < 0.97 then
        w, h = math.random() * 3e6, math.random() * 3e6
    else
        x, y = x * 1e9, y * 1e9
        w, h = math.random() * 100, math.random() * 100
    end
    return { x, y, x + w, y + h }
end

local function sorted_names(list, n)
    local out = {}
    for i = 1, n do out[i] = list[i].name end
    table.sort(out)
    return table.concat(out, ",")
end

T.case("spatial queries match a linear scan through inserts and removals", function()
    math.randomseed(11)
    local index = Spatial.new()
    local live, boxes = {}, {}
    local made = 0
    local out = {}
    for step = 1, 3000 do
        local r = math.random()
        if r < 0.55 or #live == 0 then
            made = made + 1
            local el = { name = "e" .. made }
            boxes[el] = random_box()
            index:insert(el, boxes[el])
            live[#live + 1] = el
        elseif r < 0.75 then
            local k = math.random(#live)
            local el = live[k]
            T.truthy(index:remove(el))
            T.falsy(index:remove(el), "removed twice")
            live[k] = live[#live]
            live[#live] = nil
        elseif r < 0.85 then
            -- A replacement: same element, new box.
            local el = live[math.random(#live)]
            boxes[el] = random_box()
            index:insert(el, boxes[el])
        else
            local q = step % 50 == 0 and { -math.huge, -math.huge, math.huge, math.huge } or random_box()
            local n = index:query(q[1], q[2], q[3], q[4], out)
            local want = {}
            for _, el in ipairs(live) do
                if G.box_intersects(boxes[el], q) then
                    want[#want + 1] = el
                end
            end
            T.eq(n, #want, "count at step " .. step)
            T.eq(sorted_names(out, n), sorted_names(want, #want), "step " .. step)
            for _, el in ipairs(live) do
                T.eq(index:found(el), G.box_intersects(boxes[el], q), "found " .. el.name)
            end
        end
    end
    T.eq(index.count, #live)
end)

T.case("spatial index counts boxes on cell edges and ignores NaN boxes", function()
    local index = Spatial.new()
    local a, b, c = { name = "a" }, { name = "b" }, { name = "c" }
    index:insert(a, { 0, 0, 256, 256 })
    index:insert(b, { 256, 256, 300, 300 })
    index:insert(c, { 0 / 0, 0, 10, 10 })
    local out = {}
    T.eq(index:query(256, 256, 256, 256, out), 2)
    T.eq(index:query(-10, -10, -1, -1, out), 0)
    T.eq(index:query(-math.huge, -math.huge, math.huge, math.huge, out), 2)
    T.truthy(index:contains(c))
    T.truthy(index:remove(c))
end)

local function box_el(note, x, y, w)
    return X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, x, y, x + (w or 10), y + (w or 10), 1, 100)
end

local function names(list)
    local out = {}
    for i, el in ipairs(list) do out[i] = el.id end
    return table.concat(out, ",")
end

-- Elements meeting a box, by a scan of the whole note in drawing order.
local function scan(note, box)
    local out = {}
    for _, el in ipairs(note.elements) do
        if G.box_intersects(Ink.element_bbox(el, note.measure_text), box) then
            out[#out + 1] = el
        end
    end
    return out
end

local function check_note(note, what)
    for i, el in ipairs(note.elements) do
        T.eq(note:index_of(el.id), i, what .. ": index_of " .. el.id)
    end
    T.eq(note:index_of("missing"), nil)
    for _, box in ipairs({ { 0, 0, 2000, 2000 }, { 100, 100, 160, 160 }, { -5, -5, 5, 5 },
        { 900, 0, 950, 3000 } }) do
        T.eq(names(note:elements_in_box(box)), names(scan(note, box)), what)
    end
end

T.case("the note keeps its index and order through every kind of change", function()
    math.randomseed(5)
    local note = new_note()
    for _ = 1, 60 do
        note:apply(Ink.change({}, { box_el(note, math.random(0, 1500), math.random(0, 1500), math.random(4, 300)) }))
    end
    check_note(note, "inserted")
    -- Replace a few in place, as a move does.
    for _ = 1, 10 do
        local old = note.elements[math.random(#note.elements)]
        local new = X.moved(old, math.random(-200, 200), math.random(-200, 200), 200)
        note:apply(Ink.change({ old }, { new }, true))
    end
    check_note(note, "replaced")
    for _ = 1, 6 do note:undo() end
    check_note(note, "undone")
    for _ = 1, 3 do note:redo() end
    check_note(note, "redone")
    -- Inserting between neighbours many times exhausts the key gaps.
    for _ = 1, 80 do
        local old = note.elements[2]
        note:apply(Ink.change({ old }, { X.moved(old, 1, 1, 300) }, true))
    end
    check_note(note, "renumbered")
    note:put_remote({ id = note.elements[3].id, type = "rectangle", x = 950, y = 950, width = 40,
        height = 40, strokeColor = "#e03131", strokeWidth = 2, updated = 1e15 })
    note:put_remote({ id = "remote1", type = "rectangle", x = 120, y = 120, width = 10,
        height = 10, strokeColor = "#e03131", strokeWidth = 2, updated = 1e15 })
    check_note(note, "remote")
    note:delete_remote({ note.elements[1].id, "remote1" })
    check_note(note, "remote deleted")
    note:clear()
    check_note(note, "cleared")
    T.eq(#note:elements_in_box({ -1e9, -1e9, 1e9, 1e9 }), 0)
    note:undo()
    check_note(note, "clear undone")
end)

T.case("elements_in_box reuses the table it is given", function()
    local note = new_note()
    note:apply(Ink.change({}, { box_el(note, 0, 0), box_el(note, 100, 0), box_el(note, 200, 0) }))
    local out = note:elements_in_box({ -5, -5, 500, 50 })
    T.eq(#out, 3)
    T.eq(note:elements_in_box({ 95, -5, 115, 5 }, out), out)
    T.eq(names(out), "r2")
    T.eq(out[2], nil)
end)

T.case("a changed text measure rebuilds the boxes", function()
    local note = new_note()
    note:apply(Ink.change({}, { X.text("t1", "#1e1e1e", 0, 0, "ab", 10, 1, 1) }))
    T.eq(#note:elements_in_box({ 100, 0, 110, 5 }), 0)
    note.measure_text = function() return 200, 14 end
    T.eq(names(note:elements_in_box({ 100, 0, 110, 5 })), "t1")
end)
