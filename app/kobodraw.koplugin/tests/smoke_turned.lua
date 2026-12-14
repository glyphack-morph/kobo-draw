--[[
Smoke test of elements turned on the computer (Excalidraw's angle): they
arrive from the Mac, show turned on the screen, are found where they show
by a resting pen, a Select tap, the erasers and the lasso, and keep their
angle and place through a move, a resize, a restyle, the pixel eraser and
saving. The screen must equal a full render after each step. Run on its
own:

  luajit tests/smoke_turned.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_turned.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")

local plugin = KoboDraw:new{}
local shared = plugin.shared
local pi = math.pi

local function new_canvas()
    for _, key in ipairs({ "color", "width", "text_size", "style" }) do
        shared.settings:set(key, nil)
    end
    plugin:new_note()
    Env.tick()
    return Canvas.current()
end

-- The pixels of the rect x, y, w, h of a buffer that are not white.
local function inked(bb, x, y, w, h)
    local n = 0
    for py = y, y + h - 1 do
        for px = x, x + w - 1 do
            local p = bb:getPixel(px, py):getColorRGB32()
            if p.r ~= 0xFF or p.g ~= 0xFF or p.b ~= 0xFF then
                n = n + 1
            end
        end
    end
    return n
end

-- An element turned by `angle` arriving from the Mac. Returns the note's
-- copy.
local function from_mac(c, el, angle)
    el.angle = angle
    el.updated = c.note:now_ms() + 1000
    c:on_remote({ t = "add", note = c.note.id, el = el })
    Env.advance(2)
    return c.note.by_id[el.id]
end

local function rect(c, x1, y1, x2, y2, angle, kind)
    return from_mac(c, Excalidraw.box(c.note:next_id("rectangle"), kind or "rectangle", "#1e1e1e", 2,
        x1, y1, x2, y2, 1, 1), angle)
end

local function line(c, xs, ys, angle)
    local ps = {}
    for i = 1, #xs do ps[i] = 0.5 end
    return from_mac(c, Excalidraw.freedraw(c.note:next_id("freedraw"), "#1e1e1e", 2, xs, ys, ps, 1, 1), angle)
end

T.case("turned strokes, shapes, arrows and text show turned, the way a full render draws them", function()
    local c = new_canvas()
    -- 200 by 20 turned a quarter around (200, 310): shows from x 190 to
    -- 210 and from y 210 to 410.
    rect(c, 100, 300, 300, 320, pi / 2)
    T.truthy(inked(c.canvas_bb, 185, 205, 30, 210) > 300, "the rectangle shows upright")
    T.eq(inked(c.canvas_bb, 95, 290, 80, 40), 0, "nothing where its left end was")
    -- A stroke from (350, 300) to (550, 300), turned: from (450, 200) to
    -- (450, 400).
    line(c, { 350, 400, 450, 500, 550 }, { 300, 300, 300, 300, 300 }, pi / 2)
    T.truthy(inked(c.canvas_bb, 440, 205, 20, 190) > 300, "the stroke shows upright")
    T.eq(inked(c.canvas_bb, 350, 290, 80, 20), 0, "nothing where it lay")
    -- A filled ellipse, a dashed diamond and an arrow, turned an eighth.
    local e = Excalidraw.box(c.note:next_id("ellipse"), "ellipse", "#1e1e1e", 2, 60, 450, 260, 530, 1, 1)
    e.backgroundColor = "#a5d8ff"
    from_mac(c, e, pi / 4)
    local d = Excalidraw.box(c.note:next_id("diamond"), "diamond", "#1e1e1e", 2, 320, 450, 520, 530, 1, 1)
    d.strokeStyle = "dashed"
    from_mac(c, d, pi / 4)
    from_mac(c, Excalidraw.linear(c.note:next_id("arrow"), "arrow", "#1e1e1e", 2, 100, 700, 300, 700, 1, 1), pi / 4)
    -- A text, a quarter turned around the middle of its box.
    local t = from_mac(c, Excalidraw.text(c.note:next_id("text"), "#1e1e1e", 400, 640, "Hello", 20, 1, 1), pi / 2)
    local mx, my = t.x + t.width / 2, t.y + t.height / 2
    T.truthy(inked(c.canvas_bb, math.floor(mx - 10), math.floor(my - t.width / 2), 20, 15) > 20,
        "the text runs down the screen")
    T.eq(inked(c.canvas_bb, math.ceil(mx + t.height / 2) + 2, 640, 20, 25), 0,
        "nothing where the end of its line was")
    Env.shows_full_render(c, "turned elements")
    -- Fast drag frames draw them turned too.
    local rough = Env.full_render(c, true)
    T.truthy(inked(rough, 185, 205, 30, 210) > 300, "a rough frame shows the rectangle upright")
    T.eq(inked(rough, 95, 290, 80, 40), 0)
    rough:free()
    Env.check_errors()
end)

T.case("a resting pen, the erasers and the lasso find a turned element where it shows", function()
    local c = new_canvas()
    local r = rect(c, 100, 300, 300, 320, pi / 2)
    -- Where its left end was before the turn: nothing.
    Env.pen_down(105, 310, 1000)
    Env.advance(0.7)
    Env.pen_up(105, 310)
    Env.advance(1)
    T.falsy(c.selection, "nothing where it was")
    Env.hold_select(c, 191, 300)
    T.same(c.selection.ids, { r.id }, "its side where it shows")
    local box = c.note:bbox(r)
    local sb = c.selection:box()
    for i = 1, 4 do
        T.near(sb[i], box[i], 1e-9, "the frame holds it as it shows")
    end
    c:deselect()
    Env.advance(1)
    Env.pen_tool = 2
    Env.stroke({ 110, 300, 140, 320 })
    T.truthy(c.note.by_id[r.id], "the eraser where it was takes nothing")
    Env.stroke({ 180, 409, 220, 410 })
    Env.pen_tool = 1
    T.falsy(c.note.by_id[r.id], "the eraser over its bottom end takes it")
    c:on_button("undo")
    Env.advance(1)
    local s = line(c, { 350, 400, 450, 500, 550 }, { 300, 300, 300, 300, 300 }, pi / 2)
    c:on_button("select")
    Env.stroke({ 340, 280, 560, 280, 560, 320, 340, 320, 340, 280 })
    T.falsy(c.selection, "a loop round where the stroke was picks nothing")
    Env.stroke({ 420, 190, 480, 190, 480, 410, 420, 410, 420, 190 })
    T.truthy(c.selection, "a loop round where it shows")
    T.same(c.selection.ids, { s.id })
    c:deselect()
    c:on_button("pen")
    Env.advance(2)
    Env.shows_full_render(c, "after finding them")
    Env.check_errors()
end)

T.case("a move, a resize, a restyle and the pixel eraser keep the angle and the place", function()
    local c = new_canvas()
    local r = rect(c, 100, 300, 300, 320, pi / 2)
    Env.hold_select(c, 191, 300, 0)
    -- Move it 100 to the right from inside its frame.
    Env.pen_down(200, 300, 1000)
    for i = 1, 5 do
        Env.advance(0.05)
        Env.pen_move(200 + 20 * i, 300, 1000)
    end
    Env.pen_up(300, 300)
    Env.advance(1)
    local moved = c.note.by_id[r.id]
    T.eq(moved.angle, pi / 2, "a move keeps the angle")
    T.near(moved.x, r.x + 100, 0.01)
    T.truthy(inked(c.canvas_bb, 285, 205, 30, 210) > 300, "it shows where it went")
    T.eq(inked(c.canvas_bb, 185, 205, 20, 210), 0, "and no more where it was")
    -- Resize from the south east corner.
    local hd = c.selection:handles(c.view)[4]
    Env.pen_down(hd.x, hd.y, 1000)
    for i = 1, 5 do
        Env.advance(0.05)
        Env.pen_move(hd.x + 10 * i, hd.y + 10 * i, 1000)
    end
    Env.pen_up(hd.x + 50, hd.y + 50)
    Env.advance(1)
    local resized = c.note.by_id[r.id]
    T.eq(resized.angle, pi / 2, "a resize keeps the angle")
    T.near(resized.height / resized.width, r.height / r.width, 0.01, "and the proportions")
    T.truthy(resized.width > r.width)
    -- A new colour keeps it as well.
    c:restyle_selection("strokeColor", "#e03131")
    T.eq(c.note.by_id[r.id].angle, pi / 2, "a restyle keeps the angle")
    c:deselect()
    Env.advance(2)
    Env.shows_full_render(c, "after move, resize and restyle")
    -- The pixel eraser through the middle of a turned stroke: both ends
    -- stay where they showed.
    local s = line(c, { 350, 370, 390, 410, 430, 450, 470, 490, 510, 530, 550 },
        { 300, 300, 300, 300, 300, 300, 300, 300, 300, 300, 300 }, pi / 2)
    local before_top = inked(c.canvas_bb, 440, 205, 20, 60)
    local before_bottom = inked(c.canvas_bb, 440, 335, 20, 60)
    T.truthy(before_top > 100 and before_bottom > 100)
    c.state.eraser_mode = "pixel"
    Env.pen_tool = 2
    Env.stroke({ 430, 300, 470, 300 })
    Env.pen_tool = 1
    c.state.eraser_mode = "stroke"
    T.falsy(c.note.by_id[s.id], "the stroke was cut")
    local pieces = 0
    for _, el in ipairs(c.note.elements) do
        if el.type == "freedraw" then
            pieces = pieces + 1
            T.eq(el.angle, pi / 2, "a piece keeps the angle")
        end
    end
    T.eq(pieces, 2, "into two pieces")
    T.eq(inked(c.canvas_bb, 440, 205, 20, 60), before_top, "its top end stays where it was")
    T.eq(inked(c.canvas_bb, 440, 335, 20, 60), before_bottom, "its bottom end stays where it was")
    T.truthy(inked(c.canvas_bb, 440, 290, 20, 20) < 50, "its middle is gone")
    Env.advance(2)
    Env.shows_full_render(c, "after the pixel eraser")
    Env.check_errors()
end)

-- A picture turned on the Mac: the note's picture again with an angle and
-- a later update time. Returns the note's copy.
local function turn_picture(c, pic, angle)
    local el = {}
    for k, v in pairs(pic) do
        el[k] = v
    end
    el.version = (pic.version or 1) + 1
    return from_mac(c, el, angle)
end

-- Finger pans through the drag frames; each frame must equal a full rough
-- render with boxes for the pictures.
local function pan(c, label)
    c:onTouch()
    local x, y = 0, 0
    for i = 1, 12 do
        x, y = x + (i % 3 - 1) * 7.3, y + (i % 5 - 2) * 5.1
        Env.advance(0.03)
        c:onPan(nil, { relative = { x = x, y = y } })
        if c.gesture.frame_view and not c.gesture.frame_due then
            local ref = Env.full_render(c, true, true)
            T.eq(Env.differing(ref, c.canvas_bb, 0, 0, c.sw, c.sh), 0, label .. ": pan frame " .. i)
            ref:free()
        end
    end
    c:onPanRelease()
    Env.advance(1)
end

T.case("a turned picture shows turned, as a turned box in a pan and turned in the frames of a pinch", function()
    local c = new_canvas()
    -- 300 by 100 around (300, 350); a quarter turn shows it from x 250 to
    -- 350 and from y 200 to 500.
    local pic = turn_picture(c, Env.add_picture(c, 150, 300, 450, 400), pi / 2)
    local x, y, w, h = Env.screen_rect(c.view, pic)
    T.same({ x, y, w, h }, { 150, 300, 300, 100 })
    T.eq(Env.picture_pixels(c.canvas_bb, 252, 202, 96, 296), 96 * 296, "the picture fills where it shows")
    T.eq(Env.picture_pixels(c.canvas_bb, 150, 300, 98, 100), 0, "nothing of it where its left end was")
    T.eq(Env.picture_pixels(c.canvas_bb, 352, 300, 98, 100), 0, "nor where its right end was")
    Env.shows_full_render(c, "turned picture")
    -- A pan shows the turned box, white with a border and a cross.
    local boxes = Env.full_render(c, true, true)
    T.truthy(Env.shows_box(boxes, 250, 200, 100, 300))
    T.eq(Env.picture_pixels(boxes, 150, 300, 300, 100), 0)
    boxes:free()
    pan(c, "quarter turn")
    Env.shows_full_render(c, "after the pan")
    -- An eighth turn: nothing of the picture outside the turned rect.
    pic = turn_picture(c, c.note.by_id[pic.id], pi / 4)
    T.eq(Env.picture_pixels(c.canvas_bb, 150, 300, 20, 20), 0, "its corner was cut off by the turn")
    T.eq(Env.picture_pixels(c.canvas_bb, 290, 340, 20, 20), 400, "its middle still shows")
    T.truthy(Env.picture_pixels(c.canvas_bb, 300 - 106, 340, 20, 20) == 0, "its left end turned away")
    T.truthy(Env.picture_pixels(c.canvas_bb, 300 - 80, 350 - 80, 10, 10) == 100, "and up")
    Env.shows_full_render(c, "eighth turn")
    pan(c, "eighth turn")
    -- Pinch frames stretch the copy made before, turned.
    c:onTouch()
    local stretched = 0
    for i = 1, 6 do
        Env.advance(0.04)
        c:onZoomMoveOut(nil, { span = 100 + i * 10, start_span = 100, start_pos = { x = 300, y = 400 },
            pos = { x = 300, y = 400 } })
        if c.gesture.frame_view and not c.gesture.frame_due then
            stretched = stretched + c.images.stretching.n
            T.eq(Env.differing(Env.full_render(c, true), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "zoom frame " .. i)
        end
    end
    T.truthy(stretched > 0, "a frame stretched the turned picture")
    c:onSpread(nil, { span = 160, start_span = 100, start_pos = { x = 300, y = 400 }, pos = { x = 300, y = 400 } })
    Env.advance(1)
    Env.shows_full_render(c, "after the pinch")
    Env.check_errors()
end)

T.case("the angle survives saving and opening the note again", function()
    local c = new_canvas()
    local r = rect(c, 100, 300, 300, 320, 0.5)
    local id = c.note.id
    c:save_now()
    local saved = assert(shared.store:load(id))
    T.near(saved.by_id[r.id].angle, 0.5, 1e-12)
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
