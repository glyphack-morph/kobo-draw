local T = require("helper")

-- Stand-ins for the KOReader modules canvas_tools.lua uses: a clock the
-- test sets, a scheduler that only records, and a screen buffer.
local clock = { now = 0 }
local scheduled = {}
package.loaded["ui/time"] = (function()
    return { now = function() return clock.now end, to_s = function(t) return t end }
end)()
package.loaded["ui/uimanager"] = (function()
    return {
        scheduleIn = function(__, sec, fn) scheduled[#scheduled + 1] = { at = clock.now + sec, fn = fn } end,
        unschedule = function(__, fn)
            for i = #scheduled, 1, -1 do
                if scheduled[i].fn == fn then table.remove(scheduled, i) end
            end
        end,
    }
end)()
package.loaded["device"] = (function() return { screen = { bb = {} } } end)()

local G = require("kobodraw.geometry")
local Ink = require("kobodraw.ink")
local P = require("kobodraw.protocol")
local Paper = require("kobodraw.paper")
local Tools = require("kobodraw.canvas_tools")
local X = require("kobodraw.excalidraw")

-- Runs the tasks that are due by the clock.
local function run_due()
    local due = {}
    for i = #scheduled, 1, -1 do
        if scheduled[i].at <= clock.now + 1e-9 then
            due[#due + 1] = table.remove(scheduled, i).fn
        end
    end
    for __, fn in ipairs(due) do fn() end
end

-- A canvas with just what the tools touch; calls are recorded in `log`.
local function fake_canvas(fields)
    local c = {
        log = {}, active = true, writing = nil, sw = 1000, sh = 1000,
        view = G.Viewport.new(0, 0, 1),
        note = Ink.new_note{ id = "n", clock = function() return 1762700500123 end },
        points = P.PointBuffer.new(64),
        pen = { down = true, mode = "draw", last_sx = 0, last_sy = 0, pixel_w = 4, color_hex = "#1e1e1e",
            stroke_width = 1, preview_x = 0, preview_y = 0, preview_w = 0, preview_h = 0 },
        refresh = { x = 0, y = 0, w = 0, h = 0, pending = 0 },
        state = { style = {} },
        settings = { get = function(__, key) return key == "snap_shapes" end },
        taps = { reset = function() end },
        renderer = { color = function() return 0 end, set_clip = function() end, segment = function() end,
            hide = function() end },
    }
    setmetatable(c, { __index = Tools })
    c.snap_fn = function() c:snap_fire() end
    local function rec(name)
        return function(self, ...) self.log[#self.log + 1] = { name, ... } end
    end
    for __, name in ipairs({ "preview_element", "add_shape", "redraw_rect", "send_fast_refresh", "deselect",
        "paint_chrome_over",
        "select", "show_rect", "queue_refresh", "flush_refresh", "dbgf", "full_repaint", "selection_changed",
        "sync_effects", "after_change", "check_background" }) do
        c[name] = rec(name)
    end
    function c:drawable_top() return 0 end
    function c:ink_top() return 0 end
    function c:drawable_left() return 0 end
    function c:drawable_right() return c.sw end
    function c:in_ink_area() return true end
    function c:take_shape_preview() return 10, 10, 100, 100 end
    function c:selection_area() return 0, 0, 10, 10 end
    c.autosaver = { mark_dirty = function() c.log[#c.log + 1] = { "mark_dirty" } end }
    for k, v in pairs(fields or {}) do c[k] = v end
    return c
end

local function called(c, name)
    for __, entry in ipairs(c.log) do
        if entry[1] == name then return entry end
    end
    return nil
end

-- Draws points through snap_watch as pen samples at 100 per second.
local function draw(c, pts)
    for __, p in ipairs(pts) do
        clock.now = clock.now + 0.01
        c.points:push(p[1], p[2], 0.5)
        c:snap_watch(p[1], p[2], clock.now)
        c.pen.last_sx, c.pen.last_sy = p[1], p[2]
    end
end

local function line_points(x1, y1, x2, y2, n)
    local out = {}
    for i = 0, n do out[#out + 1] = { x1 + (x2 - x1) * i / n, y1 + (y2 - y1) * i / n } end
    return out
end

T.case("a stroke that rests at its end snaps to a line that then follows the pen", function()
    scheduled = {}
    clock.now = 100
    local c = fake_canvas()
    c.points:push(100, 100, 0.5)
    c:snap_arm(100, 100, clock.now)
    c.pen.last_sx, c.pen.last_sy = 100, 100
    draw(c, line_points(100, 100, 400, 100, 30))
    T.eq(#scheduled, 1, "one timer for the whole stroke")
    -- The pen rests, jittering a little, for the snap time.
    for i = 1, 60 do
        clock.now = clock.now + 0.01
        local x, y = 400 + (i % 3) - 1, 100 + (i % 2)
        c.points:push(x, y, 0.5)
        c:snap_watch(x, y, clock.now)
        c.pen.last_sx, c.pen.last_sy = x, y
        run_due()
    end
    T.eq(c.pen.mode, "snap")
    T.eq(c.pen.snap.kind, "line")
    T.eq(c.points.count, 0, "the freehand stroke is dropped")
    local preview = called(c, "preview_element")
    T.eq(preview[2].type, "line")
    T.truthy(c.pen.preview_w > 300, "the preview wipes the stroke's area")
    -- The far end follows the pen.
    clock.now = clock.now + 0.1
    c:snap_move(420, 180, clock.now)
    T.near(c.pen.snap.x2, 420)
    T.near(c.pen.snap.y2, 180)
    c:snap_commit()
    local added = called(c, "add_shape")
    T.eq(added[2].type, "line")
    T.eq(added[2].points[2][1], 320)
    T.eq(added[2].points[2][2], 80)
    T.eq(c.pen.snap, nil)
end)

T.case("a snapped line ends where the pen lifts, even between preview redraws", function()
    scheduled = {}
    clock.now = 150
    local c = fake_canvas()
    c.pen.mode = "snap"
    c.pen.snap = { kind = "line", x1 = 100, y1 = 100, x2 = 400, y2 = 100 }
    c.pen.last_redraw = clock.now
    c.pen.last_sx, c.pen.last_sy = 400, 100
    -- Moved again 10 ms after the last preview: too soon to redraw it.
    clock.now = clock.now + 0.01
    c:snap_move(500, 200, clock.now)
    T.eq(called(c, "preview_element"), nil, "no redraw yet")
    c:snap_commit()
    local el = called(c, "add_shape")[2]
    T.eq(el.points[2][1], 400)
    T.eq(el.points[2][2], 100)
end)

T.case("a pen still moving keeps the timer waiting, a scribble never snaps", function()
    scheduled = {}
    clock.now = 200
    local c = fake_canvas()
    c.points:push(0, 0, 0.5)
    c:snap_arm(0, 0, clock.now)
    -- A zigzag that keeps moving for two seconds.
    local pts = {}
    for i = 1, 200 do pts[i] = { (i % 20) * 15, i * 2 } end
    for __, p in ipairs(pts) do
        draw(c, { p })
        run_due()
    end
    T.eq(c.pen.mode, "draw")
    T.eq(#scheduled, 1, "the timer waits on, once")
    -- It rests now, but a zigzag is no shape.
    clock.now = clock.now + 1
    run_due()
    T.eq(c.pen.mode, "draw")
    T.eq(called(c, "preview_element"), nil)
end)

T.case("a short stroke, write in box mode or the setting off never snaps", function()
    for __, case in ipairs({
        { name = "short", pts = line_points(0, 0, 30, 0, 10) },
        { name = "writing", writing = {}, pts = line_points(0, 0, 300, 0, 30) },
        { name = "off", off = true, pts = line_points(0, 0, 300, 0, 30) },
    }) do
        scheduled = {}
        clock.now = 300
        local c = fake_canvas{ writing = case.writing }
        if case.off then
            c.settings = { get = function() return false end }
        end
        c.points:push(0, 0, 0.5)
        c:snap_arm(0, 0, clock.now)
        draw(c, case.pts)
        clock.now = clock.now + 2
        run_due()
        T.eq(c.pen.mode, "draw", case.name)
    end
end)

T.case("a closed stroke snaps to an ellipse that stays put", function()
    scheduled = {}
    clock.now = 400
    local c = fake_canvas()
    local pts = {}
    for i = 0, 60 do
        local a = 2 * math.pi * i / 58
        pts[#pts + 1] = { 300 + 150 * math.cos(a), 300 + 90 * math.sin(a) }
    end
    c.points:push(pts[1][1], pts[1][2], 0.5)
    c:snap_arm(pts[1][1], pts[1][2], clock.now)
    draw(c, pts)
    clock.now = clock.now + 0.7
    run_due()
    T.eq(c.pen.mode, "snap")
    T.eq(c.pen.snap.kind, "ellipse")
    c:snap_move(900, 900, clock.now + 1)
    T.near(c.pen.snap.x2, 450, 1)
    c:snap_commit()
    local el = called(c, "add_shape")[2]
    T.eq(el.type, "ellipse")
    T.near(el.width, 300, 2)
    T.near(el.height, 180, 2)
end)

T.case("a lasso selects what it goes around and a tap selects what is under it", function()
    local c = fake_canvas()
    local note = c.note
    local el = X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, 100, 100, 200, 200, 1, 1)
    note:apply(Ink.change({}, { el }))
    c:lasso_begin(50, 50)
    for __, p in ipairs({ { 250, 50 }, { 250, 250 }, { 50, 250 } }) do
        c:lasso_move(p[1], p[2], 1)
    end
    c:lasso_end(24)
    T.same(called(c, "select")[2], { el.id })
    T.eq(c.pen.lasso, nil)
    T.truthy(called(c, "show_rect"), "the lasso is wiped")
    c.log = {}
    c:lasso_begin(102, 150)
    c:lasso_move(104, 152, 1)
    c:lasso_end(24)
    T.same(called(c, "select")[2], { el.id }, "a tap on the outline")
    c.log = {}
    c:lasso_begin(600, 600)
    c:lasso_end(24)
    T.eq(called(c, "select"), nil, "a tap on empty space")
end)

T.case("a tap with Select picks the picture under the pen when no item is there", function()
    local c = fake_canvas()
    local note = c.note
    local function picture(x, y, w, h, custom)
        local el = X.image(note:next_id("image"), "0123456789abcdef0123456789abcdef01234567", x, y, w, h, 1,
            1762700500123, custom)
        note:apply(Ink.change({}, { el }))
        return el
    end
    local function tap(x, y)
        c.log = {}
        c:lasso_begin(x, y)
        c:lasso_end(24)
        local call = called(c, "select")
        return call and call[2]
    end
    local low = picture(100, 100, 400, 300)
    local high = picture(300, 200, 300, 300)
    local ink = X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, 150, 150, 200, 200, 1, 1)
    note:apply(Ink.change({}, { ink }))
    T.same(tap(120, 120), { low.id }, "the picture under the pen")
    T.same(tap(400, 250), { high.id }, "the topmost of two pictures")
    T.same(tap(150, 175), { ink.id }, "a shape on the picture wins")
    T.eq(tap(700, 700), nil, "empty space")
    local header = picture(700, 100, 100, 100, { kobodraw_card = { id = "c1", part = "picture" } })
    T.same(tap(750, 150), { header.id }, "a card header picture is picked itself, locked")
    T.eq(c:picture_at(750, 150), nil, "but never found by the held eraser")
end)

T.case("a card header blocks a tap like an opaque thing: nothing under it is picked, what lies on it is", function()
    local c = fake_canvas()
    local note = c.note
    local card = { id = "c1", x = 0, w = 600, part = "picture" }
    local function add(el)
        note:apply(Ink.change({}, { el }))
        return el
    end
    local function picture(x, y, w, h, custom)
        return add(X.image(note:next_id("image"), "0123456789abcdef0123456789abcdef01234567", x, y, w, h, 1,
            1762700500123, custom))
    end
    local function tap(x, y)
        c.log = {}
        c:lasso_begin(x, y)
        c:lasso_end(24)
        local call = called(c, "select")
        return call and call[2]
    end
    local below = picture(50, 50, 500, 400)
    local ink_below = add(X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, 380, 120, 420, 160, 1, 1))
    local head = picture(100, 100, 300, 200, { kobodraw_card = card })
    local label = add(X.text(note:next_id("text"), "#868e96", 100, 320, "Ch. One, p. 4", 20, 1, 1))
    label.locked = true
    label.customData = { kobodraw_card = { id = "c1", x = 0, w = 600, part = "label" } }
    T.same(tap(200, 200), { head.id }, "a tap on the header picture picks it, no picture under it")
    T.eq(c:picture_at(200, 200), nil, "nor does a held eraser find one")
    T.same(tap(399, 140), { head.id }, "nor a shape under its edge")
    T.eq(c:element_at(399, 140, 24), nil, "nor does a resting pen")
    T.same(tap(120, 330), { label.id }, "the label blocks the same way")
    T.same(tap(480, 400), { below.id }, "beside the header the picture under it is picked")
    local ink_above = add(X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, 180, 180, 220, 220, 1, 1))
    T.same(tap(180, 200), { ink_above.id }, "a shape drawn on the header is picked")
    T.truthy(ink_below)
end)

T.case("a tap with Select picks a locked element, the topmost of it and a picture; nothing else finds it", function()
    local c = fake_canvas()
    local note = c.note
    local function tap(x, y)
        c.log = {}
        c:lasso_begin(x, y)
        c:lasso_end(24)
        local call = called(c, "select")
        return call and call[2]
    end
    local pic = X.image(note:next_id("image"), "0123456789abcdef0123456789abcdef01234567", 100, 100, 400, 300, 1,
        1762700500123)
    local rect = X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, 150, 150, 250, 250, 1, 1)
    rect.locked = true
    local ink = X.freedraw(note:next_id("freedraw"), "#1e1e1e", 2, { 600, 700 }, { 600, 600 }, { 0.5, 0.5 }, 1, 1)
    ink.locked = true
    note:apply(Ink.change({}, { pic, rect, ink }))
    T.same(tap(150, 200), { rect.id }, "the locked shape's outline, over a picture")
    T.same(tap(200, 200), { pic.id }, "inside an unfilled locked shape the picture under it")
    T.same(tap(650, 610), { ink.id }, "a locked stroke within reach of the pen")
    T.eq(tap(650, 700), nil, "empty space")
    T.eq(c:element_at(150, 200, 24), nil, "a resting pen never finds it")
    T.eq(c:picture_at(150, 200), pic, "nor does the held eraser, which finds the picture")
    T.eq(c:picture_at(650, 610), nil)
end)

T.case("Delete leaves a locked selection", function()
    local Selection = require("kobodraw.selection")
    local c = fake_canvas{ pen = { down = false } }
    local note = c.note
    local a = X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 1)
    a.locked = true
    note:apply(Ink.change({}, { a }))
    c.selection = Selection.new(note, { a.id })
    T.falsy(c:selection_deletable())
    c:delete_selection()
    T.eq(#note.elements, 1)
    T.truthy(c.selection, "the selection stays")
end)

T.case("Delete removes the selection and its texts as one undo step", function()
    local Selection = require("kobodraw.selection")
    local c = fake_canvas{ pen = { down = false } }
    local note = c.note
    local a = X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, 0, 0, 10, 10, 1, 1)
    local b = X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, 20, 0, 30, 10, 1, 1)
    note:apply(Ink.change({}, { a, b }))
    c.selection = Selection.new(note, { a.id, b.id })
    c:delete_selection()
    T.eq(#note.elements, 0)
    T.eq(c.selection, nil)
    note:undo()
    T.eq(#note.elements, 2)
end)

T.case("picking a page pattern changes the note and repaints once", function()
    local c = fake_canvas()
    c.sync = { send_saved = function(_, id) c.log[#c.log + 1] = { "send_saved", id } end }
    c.renderer.paper = Paper.new(c.renderer, "none")
    c:set_paper("grid")
    T.eq(Paper.of(c.note), "grid")
    T.eq(c.renderer.paper.kind, "grid")
    T.truthy(called(c, "full_repaint"))
    T.truthy(called(c, "after_change"))
    T.eq(called(c, "send_saved")[2], c.note.id, "the Mac gets the pattern with the whole note")
    c.log = {}
    c:set_paper("grid")
    T.eq(called(c, "full_repaint"), nil)
end)
