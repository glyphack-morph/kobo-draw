-- Places on the canvas: name a selection, add from the list, navigate at
-- the same zoom, rename and remove with undo, and list frames from the Mac.

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_places.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")
local Places = require("kobodraw.places")

local plugin = KoboDraw:new{}

local function fresh()
    plugin:new_note()
    Env.tick()
    return Canvas.current()
end

local function open_places(c)
    if not c.state.side_open then c:on_button("side") end
    T.truthy(c.toolbar:side_cell_rect("places"), "Places is on the side bar")
    c:on_button("places")
    local menu = Env.top()
    T.eq(menu.kind, "menu")
    T.eq(menu.title, "Places")
    T.eq(menu.modal, true, "the list is modal over the canvas")
    T.eq(menu.shown[1].text, "Add a place here")
    return menu
end

local function name_from_dialog(name, button)
    local dialog = Env.top()
    T.eq(dialog.kind, "input")
    T.eq(dialog.title, "Name of this place")
    T.eq(dialog.modal, true, "name entry is modal over the canvas")
    dialog.typed = name
    Env.press_top(button or "Add")
    return dialog
end

T.case("Name this place makes a marker around a lasso selection and leaves the selection", function()
    local c = fresh()
    Env.stroke({ 220, 300, 260, 310, 300, 300 })
    c:on_button("select")
    Env.stroke({ 180, 260, 340, 260, 340, 350, 180, 350, 180, 260 })
    local selection = c.selection
    T.truthy(selection, "the handwritten title is selected")
    local box = selection:box()
    c:open_selection_menu()
    T.truthy(Env.top().modal, "the selection menu is modal")
    Env.press("Name this place")
    name_from_dialog(" Budget ")
    local frame = Places.list(c.note)[1]
    T.eq(frame.name, "Budget")
    T.near(frame.x, box[1] - 12, 0.001)
    T.near(frame.y, box[2] - 12, 0.001)
    T.near(frame.w, box[3] - box[1] + 24, 0.001)
    T.near(frame.h, box[4] - box[2] + 24, 0.001)
    T.eq(c.selection, selection, "the selection stays as it was")
    Env.check_errors()
end)

T.case("the list adds places, rejects duplicate and invalid names, and jumps without changing zoom", function()
    local c = Canvas.current()
    local first = Places.list(c.note)[1]
    open_places(c)
    Env.tap_item("Add a place here")
    local input = Env.top()
    T.eq(input.title, "Name of this place")
    input.typed = "Budget"
    Env.press_top("Add")
    T.eq(Env.top().kind, "info", "a duplicate is explained")
    T.eq(Env.top().modal, true)
    T.eq(#Places.list(c.note), 1)
    Env.dismiss("info")
    input = Env.top()
    input.typed = "Bad/name"
    Env.press_top("Add")
    T.eq(Env.top().kind, "info", "characters that cannot link are explained")
    T.eq(#Places.list(c.note), 1)
    Env.dismiss("info")
    input = Env.top()
    input.typed = "Reading"
    Env.press_top("Add")
    T.eq(#Places.list(c.note), 2)

    c.view.scale = 2.5
    c.view.x, c.view.y = -30, -40
    open_places(c)
    Env.tap_item(first.name)
    local sx, sy = c.view:to_screen(first.x, first.y)
    T.near(sx, c:drawable_left() + 12, 0.001, "the frame aligns at the drawable left")
    T.near(sy, c:drawable_top() + 12, 0.001, "the frame aligns at the drawable top")
    T.eq(c.view.scale, 2.5, "jump keeps the zoom")
    Env.check_errors()
end)

T.case("hold renames and removes a place, and one undo restores its frame and bound ink", function()
    local c = Canvas.current()
    local frame
    for _, place in ipairs(Places.list(c.note)) do
        if place.name == "Budget" then frame = c.note.by_id[place.id] end
    end
    local child = Excalidraw.freedraw("bound-ink", "#1e1e1e", 2, { frame.x + 10, frame.x + 30 },
        { frame.y + 10, frame.y + 30 }, { 0.5, 0.5 }, 4, c.note:now_ms())
    child.frameId = frame.id
    c.note:apply(Ink.change({}, { child }))

    open_places(c)
    Env.hold_item("Budget")
    T.eq(Env.top().kind, "buttons")
    T.truthy(Env.top().modal, "place actions are modal")
    Env.press("Rename")
    name_from_dialog("Plan", "Rename")
    T.eq(c.note.by_id[frame.id].name, "Plan")
    c:on_button("undo")
    T.eq(c.note.by_id[frame.id].name, "Budget", "rename is undoable")
    c:on_button("redo")
    T.eq(c.note.by_id[frame.id].name, "Plan")

    open_places(c)
    Env.hold_item("Plan")
    Env.press("Remove place")
    T.falsy(c.note.by_id[frame.id], "the marker is removed")
    T.truthy(c.note.by_id[child.id], "its ink remains")
    T.truthy(require("kobodraw.jsoncodec").is_null(c.note.by_id[child.id].frameId), "ink is unbound")
    c:on_button("undo")
    T.eq(c.note.by_id[frame.id].name, "Plan")
    T.eq(c.note.by_id[child.id].frameId, frame.id, "one undo restores the binding")
    Env.check_errors()
end)

T.case("a frame received from the Mac is listed, including an unnamed one", function()
    local c = Canvas.current()
    local frame = Excalidraw.frame("mac-place", "From Mac", 900, 1200, 400, 80, 31, c.note:now_ms())
    c:on_remote({ t = "add", note = c.note.id, el = frame })
    local unnamed = Excalidraw.frame("mac-unnamed", require("kobodraw.jsoncodec").null,
        500, 1400, 400, 80, 32, c.note:now_ms())
    c:on_remote({ t = "add", note = c.note.id, el = unnamed })
    open_places(c)
    T.truthy(Env.menu_item("From Mac"), "the named remote frame is listed")
    T.truthy(Env.menu_item("Frame"), "the unnamed remote frame is listed as Frame")
    Env.UIManager:close(Env.top())
    Env.check_errors()
end)

T.report()
