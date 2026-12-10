--[[
Smoke test of pictures on the canvas: loads the real main.lua and
canvas_widget.lua over the stand-ins of tests/smoke_env.lua. Covers the
lasso picking a picture only round all of it while a resting pen, the
lasso tap and the erasers pass through it; a move that reuses the scaled
copy, a resize that keeps the proportions and scales once when the pen
lifts; Delete from the selection's menu and from the top bar; a Mac screen
picture deleted and undone with Hide screen on the side bar following; and
the eraser held still on a picture, which removes it after half a second
unless the contact erased ink or moved away first. Card header pictures
stay out of all of it. The screen must equal a full render after each
step, and the note keeps its pictures locked. Run on its own:

  luajit tests/smoke_pictures.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_pictures.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local ImageFiles = require("kobodraw.image_files")
local Selection = require("kobodraw.selection")
local codec = require("kobodraw.jsoncodec")

local plugin = KoboDraw:new{}
local shared = plugin.shared
local UIManager = Env.UIManager
local differing = Env.differing

local function canvas()
    return Canvas.current()
end

-- A full render of the canvas at its current view into a new buffer.
local function full_render(c)
    local bb = Env.Blitbuffer.new(c.sw, c.sh, c.canvas_bb:getType())
    local saved = c.canvas_bb
    c.canvas_bb = bb
    c:redraw_all()
    c.canvas_bb = saved
    return bb
end

-- The canvas buffer and the framebuffer both equal a full render.
local function shows_full_render(c, label)
    local ref = full_render(c)
    T.eq(differing(ref, c.canvas_bb, 0, 0, c.sw, c.sh), 0, label .. ": the canvas buffer")
    T.eq(differing(ref, Env.Screen.bb, 0, 0, c.sw, c.sh), 0, label .. ": the screen")
    ref:free()
end

-- What the panel shows: a copy of the framebuffer that only takes the
-- areas a refresh was sent for, at the moment it was sent. Returns the
-- copy and a function that puts the screen's refresh calls back.
local function watch_panel(c)
    local Screen = Env.Screen
    local sw, sh = c.sw, c.sh
    local panel = Env.Blitbuffer.new(sw, sh, Screen.bb:getType())
    panel:blitFrom(Screen.bb, 0, 0, 0, 0, sw, sh)
    local function take(x, y, w, h)
        x, y, w, h = x or 0, y or 0, w or sw, h or sh
        panel:blitFrom(Screen.bb, x, y, x, y, w, h)
    end
    local saved = {}
    for _, kind in ipairs({ "Fast", "A2", "UI", "Partial", "Full", "FlashUI", "FlashPartial" }) do
        local name = "refresh" .. kind
        local real = Screen[name]
        saved[name] = real
        Screen[name] = function(self, x, y, w, h, ...)
            take(x, y, w, h)
            return real(self, x, y, w, h, ...)
        end
    end
    local real_dirty, real_paint = UIManager.setDirty, UIManager.forceRePaint
    local pending = {}
    UIManager.setDirty = function(self, widget, mode, area)
        if type(mode) == "function" then
            mode, area = mode()
        end
        pending[#pending + 1] = area or false
        return real_dirty(self, widget, mode, area)
    end
    UIManager.forceRePaint = function(self)
        real_paint(self)
        for _, r in ipairs(pending) do
            if r then take(r.x, r.y, r.w, r.h) else take() end
        end
        pending = {}
    end
    return panel, function()
        for name, fn in pairs(saved) do
            Screen[name] = fn
        end
        UIManager.setDirty, UIManager.forceRePaint = real_dirty, real_paint
    end
end

-- Runs `fn` while watching the panel, then checks that the panel, the
-- canvas buffer and the framebuffer show a full render once the clean
-- refresh has run.
local function panel_check(c, label, fn)
    local panel, restore = watch_panel(c)
    local ok, err = pcall(function()
        fn()
        Env.advance(6)
        shows_full_render(c, label)
        T.eq(differing(full_render(c), panel, 0, 0, c.sw, c.sh), 0, label .. ": the panel")
    end)
    restore()
    panel:free()
    if not ok then
        error(err, 0)
    end
end

-- A picture of w by h pixels stretched over the screen rect from (x1, y1)
-- to (x2, y2), added the way code adds one (canvas_pictures.lua). `opts`
-- go to add_image.
local function add_picture(c, x1, y1, x2, y2, opts)
    local Blitbuffer = Env.Blitbuffer
    local pic = Blitbuffer.new(160, 80, Blitbuffer.TYPE_BBRGB32)
    pic:fill(Blitbuffer.ColorRGB32(0x30, 0x60, 0x90, 0xFF))
    local cx1, cy1 = c.view:to_canvas(x1, y1)
    local cx2, cy2 = c.view:to_canvas(x2, y2)
    local o = { box = { cx1, cy1, cx2, cy2 } }
    for k, v in pairs(opts or {}) do
        o[k] = v
    end
    local el = assert(c:add_image_bb(pic, o))
    pic:free()
    Env.advance(2)
    return el
end

-- A loop drawn with the Select tool through the corners of a screen rect.
local function lasso(c, x1, y1, x2, y2)
    c:deselect()
    c:on_button("select")
    Env.stroke({ x1, y1, x2, y1, x2, y2, x1, y2, x1, y1 })
    c:on_button("pen")
end

-- The pen rests on a screen point and lifts.
local function hold(x, y)
    Env.pen_down(x, y, 1000)
    Env.advance(0.7)
    Env.pen_up(x, y)
    Env.advance(1.5)
end

-- A pen drag from one screen point to another in `steps` moves, slow
-- enough for a preview at every move.
local function drag(x1, y1, x2, y2, steps)
    Env.pen_down(x1, y1, 1000)
    for i = 1, steps do
        Env.advance(0.04)
        Env.pen_move(x1 + (x2 - x1) * i / steps, y1 + (y2 - y1) * i / steps, 1000)
    end
    Env.pen_up(x2, y2)
end

-- The screen point of a corner handle of the selection.
local function handle(c, name)
    for _, hd in ipairs(c.selection:handles(c.view)) do
        if hd.name == name then
            return hd.x, hd.y
        end
    end
end

-- Counts the scalings of pictures while `fn` runs.
local function scalings(c, fn)
    local images = c.images
    local real = images.scale
    local n = 0
    images.scale = function(...)
        n = n + 1
        return real(...)
    end
    local ok, err = pcall(fn)
    images.scale = real
    if not ok then
        error(err, 0)
    end
    return n
end

-- The shared sync client as if connected to a hub, with the queue
-- cleared, while `fn` runs. Returns the messages queued.
local function connected(c, fn)
    local sync = c.sync
    local saved = { state = sync.state, queue = sync.queue }
    sync.state = "ready"
    sync.queue = {}
    local ok, err = pcall(fn)
    local queue = sync.queue
    sync.state, sync.queue = saved.state, saved.queue
    if not ok then
        error(err, 0)
    end
    return queue
end

local function messages(queue, t, id)
    local out = {}
    for _, m in ipairs(queue) do
        if m.t == t and ((m.el and m.el.id == id) or (m.ids and table.concat(m.ids, ",") == id)) then
            out[#out + 1] = m
        end
    end
    return out
end

-- Presses the button labelled `text` on the top widget, the only widget
-- ever pressed, and repaints after its callback as KOReader's Button does.
local function press_top(text)
    local top = Env.top()
    for _, row in ipairs(top.buttons or {}) do
        for _, b in ipairs(row) do
            if b.text == text then
                b.callback()
                UIManager:forceRePaint()
                Env.tick()
                return
            end
        end
    end
    error("no button " .. text .. " on top", 2)
end

local function ids(list)
    local out = {}
    for i, el in ipairs(list) do
        out[i] = el.id
    end
    table.sort(out)
    return out
end

local function sorted(list)
    table.sort(list)
    return list
end

plugin:new_note()
Env.tick()

T.case("the lasso picks a picture only round all of it; a resting pen and the lasso tap pass through", function()
    local c = canvas()
    local pic = add_picture(c, 100, 200, 300, 300)
    T.truthy(pic.locked)
    Env.stroke({ 150, 250, 200, 260, 250, 250 })
    local ink = c.note.elements[#c.note.elements]
    -- Round the ink and the middle of the picture: the ink only.
    lasso(c, 120, 220, 280, 280)
    T.same(ids(c.selection:elements()), { ink.id })
    -- Round three corners of the picture.
    lasso(c, 90, 190, 310, 290)
    T.same(ids(c.selection:elements()), { ink.id })
    -- Round all of it.
    lasso(c, 90, 190, 310, 310)
    T.same(ids(c.selection:elements()), sorted({ pic.id, ink.id }))
    shows_full_render(c, "picture and ink selected")
    c:deselect()
    -- A pen resting on the picture away from the ink selects nothing; the
    -- pen draws on.
    local n = #c.note.elements
    hold(120, 290)
    T.falsy(c.selection, "the hold selected nothing")
    T.eq(#c.note.elements, n + 1, "a dot was drawn")
    c:on_button("undo")
    Env.advance(1)
    -- A tap with Select on the picture selects nothing either.
    c:on_button("select")
    Env.pen_down(120, 290, 1000)
    Env.advance(0.05)
    Env.pen_up(120, 290)
    Env.advance(1)
    c:on_button("pen")
    T.falsy(c.selection, "the tap selected nothing")
    shows_full_render(c, "after the hold and the tap")
    -- The eraser stroke passes through the picture and takes the ink.
    Env.pen_tool = 2
    Env.stroke({ 110, 210, 200, 255, 290, 290 })
    Env.pen_tool = 1
    T.truthy(c.note.by_id[pic.id], "the picture stays")
    T.falsy(c.note.by_id[ink.id], "the ink went")
    shows_full_render(c, "after erasing")
    T.truthy(c.note.by_id[pic.id].locked, "still locked")
    Env.check_errors()
end)

T.case("a lassoed picture moves with its ready copy and resizes keeping its proportions", function()
    local c = canvas()
    local pic = c.note.elements[#c.note.elements]
    T.eq(pic.type, "image")
    lasso(c, 90, 190, 310, 310)
    T.same(ids(c.selection:elements()), { pic.id })
    -- Move: the copy follows the pen, nothing is scaled.
    local queue
    local n = scalings(c, function()
        queue = connected(c, function()
            panel_check(c, "move", function() drag(200, 250, 260, 330, 8) end)
        end)
    end)
    T.eq(n, 0, "no scaling for a move")
    local moved = c.note.by_id[pic.id]
    T.near(moved.x - pic.x, 60 / c.view.scale, 0.5)
    T.near(moved.y - pic.y, 80 / c.view.scale, 0.5)
    T.eq(moved.width, pic.width)
    T.truthy(moved.locked, "still locked")
    T.eq(#messages(queue, "update", pic.id), 1, "the hub gets the move")
    T.truthy(c.selection, "still selected")
    -- Resize outward from the south east corner, pulled mostly sideways:
    -- outlines while the pen moves, one scaling when it lifts.
    local ratio = pic.width / pic.height
    local hx, hy = handle(c, "se")
    n = scalings(c, function()
        panel_check(c, "resize outward", function() drag(hx, hy, hx + 120, hy + 10, 8) end)
    end)
    T.eq(n, 1, "scaled once, when the pen lifted")
    local grown = c.note.by_id[pic.id]
    T.near(grown.width / grown.height, ratio, 0.01)
    T.truthy(grown.width > moved.width, "grew")
    T.near(grown.x, moved.x, 0.01, "the opposite corner stays")
    T.near(grown.y, moved.y, 0.01)
    -- Resize inward from the north west corner.
    hx, hy = handle(c, "nw")
    panel_check(c, "resize inward", function() drag(hx, hy, hx + 60, hy + 40, 6) end)
    local shrunk = c.note.by_id[pic.id]
    T.near(shrunk.width / shrunk.height, ratio, 0.01)
    T.truthy(shrunk.width < grown.width, "shrank")
    T.near(shrunk.x + shrunk.width, grown.x + grown.width, 0.01, "the opposite corner stays")
    T.near(shrunk.y + shrunk.height, grown.y + grown.height, 0.01)
    -- Far past the opposite corner: the shorter side stops at the minimum.
    hx, hy = handle(c, "se")
    panel_check(c, "resize to the minimum", function() drag(hx, hy, hx - 400, hy - 400, 6) end)
    local least = c.note.by_id[pic.id]
    T.near(least.height * c.view.scale, Selection.MIN_SIDE, 0.05)
    T.near(least.width / least.height, ratio, 0.01)
    -- One undo each.
    for _, want in ipairs({ shrunk, grown, moved, pic }) do
        panel_check(c, "undo", function() c:on_button("undo") end)
        local back = c.note.by_id[pic.id]
        T.near(back.x, want.x, 0.01)
        T.near(back.width, want.width, 0.01)
    end
    c:on_button("redo")
    Env.advance(2)
    c:deselect()
    Env.check_errors()
end)

T.case("a selected picture zoomed larger than the screen moves without scaling until the pen lifts", function()
    local c = canvas()
    local pic = c.note.elements[#c.note.elements]
    local x, y, w, h = c.view:box_to_screen_rect(c.note:bbox(pic))
    lasso(c, x - 10, y - 10, x + w + 10, y + h + 10)
    T.same(ids(c.selection:elements()), { pic.id })
    local home = c.view:copy()
    -- Zoomed in until the copy only holds the part on screen.
    for _ = 1, 12 do
        x, y, w, h = c.view:box_to_screen_rect(c.note:bbox(pic))
        if w * h > c.sw * c.sh then
            break
        end
        c:zoom_by(1.25)
        Env.advance(1)
    end
    T.truthy(w * h > c.sw * c.sh, "larger than the screen")
    T.truthy(c.selection, "still selected")
    local n = scalings(c, function()
        panel_check(c, "move zoomed in", function() drag(300, 400, 340, 450, 8) end)
    end)
    T.truthy(n <= 1, "at most one scaling, when the pen lifted: " .. n)
    c:on_button("undo")
    c.view:set(home)
    c:full_repaint("partial")
    Env.advance(2)
    c:deselect()
    Env.check_errors()
end)

T.case("Delete in the menu and on the top bar remove a picture; one undo brings it back", function()
    local c = canvas()
    local pic = c.note.elements[#c.note.elements]
    local x, y, w, h = c.view:box_to_screen_rect(c.note:bbox(pic))
    lasso(c, x - 10, y - 10, x + w + 10, y + h + 10)
    T.same(ids(c.selection:elements()), { pic.id })
    local b = { c:selection_button() }
    local queue = connected(c, function()
        panel_check(c, "Delete in the menu", function()
            Env.pen_down(b[1] + b[3] / 2, b[2] + b[4] / 2, 1000)
            Env.advance(0.05)
            Env.pen_up(b[1] + b[3] / 2, b[2] + b[4] / 2)
            Env.tick()
            T.eq(Env.top().kind, "buttons")
            press_top("Delete")
        end)
    end)
    T.falsy(c.note.by_id[pic.id], "deleted")
    T.falsy(c.selection)
    T.eq(#messages(queue, "delete", pic.id), 1, "the hub is told")
    panel_check(c, "undo the menu's Delete", function() c:on_button("undo") end)
    T.truthy(c.note.by_id[pic.id], "back")
    T.truthy(c.note.by_id[pic.id].locked)
    lasso(c, x - 10, y - 10, x + w + 10, y + h + 10)
    c:on_button("top")
    Env.advance(1)
    queue = connected(c, function()
        panel_check(c, "Delete on the top bar", function() c:on_button("delete") end)
    end)
    T.falsy(c.note.by_id[pic.id], "deleted")
    T.eq(#messages(queue, "delete", pic.id), 1, "the hub is told")
    panel_check(c, "undo the top bar's Delete", function() c:on_button("undo") end)
    T.truthy(c.note.by_id[pic.id], "back")
    c:on_button("top")
    Env.advance(1)
    Env.check_errors()
end)

-- The side bar, open, shows Hide screen.
local function hide_screen_shown(c)
    return c.toolbar:side_cell_rect("background_off") ~= nil
end

T.case("a Mac screen picture deleted through the selection takes Hide screen off the side bar", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local screen = add_picture(c, 100, 150, 500, 450, { role = ImageFiles.SCREEN, at = "bottom",
        replace_role = ImageFiles.SCREEN })
    c:on_button("side")
    Env.advance(1)
    T.truthy(hide_screen_shown(c), "Hide screen shows")
    lasso(c, 80, 130, 520, 470)
    T.same(ids(c.selection:elements()), { screen.id })
    panel_check(c, "screen picture deleted", function() c:on_button("delete") end)
    T.falsy(c.note.by_id[screen.id])
    T.falsy(hide_screen_shown(c), "Hide screen went")
    panel_check(c, "undo", function() c:on_button("undo") end)
    T.truthy(c.note.by_id[screen.id])
    T.truthy(hide_screen_shown(c), "Hide screen is back")
    panel_check(c, "redo", function() c:on_button("redo") end)
    T.falsy(hide_screen_shown(c), "and goes again with redo")
    c:on_button("undo")
    Env.advance(2)
    -- Moved and resized it stays the screen picture; Hide screen still
    -- removes it.
    lasso(c, 80, 130, 520, 470)
    drag(300, 300, 280, 320, 4)
    Env.advance(2)
    T.eq(ImageFiles.role(c.note.by_id[screen.id]), ImageFiles.SCREEN)
    c:deselect()
    panel_check(c, "Hide screen", function() c:on_button("background_off") end)
    T.falsy(c.note.by_id[screen.id])
    T.falsy(hide_screen_shown(c))
    c:on_button("undo")
    Env.advance(2)
    T.truthy(hide_screen_shown(c))
    Env.check_errors()
end)

-- The eraser end, or the pen tip with the eraser key held, rests on a
-- screen point. `after` runs while it rests, before it lifts.
local function key_name()
    return shared.settings:get("pan_button") == "btn332" and "stylus_eraser_active" or "stylus_highlighter_active"
end

local ERASERS = {
    { "eraser end", function() Env.pen_tool = 2 end, function() Env.pen_tool = 1 end },
    { "eraser key", function() Env.input[key_name()] = true end, function() Env.input[key_name()] = false end },
}

T.case("an eraser held still on a picture for half a second removes it, not before", function()
    local c = canvas()
    local screen = ImageFiles.with_role(c.note, ImageFiles.SCREEN)[1]
    local pic = add_picture(c, 200, 500, 400, 600)
    for _, e in ipairs(ERASERS) do
        local label, start, stop = e[1], e[2], e[3]
        local queue = connected(c, function()
            panel_check(c, label, function()
                start()
                Env.pen_down(250, 550, 1000)
                Env.advance(0.45)
                T.truthy(c.note.by_id[pic.id], label .. ": not before half a second")
                Env.advance(0.1)
                T.falsy(c.note.by_id[pic.id], label .. ": removed after half a second")
                Env.pen_up(250, 550)
                stop()
            end)
        end)
        T.eq(#messages(queue, "delete", pic.id), 1, label .. ": the hub is told")
        T.truthy(c.note.by_id[screen.id], label .. ": only the topmost picture")
        panel_check(c, label .. ", undo", function() c:on_button("undo") end)
        T.truthy(c.note.by_id[pic.id], label .. ": one undo brings it back")
    end
    Env.check_errors()
end)

T.case("a held eraser leaves the picture after erasing ink or moving away in the same contact", function()
    local c = canvas()
    local pic = c.note.elements[#c.note.elements]
    T.eq(pic.type, "image")
    -- Ink on the picture, erased where the eraser touches down.
    Env.stroke({ 230, 530, 250, 550, 270, 570 })
    local ink = c.note.elements[#c.note.elements]
    Env.pen_tool = 2
    panel_check(c, "erased ink first", function()
        Env.pen_down(250, 550, 1000)
        Env.advance(0.8)
        Env.pen_up(250, 550)
    end)
    T.falsy(c.note.by_id[ink.id], "the ink went")
    T.truthy(c.note.by_id[pic.id], "the picture stays")
    -- Ink erased on the way to the spot where the eraser then rests.
    Env.pen_tool = 1
    Env.stroke({ 345, 530, 345, 550, 345, 570 })
    ink = c.note.elements[#c.note.elements]
    T.eq(ink.type, "freedraw")
    Env.pen_tool = 2
    Env.pen_down(300, 550, 1000)
    T.truthy(c.note.by_id[ink.id], "not erased at the touch")
    Env.pen_move(345, 550, 1000)
    Env.pen_move(300, 550, 1000)
    Env.advance(0.8)
    Env.pen_up(300, 550)
    T.falsy(c.note.by_id[ink.id], "the ink went")
    T.truthy(c.note.by_id[pic.id], "the picture stays")
    -- Moved beyond the hold radius and back, then still.
    Env.pen_down(250, 550, 1000)
    Env.pen_move(290, 550, 1000)
    Env.pen_move(252, 550, 1000)
    Env.advance(0.8)
    Env.pen_up(252, 550)
    T.truthy(c.note.by_id[pic.id], "moving away cancels the hold")
    -- A small drift within the radius still removes it.
    Env.pen_down(250, 550, 1000)
    Env.pen_move(255, 553, 1000)
    Env.advance(0.6)
    Env.pen_up(255, 553)
    T.falsy(c.note.by_id[pic.id], "removed")
    Env.pen_tool = 1
    c:on_button("undo")
    Env.advance(2)
    T.truthy(c.note.by_id[pic.id])
    shows_full_render(c, "after the holds")
    -- A selected picture: the selection goes when the eraser touches, and
    -- the frame with it.
    lasso(c, 190, 490, 410, 610)
    T.same(ids(c.selection:elements()), { pic.id })
    Env.pen_tool = 2
    panel_check(c, "held on a selected picture", function()
        Env.pen_down(250, 550, 1000)
        T.falsy(c.selection, "the selection went at the touch")
        Env.advance(0.6)
        Env.pen_up(250, 550)
    end)
    Env.pen_tool = 1
    T.falsy(c.note.by_id[pic.id], "removed")
    c:on_button("undo")
    Env.advance(2)
    Env.check_errors()
end)

T.case("a held eraser on the Mac screen picture takes Hide screen off the side bar", function()
    local c = canvas()
    local screen = ImageFiles.with_role(c.note, ImageFiles.SCREEN)[1]
    T.truthy(c.state.side_open)
    T.truthy(hide_screen_shown(c))
    Env.pen_tool = 2
    panel_check(c, "held on the screen picture", function()
        Env.pen_down(150, 200, 1000)
        Env.advance(0.6)
        Env.pen_up(150, 200)
    end)
    Env.pen_tool = 1
    T.falsy(c.note.by_id[screen.id], "removed")
    T.falsy(hide_screen_shown(c), "Hide screen went")
    panel_check(c, "undo", function() c:on_button("undo") end)
    T.truthy(c.note.by_id[screen.id])
    T.truthy(hide_screen_shown(c), "Hide screen is back")
    c:on_button("side")
    Env.advance(1)
    Env.check_errors()
end)

T.case("a card header picture is never picked by the lasso nor removed by a held eraser", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local header = add_picture(c, 100, 200, 300, 300, { custom = {
        kobodraw_card = codec.object({ id = "c1", x = 0, w = 600, part = "picture" }) } })
    lasso(c, 90, 190, 310, 310)
    T.falsy(c.selection, "not picked")
    Env.pen_tool = 2
    Env.pen_down(200, 250, 1000)
    Env.advance(0.8)
    Env.pen_up(200, 250)
    Env.pen_tool = 1
    T.truthy(c.note.by_id[header.id], "not removed")
    T.truthy(c.note.by_id[header.id].locked)
    shows_full_render(c, "card header")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
