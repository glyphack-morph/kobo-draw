--[[
Smoke test of the canvas: loads the real main.lua and canvas_widget.lua
over the stand-ins of tests/smoke_env.lua and drives whole flows through
the stylus callback, finger gestures and toolbar taps. Run on its own:

  luajit tests/smoke_canvas.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_canvas.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local ImageFiles = require("kobodraw.image_files")
local Paper = require("kobodraw.paper")
local Excalidraw = require("kobodraw.excalidraw")
local Toolbar = require("kobodraw.toolbar")

local plugin = KoboDraw:new{}
local shared = plugin.shared

local function canvas()
    return Canvas.current()
end

-- Counts pixels that differ between two buffers of the same size.
local differing = Env.differing
local full_render, watch_panel = Env.full_render, Env.watch_panel

local function UIManagerStandby()
    return Env.UIManager.standby_held or 0
end

local function UIManagerRepaint()
    Env.UIManager:forceRePaint()
end

local function count_type(note, t)
    local n = 0
    for _, el in ipairs(note.elements) do
        if el.type == t then n = n + 1 end
    end
    return n
end

T.case("open a new note and draw strokes with the pen", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    T.truthy(c, "a canvas is open")
    T.truthy(c.active, "it is active")
    T.truthy(Env.input.stylus_callback, "the stylus callback is registered")
    Env.stroke({ 150, 300, 160, 310, 180, 320, 200, 325, 220, 340 })
    Env.stroke({ 150, 400, 250, 410, 300, 460 })
    T.eq(count_type(c.note, "freedraw"), 2)
    T.truthy(#Env.Screen.refreshes > 0, "live ink was refreshed")
    Env.check_errors()
end)

T.case("undo and redo the last stroke", function()
    local c = canvas()
    c:on_button("undo")
    T.eq(count_type(c.note, "freedraw"), 1)
    c:on_button("redo")
    T.eq(count_type(c.note, "freedraw"), 2)
    Env.check_errors()
end)

T.case("erase a stroke with the eraser tool", function()
    local c = canvas()
    c:on_button("eraser")
    T.eq(c.state.tool, "eraser")
    Env.stroke({ 140, 405, 220, 405, 260, 420 })
    T.eq(count_type(c.note, "freedraw"), 1, "one stroke left")
    c:on_button("undo")
    T.eq(count_type(c.note, "freedraw"), 2, "undo brings it back")
    c:on_button("pen")
    Env.check_errors()
end)


-- Finger pans through the drag frame code; after every frame the canvas
-- buffer must equal a full rough render of the view it shows, with boxes
-- for the pictures, and the screen the canvas buffer.
local function pan_and_check(c, moves, label)
    c:onTouch()
    local x, y = 0, 0
    for i, m in ipairs(moves) do
        x, y = x + m[1], y + m[2]
        Env.advance(0.03)
        c:onPan(nil, { relative = { x = x, y = y } })
        if c.gesture.frame_view and not c.gesture.frame_due then
            local ref = full_render(c, true, true)
            local n = differing(ref, c.canvas_bb, 0, 0, c.sw, c.sh)
            if n > 0 then
                error(string.format("%s: frame %d differs from a full rough render in %d pixels", label, i, n))
            end
        end
    end
    c:onPanRelease()
    Env.advance(1)
    T.falsy(c.gesture.frame_view, "the drag ended")
    local ref = full_render(c, false)
    T.eq(differing(ref, c.canvas_bb, 0, 0, c.sw, c.sh), 0, label .. ": the end of the drag shows a clean render")
    Env.check_errors()
end

local MOVES = {}
for i = 1, 25 do
    MOVES[i] = { (i % 3 - 1) * 7.3, (i % 5 - 2) * 5.1 }
end

T.case("finger pan: drag frames equal a full render", function()
    local c = canvas()
    -- Shapes, text and a filled box, so the rough frames have work.
    c:on_button("rectangle")
    Env.stroke({ 200, 500, 260, 540, 320, 600 })
    c:on_button("ellipse")
    Env.stroke({ 330, 200, 400, 300, 450, 330 })
    c:on_button("arrow")
    Env.stroke({ 150, 650, 300, 700, 400, 720 })
    c:on_button("pen")
    T.eq(count_type(c.note, "rectangle"), 1)
    T.eq(count_type(c.note, "ellipse"), 1)
    T.eq(count_type(c.note, "arrow"), 1)
    pan_and_check(c, MOVES, "pan")
end)

T.case("pinch zoom through drag frames", function()
    local c = canvas()
    c:onTouch()
    local scale0 = c.view.scale
    for i = 1, 10 do
        Env.advance(0.04)
        c:onZoomMoveOut(nil, { span = 100 + i * 10, start_span = 100, start_pos = { x = 300, y = 400 },
            pos = { x = 300 + i, y = 400 } })
        if c.gesture.frame_view and not c.gesture.frame_due then
            T.eq(differing(full_render(c, true), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "zoom frame " .. i)
        end
    end
    c:onSpread(nil, { span = 220, start_span = 100, start_pos = { x = 300, y = 400 }, pos = { x = 311, y = 400 } })
    Env.advance(1)
    T.truthy(c.view.scale > scale0, "zoomed in")
    T.falsy(c.gesture.zoom_start, "zoom ended")
    T.falsy(c.gesture.frame_view)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "clean after zoom")
    c:on_button("home")
    Env.check_errors()
end)

T.case("page down and up", function()
    local c = canvas()
    local y0 = c.view.y
    c:on_button("page_down")
    T.truthy(c.view.y > y0)
    c:on_button("page_up")
    T.near(c.view.y, y0, 1e-6)
    Env.advance(1)
    Env.check_errors()
end)

T.case("hold selects, a drag moves, a handle resizes, undo", function()
    local c = canvas()
    local rect
    for _, el in ipairs(c.note.elements) do
        if el.type == "rectangle" then rect = el end
    end
    local sx, sy = c.view:to_screen(rect.x, rect.y)
    -- Hold on the outline.
    Env.pen_down(sx, sy + 10)
    Env.advance(0.6)
    T.truthy(c.selection, "the hold selected")
    T.eq(c.pen.mode, "move")
    for i = 1, 5 do
        Env.pen_move(sx + i * 10, sy + 10 + i * 6)
    end
    Env.pen_up(sx + 50, sy + 40)
    Env.advance(1)
    local moved = c.note.by_id[rect.id]
    T.near(moved.x, rect.x + 50, 1.0, "moved by the pen")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after the move")
    -- Resize from the bottom right handle.
    local handles = c.selection:handles(c.view)
    local se = handles[4]
    Env.pen_down(se.x, se.y)
    Env.pen_move(se.x + 20, se.y + 20)
    Env.pen_move(se.x + 40, se.y + 30)
    Env.pen_up(se.x + 40, se.y + 30)
    Env.advance(1)
    T.truthy(c.note.by_id[rect.id].width > moved.width, "resized")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after the resize")
    c:on_button("undo")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after the first undo")
    c:on_button("undo")
    T.near(c.note.by_id[rect.id].x, rect.x, 1e-6, "undo puts it back")
    c:deselect()
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after the undo")
    Env.check_errors()
end)

T.case("select tool: lasso, delete button, undo", function()
    local c = canvas()
    c:on_button("select")
    local n = #c.note.elements
    -- A loop around the strokes at the top left.
    Env.stroke({ 120, 280, 260, 280, 360, 300, 360, 480, 250, 500, 120, 480, 110, 300, 120, 280 })
    T.truthy(c.selection, "the lasso selected")
    local picked = #c.selection:elements()
    T.truthy(picked >= 1)
    c:on_button("delete")
    T.falsy(c.selection)
    T.eq(#c.note.elements, n - picked)
    c:on_button("undo")
    T.eq(#c.note.elements, n)
    c:on_button("pen")
    Env.check_errors()
end)

T.case("a selection deleted with the button on the open top bar leaves the panel at once", function()
    local c = canvas()
    if not c.state.top_open then
        c:on_button("top")
    end
    c:on_button("pen")
    Env.advance(3)
    Env.stroke({ 300, 560, 340, 580, 380, 560, 420, 590 })
    Env.advance(3)
    local n = #c.note.elements
    local panel, restore = watch_panel(c)
    local ok, err = pcall(function()
        -- Hold on the stroke with the pen, then tap Delete with the pen
        -- while the clean refresh of the frame is still waiting.
        Env.pen_down(340, 580, 1000)
        Env.advance(0.7)
        Env.pen_up(340, 580)
        T.truthy(c.selection, "the hold selected")
        local ax, ay, aw, ah = c:selection_area()
        local bx
        for x = 5, c.sw - 5, 5 do
            if c.toolbar:hit(x, 30, c.state) == "delete" then
                bx = x
                break
            end
        end
        T.truthy(bx, "the Delete button is on the top bar")
        Env.advance(0.2)
        local first = #Env.Screen.refreshes + 1
        Env.pen_down(bx, 30, 1000)
        Env.advance(0.05)
        Env.pen_up(bx, 30)
        Env.tick()
        T.falsy(c.selection)
        T.eq(#c.note.elements, n - 1)
        Env.advance(0.6)
        -- The frame and the ink went out with a fast refresh that covers
        -- them, not only with the slow refresh UIManager sends.
        local covered = false
        for i = first, #Env.Screen.refreshes do
            local r = Env.Screen.refreshes[i]
            if r.kind == "Fast" and r.x <= ax and r.y <= ay and r.x + r.w >= ax + aw and r.y + r.h >= ay + ah then
                covered = true
            end
        end
        T.truthy(covered, "no fast refresh covered the deleted selection")
        T.eq(differing(full_render(c, false), panel, 0, 0, c.sw, c.sh), 0, "the panel right after Delete")
        Env.advance(6)
        T.eq(differing(full_render(c, false), panel, 0, 0, c.sw, c.sh), 0, "the panel after the clean refresh")
        -- Undo brings the stroke back onto the panel the same way.
        first = #Env.Screen.refreshes + 1
        c:on_button("undo")
        Env.advance(0.6)
        T.eq(#c.note.elements, n)
        local fast = false
        for i = first, #Env.Screen.refreshes do
            fast = fast or Env.Screen.refreshes[i].kind == "Fast"
        end
        T.truthy(fast, "undo was not shown with a fast refresh")
        Env.advance(6)
        T.eq(differing(full_render(c, false), panel, 0, 0, c.sw, c.sh), 0, "the panel after the undo")
    end)
    restore()
    c:on_button("top")
    Env.advance(1)
    if not ok then
        error(err, 0)
    end
    Env.check_errors()
end)

-- The eraser end and the eraser key erase while elements are selected.
-- Erasing redraws only what it removed, so the frame must go on its own.
local function erase_selected(label, start_erasing, stop_erasing)
    local c = canvas()
    c:on_button("pen")
    Env.advance(3)
    Env.stroke({ 300, 660, 340, 680, 380, 660, 420, 690 })
    Env.advance(3)
    local n = #c.note.elements
    local panel, restore = watch_panel(c)
    local ok, err = pcall(function()
        Env.pen_down(340, 680, 1000)
        Env.advance(0.7)
        Env.pen_up(340, 680)
        T.truthy(c.selection, label .. ": the hold selected")
        Env.advance(3)
        T.eq(differing(full_render(c, false), panel, 0, 0, c.sw, c.sh), 0, label .. ": the panel with the frame")
        start_erasing()
        Env.pen_down(300, 660)
        T.falsy(c.selection, label .. ": the selection is dropped when the eraser touches")
        Env.pen_move(340, 680)
        Env.pen_move(380, 660)
        Env.pen_move(420, 690)
        Env.pen_up(420, 690)
        stop_erasing()
        T.truthy(#c.note.elements < n, label .. ": the stroke is erased")
        Env.advance(0.6)
        T.eq(differing(full_render(c, false), Env.Screen.bb, 0, 0, c.sw, c.sh), 0, label .. ": the screen")
        T.eq(differing(full_render(c, false), panel, 0, 0, c.sw, c.sh), 0, label .. ": the panel right after erasing")
        Env.advance(6)
        T.eq(differing(full_render(c, false), panel, 0, 0, c.sw, c.sh), 0, label .. ": the panel after the clean refresh")
    end)
    restore()
    stop_erasing()
    if not ok then
        error(err, 0)
    end
    Env.check_errors()
end

T.case("erasing a selected stroke with the eraser end wipes the selection frame too", function()
    erase_selected("eraser end", function() Env.pen_tool = 2 end, function() Env.pen_tool = 1 end)
end)

T.case("erasing a selected stroke with the eraser key wipes the selection frame too", function()
    local key = shared.settings:get("pan_button") == "btn332" and "stylus_eraser_active" or "stylus_highlighter_active"
    erase_selected("eraser key", function() Env.input[key] = true end, function() Env.input[key] = false end)
end)

T.case("hold the pen at the end of a stroke to snap it to a shape", function()
    local c = canvas()
    shared.settings:set("snap_shapes", true)
    local rects = count_type(c.note, "rectangle")
    local lines = count_type(c.note, "line")
    -- A rough rectangle, then the pen rests.
    local pts = {}
    local function add(x, y) pts[#pts + 1] = x pts[#pts + 1] = y end
    for x = 150, 450, 15 do add(x, 250) end
    for y = 250, 400, 15 do add(450, y) end
    for x = 450, 150, -15 do add(x, 400) end
    for y = 400, 255, -15 do add(150, y) end
    add(152, 252)
    Env.stroke(pts, { rest = 1 })
    T.eq(count_type(c.note, "rectangle"), rects + 1, "snapped to a rectangle")
    -- A straight line, then the pen rests and moves on.
    local freedraws = count_type(c.note, "freedraw")
    Env.pen_down(150, 600)
    for x = 160, 400, 10 do Env.pen_move(x, 600 + (x - 150) / 10) end
    for _ = 1, 16 do Env.advance(0.05) Env.pen_sample(400, 625, 2000) end
    T.eq(c.pen.mode, "snap", "the line snapped")
    Env.pen_move(420, 650)
    Env.advance(0.05)
    Env.pen_move(440, 680)
    Env.pen_up(440, 680)
    Env.advance(1)
    T.eq(count_type(c.note, "line"), lines + 1)
    T.eq(count_type(c.note, "freedraw"), freedraws, "the stroke was dropped")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "the preview left nothing behind")
    shared.settings:set("snap_shapes", false)
    Env.check_errors()
end)

T.case("page pattern from the style panel", function()
    local c = canvas()
    c:on_button("top")
    c:on_button("style")
    T.eq(c.toolbar.popup, "style")
    c:pick_popup_value("style", { key = "paper", value = "grid" })
    T.eq(Paper.of(c.note), "grid")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "repainted with the grid")
    pan_and_check(c, MOVES, "pan over the grid")
    c.toolbar:close_popup()
    c:on_button("top")
    Env.check_errors()
end)

T.case("write in box mode: double tap a box, write, done", function()
    local c = canvas()
    c:on_button("rectangle")
    Env.stroke({ 150, 300, 300, 400, 400, 450 })
    c:on_button("pen")
    local box = c.note.elements[#c.note.elements]
    T.eq(box.type, "rectangle")
    c:select({ box.id })
    local x, y, w, h = c.selection:frame(c.view)
    local cx, cy = x + w / 2, y + h / 2
    for _ = 1, 2 do
        Env.pen_down(cx, cy)
        Env.pen_up(cx, cy)
        Env.advance(0.1)
    end
    Env.tick()
    T.truthy(c.writing, "write in box mode is on")
    Env.stroke({ 200, 400, 250, 420, 300, 410 })
    local last = c.note.elements[#c.note.elements]
    T.eq(last.type, "freedraw")
    T.truthy(#last.groupIds > 0, "the stroke joined the box's group")
    pan_and_check(c, MOVES, "pan in write in box mode")
    c:on_button("done")
    T.falsy(c.writing)
    Env.advance(1)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0)
    Env.check_errors()
end)

T.case("add a picture, render it, drag over it, it is locked when the Mac sends it", function()
    local c = canvas()
    local Blitbuffer = Env.Blitbuffer
    local pic = Blitbuffer.new(120, 80, Blitbuffer.TYPE_BBRGB32)
    pic:fill(Blitbuffer.ColorRGB32(0x30, 0x60, 0x90, 0xFF))
    local el, err = c:add_image_bb(pic, { box = { 100, 300, 220, 380 } })
    T.truthy(el, tostring(err))
    T.truthy(c.note.files[el.fileId], "the files map has it")
    T.truthy(shared.store:file_path(c.note.id, el.fileId), "the bytes are stored")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0)
    pan_and_check(c, MOVES, "pan over a picture")
    -- The Mac screen picture: locked, at the bottom.
    c:place_screen({ data = (function()
        local f = io.open(shared.store:file_path(c.note.id, el.fileId), "rb")
        local d = f:read("*a") f:close() return d end)(), rev = 7 }, nil)
    local screen = ImageFiles.with_role(c.note, ImageFiles.SCREEN)[1]
    T.truthy(screen, "screen picture placed")
    T.eq(c.note.elements[1], screen, "it is at the bottom")
    T.truthy(screen.locked)
    -- Not selectable by hold, lasso or eraser.
    T.falsy(c:element_at(screen.x + 5, screen.y + 5, 10) == screen)
    c:on_button("eraser")
    local sx, sy = c.view:to_screen(screen.x + 3, screen.y + 3)
    Env.stroke({ sx, sy, sx + 30, sy + 30 })
    T.truthy(c.note.by_id[screen.id], "the eraser leaves it")
    c:on_button("pen")
    c:hide_background()
    T.falsy(c.note.by_id[screen.id], "Mac screen hidden")
    c:on_button("undo")
    T.truthy(c.note.by_id[screen.id], "undo brings it back")
    Env.check_errors()
end)

T.case("save, close and reload keep elements, pattern and pictures", function()
    local c = canvas()
    local id = c.note.id
    local x, y = c.view:to_canvas(320, 360)
    local frame = Excalidraw.frame("roundtrip-frame", "Saved place", x, y, 120 / c.view.scale,
        80 / c.view.scale, 72, c.note:now_ms())
    c:on_remote({ t = "add", note = id, el = frame })
    local n = #c.note.elements
    local files = 0
    for _ in pairs(c.note.files) do files = files + 1 end
    c:on_button("close")
    Env.tick()
    T.falsy(Canvas.current(), "closed")
    T.falsy(Env.input.stylus_callback, "the pen is handed back")
    T.eq(UIManagerStandby(), 0, "standby allowed again")
    local back = assert(shared.store:load(id))
    T.eq(#back.elements, n)
    T.eq(back.by_id[frame.id].name, "Saved place", "the frame name survives save and load")
    T.eq(Paper.of(back), "grid")
    local back_files = 0
    for fid in pairs(back.files) do
        back_files = back_files + 1
        T.truthy(shared.store:file_path(id, fid), "picture bytes kept")
    end
    T.eq(back_files, files)
    -- Open again: everything renders, pictures too.
    plugin:open_note(id)
    Env.tick()
    c = canvas()
    T.truthy(c)
    T.eq(#c.note.elements, n)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "the reopened note shows everything")
    c:on_remote({ t = "delete", note = id, ids = { frame.id } })
    Env.check_errors()
end)

T.case("close in the middle of a drag, a lasso and a snap", function()
    local c = canvas()
    c:onTouch()
    c:onPan(nil, { relative = { x = 10, y = 10 } })
    Env.advance(0.01)
    c:onPan(nil, { relative = { x = 30, y = 20 } })
    c:on_button("close")
    Env.advance(2)
    T.falsy(Canvas.current())
    Env.check_errors()
    plugin:open_last()
    Env.tick()
    c = canvas()
    c:on_button("select")
    Env.pen_down(150, 300)
    Env.pen_move(250, 300)
    Env.pen_move(250, 400)
    c:onClose()
    Env.advance(2)
    T.falsy(Canvas.current())
    Env.check_errors()
    plugin:open_last()
    Env.tick()
    c = canvas()
    c.state.tool = "pen"
    shared.settings:set("snap_shapes", true)
    Env.pen_down(150, 600)
    for x = 160, 400, 10 do Env.pen_move(x, 600) end
    for _ = 1, 16 do Env.advance(0.05) Env.pen_sample(400, 600, 2000) end
    T.eq(c.pen.mode, "snap")
    local n = #c.note.elements
    c:onClose()
    Env.advance(2)
    shared.settings:set("snap_shapes", false)
    local back = shared.store:load(c.note.id)
    T.eq(#back.elements, n + 1, "the snapped line was saved")
    Env.check_errors()
end)


local function tap(c, x, y)
    Env.advance(0.5)
    c:onTouch()
    c:onTap(nil, { pos = { x = x, y = y } })
    Env.tick()
end

local function screen_equals_canvas(c, label)
    T.eq(differing(Env.Screen.bb, c.canvas_bb, 0, 0, c.sw, c.sh), 0, label)
end

T.case("every toolbar button by finger tap, popups and their values", function()
    local c
    if canvas() then
        canvas():onClose()
        Env.tick()
    end
    plugin:new_note()
    Env.tick()
    c = canvas()
    Env.stroke({ 150, 300, 200, 320, 260, 330 })
    tap(c, 10, 10)
    T.truthy(c.state.top_open, "top bar open")
    tap(c, 10, 100)
    T.truthy(c.state.side_open, "side bar open")
    -- Share and Rename open their own dialogs (tests/smoke_share.lua,
    -- tests/smoke_sidebar.lua).
    local skip = { close = true, notes = true, clear = true, delete_note = true, rotate = true, menu = true,
        share = true, rename_note = true }
    for _, b in ipairs(c.toolbar.buttons) do
        local id = b.def.id
        if not skip[id] then
            tap(c, b.x + b.w / 2, 30)
            if c.toolbar.popup then
                local cells = c.toolbar.popup_cells
                T.truthy(cells and #cells > 0, "popup " .. id .. " has cells")
                local cell = cells[#cells]
                tap(c, cell.x + cell.w / 2, cell.y + cell.h / 2)
                if c.toolbar.popup then
                    tap(c, 300, 700)
                end
            end
            Env.check_errors()
        end
    end
    for _, cell in ipairs(c.toolbar.side_cells) do
        local id = cell.def.id
        if not skip[id] then
            tap(c, 30, cell.y + cell.h / 2)
            Env.advance(1)
            -- The user taps a message away.
            Env.dismiss("info")
            Env.check_errors()
        end
    end
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after the sweep")
    tap(c, 10, 10)
    tap(c, 10, 100)
    c.state.tool = "pen"
    c.state.pan_lock = false
    c.state.mouse = false
    -- The toggles show their state, so paint them again.
    c:redraw_all()
    Env.check_errors()
end)

-- Counts the pixels of the rect (x, y, w, h) of bb that are black and that
-- are neither black nor white.
local function ink_and_grey(bb, x, y, w, h)
    local black, grey = 0, 0
    for py = y, y + h - 1 do
        for px = x, x + w - 1 do
            local p = bb:getPixel(px, py):getColorRGB32()
            if p.r == 0 and p.g == 0 and p.b == 0 then
                black = black + 1
            elseif not (p.r == 255 and p.g == 255 and p.b == 255) then
                grey = grey + 1
            end
        end
    end
    return black, grey
end

T.case("the Page button on the side bar steps plain, lined, millimetre paper, plain", function()
    if canvas() then
        canvas():onClose()
        Env.tick()
    end
    -- The sweep above left the finger lock on in the settings.
    shared.settings:set("pan_lock", false)
    plugin:new_note()
    Env.tick()
    local c = canvas()
    T.eq(Paper.of(c.note), "none")
    T.falsy(c.state.pan_lock)
    tap(c, 10, 100)
    T.truthy(c.state.side_open, "side bar open")
    local cell = c.toolbar:side_cell_rect("paper")
    T.truthy(cell, "the side bar has the Page button")
    local bx, by = cell[1] + cell[3] / 2, cell[2] + cell[4] / 2
    -- An empty part of the page, right of the side bar.
    local x, y, w, h = 200, 300, 400, 300
    T.same({ ink_and_grey(c.canvas_bb, x, y, w, h) }, { 0, 0 }, "a plain page")
    -- The inverted part of the cell, less the rows the next cell's icon
    -- covers: on this small test screen the cells are shorter than the
    -- 40 pixel icons, so each icon reaches into its neighbours.
    local spill = math.max(0, math.ceil((Toolbar.ICON_SIZE - cell[4]) / 2))
    local iw, ih = cell[3] - 4, cell[4] - 4 - spill
    local plain_cell = ink_and_grey(c.canvas_bb, cell[1] + 2, cell[2] + 2, iw, ih)

    tap(c, bx, by)
    T.eq(Paper.of(c.note), "lined")
    local black, grey = ink_and_grey(c.canvas_bb, x, y, w, h)
    T.truthy(black == 0 and grey > 0, "lined paper is grey: " .. black .. " black, " .. grey .. " grey")
    T.truthy(c:toolbar_state().paper_on)
    local on_cell = ink_and_grey(c.canvas_bb, cell[1] + 2, cell[2] + 2, iw, ih)
    -- A pressed cell is the plain one inverted.
    T.eq(on_cell, iw * ih - plain_cell, "the button shows as pressed")
    T.truthy(on_cell ~= plain_cell)
    screen_equals_canvas(c, "lined paper is on the screen")

    tap(c, bx, by)
    T.eq(Paper.of(c.note), "mm")
    black, grey = ink_and_grey(c.canvas_bb, x, y, w, h)
    T.truthy(black > 0 and grey == 0, "millimetre paper is black pixels only: " .. black .. " black, " .. grey .. " grey")
    -- About 34 lines each way; a fine line has a quarter of its pixels.
    T.truthy(black > 5000 and black < w * h / 10, "light enough to write on: " .. black .. " of " .. w * h)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "repainted with millimetre paper")
    screen_equals_canvas(c, "millimetre paper is on the screen")
    -- The pattern is in the rough frames of a drag and moves with the page.
    local rough = full_render(c, true)
    T.truthy(ink_and_grey(rough, x, y, w, h) > 5000, "the rough frame has the millimetre lines")
    local start = c.view:copy()
    local vx, vy = start.x, start.y
    pan_and_check(c, { { 40, 25 }, { -13.4, 30.2 }, { 21.7, -8.5 }, { 55, 61 }, { -7, 3 }, { 1, 1 }, { 2.6, -3.3 } },
        "pan over millimetre paper")
    T.truthy(c.view.x < vx - 90 and c.view.y < vy - 90, "the page moved")
    -- Ink over it leaves it as it is.
    Env.stroke({ 300, 400, 380, 460, 460, 420 })
    Env.advance(2)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "ink over millimetre paper")
    T.eq(#c.note.elements, 1, "the pattern is no element")

    tap(c, bx, by)
    T.eq(Paper.of(c.note), "none")
    T.falsy(c:toolbar_state().paper_on)
    T.eq(c.note.app_state[Paper.KEY], nil)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "plain again")
    -- A pattern picked in the Style panel goes back to plain.
    c:set_paper("dotted")
    tap(c, bx, by)
    T.eq(Paper.of(c.note), "none")
    tap(c, 10, 100)
    T.falsy(c.state.side_open)
    -- The cases below expect the page where a new note shows it.
    c.view:set(start)
    c:full_repaint("partial")
    Env.tick()
    Env.check_errors()
end)

T.case("text tool: a tap asks for text and adds it", function()
    local c = canvas()
    c.state.tool = "text"
    local from = #Env.widgets + 1
    Env.pen_down(300, 500)
    Env.pen_up(300, 500)
    Env.tick()
    local dialogs = Env.widgets_of("input", from)
    T.eq(#dialogs, 1, "the text dialog opened")
    dialogs[1].typed = "Hello there"
    Env.press("Add")
    local last = c.note.elements[#c.note.elements]
    T.eq(last.type, "text")
    T.eq(last.text, "Hello there")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "text shown")
    c.state.tool = "pen"
    Env.check_errors()
end)

T.case("changes from the hub to a selected element", function()
    local c = canvas()
    local el = c.note.elements[#c.note.elements]
    c:select({ el.id })
    local copy = {}
    for k, v in pairs(el) do copy[k] = v end
    copy.x = copy.x + 80
    copy.updated = el.updated + 1000
    copy.version = (el.version or 1) + 1
    c:on_remote({ t = "update", note = c.note.id, el = copy })
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after a remote move")
    c:on_remote({ t = "delete", note = c.note.id, ids = { el.id } })
    T.falsy(c.selection, "the selection went with it")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after a remote delete")
    Env.check_errors()
end)

T.case("a frame from the hub redraws its outline and label", function()
    local c = canvas()
    local before = full_render(c, false)
    local x, y = c.view:to_canvas(180, 240)
    local frame = Excalidraw.frame("hub-frame", "From Mac", x, y, 120 / c.view.scale, 80 / c.view.scale,
        71, c.note:now_ms())
    c:on_remote({ t = "add", note = c.note.id, el = frame })
    T.truthy(c.note.by_id[frame.id], "the remote frame is in the note")
    T.truthy(differing(before, c.canvas_bb, 0, 0, c.sw, c.sh) > 0, "the outline and label changed the canvas")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "the frame matches a clean redraw")
    local sx, sy = c.view:to_screen(frame.x + 20 / c.view.scale, frame.y)
    local normal = c.canvas_bb:getPixel(math.floor(sx), math.floor(sy)):getColorRGB32()
    local fast = full_render(c, true):getPixel(math.floor(sx), math.floor(sy)):getColorRGB32()
    T.truthy(normal.r < 250, "the frame outline is grey in a clean render")
    T.eq(fast.r, 0, "the grey outline is black in a fast frame")
    c:on_remote({ t = "delete", note = c.note.id, ids = { frame.id } })
    T.falsy(c.note.by_id[frame.id], "a remote frame deletion is applied")
    Env.check_errors()
end)

T.case("clear the note and undo", function()
    local c = canvas()
    local n = #c.note.elements
    c:on_button("clear")
    Env.press("Clear")
    T.eq(#c.note.elements, 0)
    c:on_button("undo")
    T.eq(#c.note.elements, n)
    Env.check_errors()
end)

-- A stand-in for direct driver access on MTK Kobos: every update is
-- accepted and gets a marker.
local function fake_hwtcon()
    local hw = { sent = {} }
    local function rec(kind)
        return function(self, x, y, w, h)
            Env.Screen:_get_next_marker()
            self.sent[#self.sent + 1] = { kind, x, y, w, h }
            return true
        end
    end
    hw.send_du, hw.send_pen, hw.send_clean = rec("du"), rec("pen"), rec("clean")
    hw.send_gentle, hw.send_full, hw.send_a2 = rec("gentle"), rec("full"), rec("a2")
    function hw:wait_complete() return true end
    function hw:get_powerdown_delay() return 500 end
    function hw:set_powerdown_delay() return true end
    return hw
end

T.case("direct driver path: live ink, clean refresh and drag frames", function()
    local c = canvas()
    c.hwtcon = fake_hwtcon()
    shared.settings:set("refresh_mode", "a2_pen")
    shared.settings:set("display_pwrdown_delay", 2000)
    c.refresh = c:new_refresh_state()
    c.pacer = c:new_pacer()
    Env.stroke({ 150, 300, 200, 350, 260, 330 })
    local kinds = {}
    for _, s in ipairs(c.hwtcon.sent) do kinds[s[1]] = (kinds[s[1]] or 0) + 1 end
    T.truthy(kinds.pen, "live ink went to the driver")
    T.truthy(kinds.clean, "the clean refresh went to the driver")
    pan_and_check(c, MOVES, "pan with direct DU frames")
    kinds = {}
    for _, s in ipairs(c.hwtcon.sent) do kinds[s[1]] = (kinds[s[1]] or 0) + 1 end
    T.truthy(kinds.du, "the first drag frame went to the driver as DU")
    T.truthy(kinds.a2, "the later drag frames went to the driver as A2, the default")
    screen_equals_canvas(c, "screen after the drag")
    shared.settings:set("cleanup_mode", "gentle")
    c.refresh = c:new_refresh_state()
    Env.stroke({ 150, 500, 200, 550, 260, 530 })
    c:onFlushSettings()
    c:onSuspend()
    c:onResume()
    Env.advance(1)
    shared.settings:set("refresh_mode", "du")
    shared.settings:set("cleanup_mode", "full")
    shared.settings:set("display_pwrdown_delay", 0)
    c:restore_powerdown_delay()
    T.eq(c.hwtcon.sent and #c.hwtcon.sent > 0, true)
    c.hwtcon = nil
    c.refresh = c:new_refresh_state()
    c.pacer = c:new_pacer()
    Env.check_errors()
end)

-- Kinds of the drag frames a fake driver received, with "+skip" when the
-- colour processing was skipped.
local function frame_kinds(hw)
    local out = {}
    for _, s in ipairs(hw.sent) do
        if s[1] == "du" or s[1] == "a2" then
            out[#out + 1] = s[1] .. (s[6] and "+skip" or "")
        end
    end
    return out
end

T.case("drag frames: without colour processing, retried with it, A2 after a first DU frame", function()
    local c = canvas()
    local hw = fake_hwtcon()
    local refuse = {}
    local function rec(kind)
        return function(self, x, y, w, h, skip)
            if refuse[kind] or (skip and refuse.skip) then
                return false
            end
            Env.Screen:_get_next_marker()
            self.sent[#self.sent + 1] = { kind, x, y, w, h, skip and true or false }
            return true
        end
    end
    hw.send_du = rec("du")
    hw.send_a2 = function(self, x, y, w, h) return rec("a2")(self, x, y, w, h, true) end
    c.hwtcon = hw
    local function drag(mode, label)
        shared.settings:set("drag_refresh", mode)
        c.refresh = c:new_refresh_state()
        c.pacer = c:new_pacer()
        hw.sent = {}
        pan_and_check(c, MOVES, label)
        screen_equals_canvas(c, label .. ": screen after the drag")
        return frame_kinds(hw)
    end
    local kinds = drag("fast", "fast")
    T.truthy(#kinds > 2, "frames were sent")
    for _, k in ipairs(kinds) do T.eq(k, "du+skip") end
    refuse.skip = true
    kinds = drag("fast", "fast, flag refused")
    T.eq(kinds[1], "du", "the refused frame went out again without the flag")
    T.eq(hw.no_skip, true)
    for _, k in ipairs(kinds) do T.eq(k, "du") end
    refuse.skip, hw.no_skip = nil, false
    kinds = drag("a2_fast", "a2_fast")
    T.eq(kinds[1], "du+skip", "the first frame is DU")
    T.truthy(#kinds > 2)
    for i = 2, #kinds do T.eq(kinds[i], "a2+skip") end
    refuse.a2 = true
    kinds = drag("a2_fast", "a2_fast, A2 refused")
    for _, k in ipairs(kinds) do T.eq(k, "du+skip") end
    T.eq(c.refresh.drag_mode, "fast")
    shared.settings:set("drag_refresh", "a2_pen")
    T.eq(c:new_refresh_state().drag_mode, "a2_fast", "the old A2 pen mode drag reads as a2_fast")
    shared.settings:set("drag_refresh", "fast")
    c.hwtcon = nil
    c.refresh = c:new_refresh_state()
    c.pacer = c:new_pacer()
    Env.check_errors()
end)

T.case("pen key pans; mouse mode clicks", function()
    local c = canvas()
    local x0, y0 = c.view.x, c.view.y
    Env.input.stylus_highlighter_active = true
    Env.pen_down(300, 400)
    for i = 1, 10 do Env.pen_move(300 + i * 5, 400 + i * 7) end
    T.eq(c.pen.mode, "pan")
    Env.pen_up(350, 470)
    Env.input.stylus_highlighter_active = false
    Env.advance(1)
    T.truthy(c.view.x ~= x0 or c.view.y ~= y0, "the pen key panned")
    T.falsy(c.gesture.frame_view, "the drag ended")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after the pen pan")
    c.state.mouse = true
    Env.input.stylus_highlighter_active = true
    Env.pen_down(300, 400)
    Env.pen_up(300, 400)
    Env.input.stylus_highlighter_active = false
    c.state.mouse = false
    Env.advance(1)
    Env.check_errors()
end)

T.case("holding the sync cell with two paired Macs asks which one, above the note", function()
    local c = canvas()
    local macs = shared.macs
    macs:add{ fingerprint = string.rep("ab", 32), token = "t1", hub = "Studio", host = "10.0.0.2" }
    macs:add{ fingerprint = string.rep("cd", 32), token = "t2", hub = "Laptop", host = "10.0.0.3" }
    local from = #Env.widgets + 1
    c:long_press("sync")
    Env.tick()
    local dialogs = Env.widgets_of("buttons", from)
    T.eq(#dialogs, 1, "the Mac picker opened")
    T.eq(Env.top(), dialogs[1], "the picker is above the note")
    Env.press("Cancel")
    T.falsy(Env.shown(dialogs[1]))
    macs:remove(string.rep("ab", 32))
    macs:remove(string.rep("cd", 32))
    Env.check_errors()
end)

T.case("suspend in the middle of a finger drag and of a stroke", function()
    local c = canvas()
    c:onTouch()
    for i = 1, 5 do
        Env.advance(0.03)
        c:onPan(nil, { relative = { x = i * 6, y = i * 4 } })
    end
    c:onSuspend()
    Env.advance(5)
    c:onResume()
    Env.advance(1)
    -- The release came after the wake.
    c:onPanRelease()
    Env.advance(1)
    T.falsy(c.gesture.frame_view, "the drag ended")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after a drag over a suspend")
    local n = #c.note.elements
    Env.pen_down(200, 500)
    Env.pen_move(240, 520)
    Env.pen_move(280, 530)
    c:onSuspend()
    T.eq(#c.note.elements, n + 1, "the stroke was kept")
    T.falsy(c.pen.down, "the pen was lifted")
    Env.advance(5)
    c:onResume()
    -- The pen comes back already up.
    Env.pen_up(280, 530)
    Env.advance(1)
    T.eq(#c.note.elements, n + 1)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after a stroke over a suspend")
    Env.check_errors()
end)

T.case("turn the screen and back, with drags", function()
    local c = canvas()
    c:on_button("rotate")
    T.eq(c.sw, 800, "wide now")
    T.eq(c.canvas_bb:getWidth(), 800)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after the turn")
    pan_and_check(c, MOVES, "pan on its side")
    local n = #c.note.elements
    Env.stroke({ 300, 300, 400, 350, 700, 330 })
    T.eq(#c.note.elements, n + 1, "the pen draws on its side")
    local el = c.note.elements[n + 1]
    local x, y = c.view:to_screen(el.x + el.points[#el.points][1], el.y + el.points[#el.points][2])
    T.near(x, 700, 1, "where the pen was")
    T.near(y, 330, 1)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "the stroke on its side")
    c:on_button("rotate")
    T.eq(c.sw, 600)
    pan_and_check(c, MOVES, "pan upright again")
    Env.check_errors()
end)

T.case("night mode: ink and drags on an inverted screen", function()
    local c = canvas()
    Env.Screen.bb:invert()
    Env.Screen.night_mode = true
    UIManagerRepaint()
    Env.stroke({ 150, 600, 200, 650, 260, 630 })
    pan_and_check(c, MOVES, "pan in night mode")
    UIManagerRepaint()
    screen_equals_canvas(c, "screen shows the canvas in night mode")
    Env.Screen.bb:invert()
    Env.Screen.night_mode = false
    Env.check_errors()
end)

T.case("toasts, dialogs on top and a book opened over the note", function()
    local c = canvas()
    local InfoMessage = require("ui/widget/infomessage")
    local toast = InfoMessage:new{ text = "hello", timeout = 2 }
    Env.UIManager:show(toast)
    Env.pen_down(300, 400)
    Env.pen_up(300, 400)
    Env.tick()
    T.falsy(Env.shown(toast), "the pen closed the toast")
    local n = #c.note.elements
    -- A dialog on top takes the pen.
    local dialog = require("ui/widget/buttondialog"):new{ modal = true, buttons = {} }
    Env.UIManager:show(dialog)
    Env.stroke({ 300, 400, 320, 420 })
    T.eq(#c.note.elements, n, "no ink under a dialog")
    Env.UIManager:close(dialog)
    -- The menu opens a book over the note: the note closes.
    local opened = 0
    c.on_menu = function() opened = opened + 1 end
    c:on_button("menu")
    T.eq(opened, 1, "the menu opened")
    T.falsy(c.modal)
    -- Loaded on the device whenever a book can open.
    require("apps/reader/readerui")
    local reader = { name = "reader", handleEvent = function() end }
    Env.ReaderUI.instance = reader
    Env.UIManager:show(reader)
    Env.advance(2)
    T.falsy(Canvas.current(), "the note closed under the book")
    Env.UIManager:close(reader)
    Env.ReaderUI.instance = nil
    Env.check_errors()
end)

T.case("a picture whose bytes are missing, then arrive", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local Blitbuffer = Env.Blitbuffer
    local pic = Blitbuffer.new(64, 48, Blitbuffer.TYPE_BBRGB32)
    pic:fill(Blitbuffer.ColorRGB32(0x10, 0x20, 0x30, 0xFF))
    local el = assert(c:add_image_bb(pic, { box = { 50, 300, 250, 450 } }))
    local path = shared.store:file_path(c.note.id, el.fileId)
    local f = io.open(path, "rb")
    local data = f:read("*a")
    f:close()
    c:onClose()
    Env.tick()
    os.remove(path)
    plugin:open_last()
    Env.tick()
    c = canvas()
    T.truthy(c.images:is_missing(el.fileId), "drawn as an outline")
    pan_and_check(c, MOVES, "pan over a missing picture")
    shared.store:write_file(c.note.id, el.fileId, data)
    c:on_picture_file(c.note.id, el.fileId)
    Env.advance(2)
    T.falsy(c.images:is_missing(el.fileId), "read again")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "shown once its bytes came")
    c:onClose()
    Env.tick()
    Env.check_errors()
end)

T.case("Screen updates through KOReader: the canvas leaves the display driver alone", function()
    local made = {}
    local saved = Canvas.new_hwtcon
    Canvas.new_hwtcon = function()
        local hw = fake_hwtcon()
        hw.send_a2 = hw.send_du
        made[#made + 1] = hw
        return hw
    end
    shared.settings:set("pan_lock", false)
    shared.settings:set("drag_refresh", "fast")
    shared.settings:set("refresh_mode", "du")
    shared.settings:set("koreader_updates", false)
    plugin:new_note()
    Env.tick()
    local c = canvas()
    T.truthy(c.hwtcon == made[1], "direct updates by default")
    Env.stroke({ 150, 300, 200, 350, 260, 330 })
    Env.advance(2)
    T.truthy(#made[1].sent > 0, "the clean refresh went to the driver")
    c:onClose()
    Env.tick()

    shared.settings:set("koreader_updates", true)
    plugin:new_note()
    Env.tick()
    c = canvas()
    T.eq(c.hwtcon, nil, "no driver access with the setting on")
    T.eq(#made, 1, "the driver was not even opened")
    Env.stroke({ 150, 300, 200, 350, 260, 330 })
    Env.advance(2)
    screen_equals_canvas(c, "ink through KOReader")
    tap(c, 10, 100)
    T.truthy(c.state.side_open)
    Env.advance(1)
    screen_equals_canvas(c, "the side bar through KOReader")
    tap(c, 10, 100)
    pan_and_check(c, MOVES, "drag through KOReader")
    Env.advance(1)
    screen_equals_canvas(c, "after the drag through KOReader")
    c:on_button("clean")
    Env.advance(1)
    screen_equals_canvas(c, "Refresh through KOReader")
    c:onClose()
    Env.tick()
    shared.settings:set("koreader_updates", false)
    Canvas.new_hwtcon = saved
    Env.check_errors()
end)

-- Settings changed in the menu over an open note, through the real menu
-- items (Env.open_menu, Env.type_setting and friends), without reopening
-- the note.

-- A stand-in driver that also records the drag frames with their flag
-- and the power down delays it was given.
local function recording_hwtcon()
    local hw = fake_hwtcon()
    hw.delays = {}
    local function frame(kind)
        return function(self, x, y, w, h, skip)
            Env.Screen:_get_next_marker()
            self.sent[#self.sent + 1] = { kind, x, y, w, h, skip and true or false }
            return true
        end
    end
    hw.send_du = frame("du")
    local a2 = frame("a2")
    hw.send_a2 = function(self, x, y, w, h) return a2(self, x, y, w, h, true) end
    function hw:set_powerdown_delay(ms)
        self.delays[#self.delays + 1] = ms
        return true
    end
    return hw
end

-- The drivers the canvas opened through the Canvas.new_hwtcon seam.
local made = {}
local real_new_hwtcon = Canvas.new_hwtcon

local function sent_kinds(hw, from)
    local kinds = {}
    for i = from or 1, #hw.sent do
        local k = hw.sent[i][1]
        kinds[k] = (kinds[k] or 0) + 1
    end
    return kinds
end

local SETTINGS_BEFORE = {
    pan_lock = false, drag_refresh = "fast", refresh_mode = "du", koreader_updates = false,
    cleanup_delay_ms = 600, cleanup_mode = "full", live_dither = false, pen_diagnostics = false,
    refresh_every = 100, refresh_interval_ms = 16, gesture_end_refresh = "full", live_black = true,
    display_pwrdown_delay = 5000, pen_multiplier = 4.25, width_multiplier = 3,
    color = "#1e1e1e", width = 1, text_size = 28,
}

T.case("refresh settings changed in the menu apply to the open note at once", function()
    if canvas() then
        canvas():onClose()
        Env.tick()
    end
    Canvas.new_hwtcon = function()
        local hw = recording_hwtcon()
        made[#made + 1] = hw
        return hw
    end
    for k, v in pairs(SETTINGS_BEFORE) do
        shared.settings:set(k, v)
    end
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local hw = c.hwtcon
    T.truthy(hw and hw == made[#made], "direct updates")
    Env.stroke({ 150, 300, 200, 350, 260, 330 }, { after = 0.1 })
    local r = c.refresh
    T.truthy(r.cw > 0, "the clean refresh waits")
    local menu = Env.open_menu(c)
    T.falsy(c:on_top(), "the menu covers the note")
    local at_open = #hw.sent
    Env.type_setting(plugin, "Clean refresh delay", 30)
    T.eq(c.refresh, r, "the refresh state is the same table")
    T.near(r.cleanup_delay, 0.03, 1e-9)
    -- Under the menu too it waits until the ink below is done (live ink
    -- runs for about a quarter of a second), then goes out, well before
    -- the old delay of 0.6 s.
    Env.advance(0.3)
    T.eq(r.cw, 0, "the clean refresh that waited went out with the shorter delay once the ink was done")
    Env.choose_setting(plugin, "Live ink refresh", "A2 pen mode")
    T.eq(r.mode, "a2_pen")
    Env.type_setting(plugin, "Refresh every N samples", 5)
    T.eq(r.every, 5)
    Env.type_setting(plugin, "Refresh interval", 40)
    T.near(r.interval, 0.04, 1e-9)
    Env.choose_setting(plugin, "Clean refresh of black ink", "Gentle")
    T.eq(r.cleanup_mode, "gentle")
    Env.toggle_setting(plugin, "Live ink in pure black")
    T.eq(r.live_black, false)
    Env.toggle_setting(plugin, "Dither live refresh")
    T.eq(r.dither, true)
    Env.choose_setting(plugin, "Refresh after pan or zoom", "Partial")
    T.eq(r.gesture_end_mode, "partial")
    Env.type_setting(plugin, "Display power down delay", 3000)
    T.eq(r.pwrdown_delay, 3000)
    T.eq(hw.delays[#hw.delays], 3000, "the driver got the new power down delay")
    T.eq(#hw.sent, at_open, "no driver update while the menu covers the note")
    Env.close_menu(menu)
    screen_equals_canvas(c, "after the menu closed")

    -- New ink goes out with the new settings, straight to the driver.
    local from = #hw.sent + 1
    Env.stroke({ 150, 500, 200, 550, 260, 530 })
    local kinds = sent_kinds(hw, from)
    T.truthy(kinds.pen, "A2 pen mode live ink")
    T.truthy(kinds.gentle, "the gentle clean refresh")
    T.falsy(kinds.clean, "no full clean refresh")
    screen_equals_canvas(c, "after ink with the new settings")

    -- A longer delay chosen while a clean refresh waits: it waits that
    -- long, then still goes out.
    Env.stroke({ 300, 500, 340, 560, 380, 530 }, { after = 0.01 })
    T.truthy(r.cw > 0, "the clean refresh waits")
    menu = Env.open_menu(c)
    Env.type_setting(plugin, "Clean refresh delay", 2000)
    Env.close_menu(menu)
    from = #hw.sent + 1
    Env.advance(1)
    T.truthy(r.cw > 0, "it still waits after 1 s")
    T.falsy(sent_kinds(hw, from).gentle)
    Env.advance(1.5)
    T.eq(r.cw, 0, "it went out")
    T.truthy(sent_kinds(hw, from).gentle, "to the driver")
    screen_equals_canvas(c, "after the longer delay")
    Env.check_errors()
end)

T.case("the drag refresh changed in the menu: the next drag sends frames of the new kind", function()
    local c = canvas()
    local hw = c.hwtcon
    local menu = Env.open_menu(c)
    Env.choose_setting(plugin, "Refresh while dragging the page", "A2, fastest")
    T.eq(c.refresh.drag_mode, "a2_fast")
    Env.close_menu(menu)
    hw.sent = {}
    pan_and_check(c, MOVES, "drag after the change to A2")
    local kinds = frame_kinds(hw)
    T.truthy(#kinds > 2, "frames were sent")
    T.eq(kinds[1], "du+skip", "the first frame is DU")
    for i = 2, #kinds do T.eq(kinds[i], "a2+skip") end
    screen_equals_canvas(c, "screen after the A2 drag")
    menu = Env.open_menu(c)
    Env.choose_setting(plugin, "Refresh while dragging the page", "Fast")
    Env.close_menu(menu)
    hw.sent = {}
    pan_and_check(c, MOVES, "drag after the change back to fast")
    kinds = frame_kinds(hw)
    T.truthy(#kinds > 2, "frames were sent")
    for _, k in ipairs(kinds) do T.eq(k, "du+skip") end
    screen_equals_canvas(c, "screen after the fast drag")
    Env.check_errors()
end)

T.case("Screen updates through KOReader switched on and off in the menu over an open note", function()
    local c = canvas()
    local hw = c.hwtcon
    local inflight = c.inflight
    local menu = Env.open_menu(c)
    Env.toggle_setting(plugin, "Screen updates through KOReader")
    T.eq(c.hwtcon, nil, "the driver was let go of")
    T.eq(hw.delays[#hw.delays], 500, "with its power down delay put back")
    T.truthy(c.inflight ~= inflight and c.inflight.wait == nil, "a tracker without the driver's wait")
    T.eq(c.refresh.mode, "du", "A2 pen mode needs the driver")
    Env.close_menu(menu)
    screen_equals_canvas(c, "after the switch")
    local sent = #hw.sent
    Env.stroke({ 150, 300, 200, 350, 260, 330 })
    Env.advance(2)
    screen_equals_canvas(c, "ink through KOReader")
    tap(c, 10, 100)
    T.truthy(c.state.side_open)
    Env.advance(1)
    screen_equals_canvas(c, "the side bar through KOReader")
    tap(c, 10, 100)
    pan_and_check(c, MOVES, "drag through KOReader")
    Env.advance(1)
    screen_equals_canvas(c, "after the drag through KOReader")
    c:on_button("clean")
    Env.advance(1)
    screen_equals_canvas(c, "Refresh through KOReader")
    T.eq(#hw.sent, sent, "nothing went to the driver it let go of")

    menu = Env.open_menu(c)
    Env.toggle_setting(plugin, "Screen updates through KOReader")
    local hw2 = made[#made]
    T.truthy(c.hwtcon == hw2 and hw2 ~= hw, "the driver was opened again")
    T.eq(hw2.delays[#hw2.delays], 3000, "and its power down delay raised")
    T.truthy(c.inflight.wait, "the tracker waits for the driver")
    T.eq(c.refresh.mode, "a2_pen")
    Env.close_menu(menu)
    screen_equals_canvas(c, "after the switch back")
    Env.stroke({ 150, 600, 200, 650, 260, 630 })
    Env.advance(2)
    local kinds = sent_kinds(hw2)
    T.truthy(kinds.pen, "live ink to the driver")
    T.truthy(kinds.gentle, "the clean refresh to the driver")
    screen_equals_canvas(c, "ink straight to the driver again")
    pan_and_check(c, MOVES, "drag straight to the driver again")
    T.truthy(#frame_kinds(hw2) > 2, "drag frames to the driver")
    screen_equals_canvas(c, "after that drag")
    Env.check_errors()
end)

T.case("the width multipliers changed in the menu redraw the note", function()
    local c = canvas()
    local before = full_render(c, false)
    T.eq(differing(before, c.canvas_bb, 0, 0, c.sw, c.sh), 0)
    local menu = Env.open_menu(c)
    Env.type_setting(plugin, "Pen width multiplier", 9)
    T.eq(c.renderer.pen_multiplier, 9)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "the canvas buffer is a full render")
    T.truthy(differing(before, c.canvas_bb, 0, 0, c.sw, c.sh) > 0, "the strokes got wider")
    Env.type_setting(plugin, "Shape width multiplier", 4)
    T.eq(c.renderer.width_multiplier, 4)
    Env.close_menu(menu)
    screen_equals_canvas(c, "wider strokes on the screen")
    menu = Env.open_menu(c)
    Env.type_setting(plugin, "Pen width multiplier", 4.25)
    Env.type_setting(plugin, "Shape width multiplier", 3)
    Env.close_menu(menu)
    T.eq(differing(before, c.canvas_bb, 0, 0, c.sw, c.sh), 0, "back as before")
    screen_equals_canvas(c, "back as before on the screen")
    Env.check_errors()
end)

T.case("pen diagnostics switched on and off in the menu over an open note", function()
    local c = canvas()
    c:on_button("top")
    T.truthy(c.state.top_open)
    local top = c:drawable_top()
    local menu = Env.open_menu(c)
    Env.toggle_setting(plugin, "Show pen diagnostics")
    T.truthy(c.diag.enabled)
    T.truthy(c.perf, "the speed counters run")
    T.eq(c:drawable_top(), top + 20, "the line takes its strip under the top bar")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "with the line")
    Env.close_menu(menu)
    Env.stroke({ 150, 400, 200, 450, 260, 430 })
    Env.advance(1)
    T.truthy(c.diag.samples > 0, "the line counts pen samples")
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "after ink with the line")
    screen_equals_canvas(c, "the line on the screen")
    menu = Env.open_menu(c)
    Env.toggle_setting(plugin, "Show pen diagnostics")
    T.falsy(c.diag.enabled)
    T.eq(c.perf, nil)
    T.eq(c:drawable_top(), top)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "without the line")
    Env.close_menu(menu)
    Env.advance(1)
    screen_equals_canvas(c, "the line gone from the screen")
    c:on_button("top")
    Env.advance(1)
    Env.check_errors()
end)

-- Picks the first choice of a settings item that is not the current one.
local function choose_other(label)
    for _, sub in ipairs(Env.settings_item(plugin, label).sub_item_table) do
        if not sub.checked_func() then
            sub.callback()
            Env.tick()
            return
        end
    end
    error("no other choice in " .. label)
end

T.case("eraser, pen key, defaults and switches changed in the menu reach the open note", function()
    local c = canvas()
    local settings = shared.settings
    local menu = Env.open_menu(c)
    Env.type_setting(plugin, "Eraser radius", 30)
    T.eq(c.eraser_radius, 30)
    Env.choose_setting(plugin, "Pen key that pans", "Key 331")
    T.eq(c.pan_button, "btn331")
    Env.choose_setting(plugin, "Pen key that pans", "Key 332")
    T.eq(c.pan_button, "btn332")
    local color, width, size = c.state.color, c.state.width, c.state.text_size
    choose_other("Default color")
    T.truthy(c.state.color ~= color and c.state.color == settings:get("color"), "the default colour")
    choose_other("Default width")
    T.truthy(c.state.width ~= width and c.state.width == settings:get("width"), "the default width")
    choose_other("Text size")
    T.truthy(c.state.text_size ~= size and c.state.text_size == settings:get("text_size"), "the text size")
    Env.toggle_setting(plugin, "Debug logging")
    T.eq(c.debug_log, true)
    Env.toggle_setting(plugin, "Debug logging")
    T.eq(c.debug_log, false)
    Env.toggle_setting(plugin, "Pen reports no pressure")
    T.eq(c.use_slot_id, true)
    T.eq(c.diag.contact_mode, "id (setting)")
    Env.toggle_setting(plugin, "Pen reports no pressure")
    T.eq(c.use_slot_id, false)
    T.eq(c.diag.contact_mode, "pressure")
    c.hover.active = true
    Env.toggle_setting(plugin, "Send pen hover")
    T.eq(c.hover.enabled, false)
    T.eq(c.hover.active, false, "the hover in progress ended")
    Env.toggle_setting(plugin, "Send pen hover")
    T.eq(c.hover.enabled, true)
    local boosts = 0
    local Device = Env.Device
    local perf, default = Device.performanceCPUGovernor, Device.defaultCPUGovernor
    Device.performanceCPUGovernor = function() boosts = boosts + 1 end
    Device.defaultCPUGovernor = function() boosts = boosts - 1 end
    Env.toggle_setting(plugin, "Boost CPU")
    T.eq(c.cpu_boosted, true)
    T.eq(boosts, 1)
    Env.toggle_setting(plugin, "Boost CPU")
    T.eq(c.cpu_boosted, false)
    T.eq(boosts, 0)
    Device.performanceCPUGovernor, Device.defaultCPUGovernor = perf, default
    Env.close_menu(menu)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "the toolbar shows the defaults")
    screen_equals_canvas(c, "after the menu closed")
    -- The next stroke takes the new default colour and width.
    Env.stroke({ 150, 700, 200, 720, 260, 710 })
    local last = c.note.elements[#c.note.elements]
    T.eq(last.strokeColor, c.state.color)
    T.eq(last.strokeWidth, c.state.width)
    settings:set("eraser_radius", 12)
    Env.check_errors()
end)

T.case("any setting applied twice, an unknown one, and in write in box mode", function()
    local c = canvas()
    for _, key in ipairs({ "refresh_mode", "cleanup_delay_ms", "drag_refresh", "display_pwrdown_delay",
        "koreader_updates", "pen_multiplier", "pen_diagnostics", "color", "hover_cursor", "cpu_boost",
        "pen_no_pressure", "snap_shapes", "paper", "show_toolbar", "export_dir", "hub_host" }) do
        c:apply_settings(key)
        c:apply_settings(key)
    end
    c:apply_settings("no_such_setting")
    c:apply_settings(nil)
    Env.advance(1)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "nothing changed")
    screen_equals_canvas(c, "nothing changed on the screen")
    -- Write in box mode stays on through changes that redraw.
    c:on_button("rectangle")
    Env.stroke({ 150, 300, 300, 400, 400, 450 })
    c:on_button("pen")
    local box = c.note.elements[#c.note.elements]
    c:select({ box.id })
    local x, y, w, h = c.selection:frame(c.view)
    for _ = 1, 2 do
        Env.pen_down(x + w / 2, y + h / 2)
        Env.pen_up(x + w / 2, y + h / 2)
        Env.advance(0.1)
    end
    Env.tick()
    T.truthy(c.writing, "write in box mode is on")
    local view = c.view:copy()
    local menu = Env.open_menu(c)
    Env.type_setting(plugin, "Pen width multiplier", 6)
    Env.toggle_setting(plugin, "Show pen diagnostics")
    Env.toggle_setting(plugin, "Show pen diagnostics")
    Env.toggle_setting(plugin, "Screen updates through KOReader")
    Env.toggle_setting(plugin, "Screen updates through KOReader")
    Env.close_menu(menu)
    T.truthy(c.writing, "still in write in box mode")
    T.eq(c.view.x, view.x)
    T.eq(c.view.scale, view.scale)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, "in write in box mode")
    screen_equals_canvas(c, "write in box mode on the screen")
    Env.stroke({ 200, 400, 250, 420, 300, 410 })
    local last = c.note.elements[#c.note.elements]
    T.truthy(#last.groupIds > 0, "the stroke joined the box's group")
    c:on_button("done")
    T.falsy(c.writing)
    menu = Env.open_menu(c)
    Env.type_setting(plugin, "Pen width multiplier", 4.25)
    Env.close_menu(menu)
    Env.advance(1)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0)
    Env.check_errors()
end)

T.case("a setting changed with no note open does nothing to a note", function()
    canvas():onClose()
    Env.tick()
    T.falsy(canvas())
    local opened = #made
    Env.toggle_setting(plugin, "Show pen diagnostics")
    Env.toggle_setting(plugin, "Show pen diagnostics")
    Env.toggle_setting(plugin, "Screen updates through KOReader")
    Env.toggle_setting(plugin, "Screen updates through KOReader")
    Env.type_setting(plugin, "Pen width multiplier", 5)
    Env.choose_setting(plugin, "Refresh while dragging the page", "DU")
    T.eq(#made, opened, "no driver was opened")
    T.falsy(canvas())
    for k, v in pairs(SETTINGS_BEFORE) do
        shared.settings:set(k, v)
    end
    Canvas.new_hwtcon = real_new_hwtcon
    Env.check_errors()
end)

T.case("a number setting refuses what it does not take, says why and keeps its dialog", function()
    T.falsy(canvas())
    local settings = shared.settings
    local port = settings:get("hub_port")
    local ports = {}
    shared.sync.set_address = function(self, host, p)
        ports[#ports + 1] = p
        return getmetatable(self).__index.set_address(self, host, p)
    end
    -- Saves `typed` in the open dialog and returns the message it gave.
    local function refused(dialog, typed)
        dialog.typed = typed
        Env.press_top("Save")
        local said = Env.top()
        T.truthy(said ~= dialog and said.text, "a message for " .. typed)
        Env.UIManager:close(said)
        Env.tick()
        T.eq(Env.top(), dialog, "the dialog stays for " .. typed)
        return said.text
    end
    Env.settings_item(plugin, "Hub port").callback(nil)
    local dialog = Env.top()
    T.eq(dialog.kind, "input")
    T.eq(dialog.input_type, "number")
    for _, bad in ipairs({ "", "0", "65536", "80.5", "port" }) do
        T.eq(refused(dialog, bad), "Hub port takes a whole number from 1 to 65535. Nothing was saved.")
    end
    T.eq(settings:get("hub_port"), port, "nothing saved")
    T.eq(#ports, 0, "the sync client kept its port")
    dialog.typed = "8790"
    Env.press_top("Save")
    T.falsy(Env.shown(dialog))
    T.eq(settings:get("hub_port"), 8790)
    T.same(ports, { 8790 })
    shared.sync.set_address = nil
    settings:set("hub_port", port)
    shared.sync:set_address(settings:get("hub_host"), port)
    Env.settings_item(plugin, "Refresh every N samples").callback(nil)
    dialog = Env.top()
    T.eq(refused(dialog, "2.5"), "Refresh every N samples takes a whole number of 1 or more. Nothing was saved.")
    Env.press_top("Cancel")
    Env.settings_item(plugin, "Pen width multiplier").callback(nil)
    dialog = Env.top()
    T.eq(refused(dialog, "0"), "Pen width multiplier takes a number above 0, like 2.5. Nothing was saved.")
    Env.press_top("Cancel")
    T.eq(settings:get("refresh_every"), SETTINGS_BEFORE.refresh_every)
    T.eq(settings:get("pen_multiplier"), SETTINGS_BEFORE.pen_multiplier)
    T.falsy(Env.shown(dialog), "the dialog closed")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
