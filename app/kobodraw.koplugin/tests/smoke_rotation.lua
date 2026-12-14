--[[
Smoke test of the screen rotation on the way between a note and the notes
list, over the stand-ins of tests/smoke_env.lua with the real main.lua,
canvas and notes list. Going from a note to the list (the Notes and
Delete buttons, Draw > Notes in the menu over the note) keeps the screen
as the note had it; a note opened from the list opens the same way; the
screen goes back to KOReader's own rotation, once, when the owner closes
the last note or the list. A stand-in file manager lies under it all,
laid out for KOReader's rotation: it must only ever be painted in that
one. Only the top widget is ever pressed. Run on its own:

  luajit tests/smoke_rotation.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local W, H = 300, 400
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = W, h = H }

local T = require("helper")
T.file("smoke_rotation.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Event = require("ui/event")
local UIManager = Env.UIManager
local Screen = Env.Screen

local plugin = KoboDraw:new{}
local store, settings = plugin.shared.store, plugin.shared.settings

-- What happened, in order: turns of the screen, refreshes asked for (with
-- the rotation at that moment, which sets the size of a whole screen
-- refresh in KOReader) and paints of the file manager.
local log = {}

local set_rotation = Screen.setRotationMode
function Screen:setRotationMode(mode)
    log[#log + 1] = { kind = "turn", mode = mode }
    return set_rotation(self, mode)
end

local set_dirty = UIManager.setDirty
function UIManager:setDirty(widget, refreshtype, region)
    log[#log + 1] = { kind = "dirty", mode = refreshtype, region = region, rotation = Screen.rotation }
    return set_dirty(self, widget, refreshtype, region)
end

-- KOReader's file manager under everything, laid out for `layout`. A
-- rotation picked in KOReader's menu turns the screen and lays it out
-- again, as FileManager:onSetRotationMode does.
local fm = require("ui/widget/widget"):new{ name = "file manager", covers_fullscreen = true, layout = 0, misplaced = 0 }
function fm:paintTo(bb)
    log[#log + 1] = { kind = "paint", rotation = Screen.rotation, w = bb:getWidth(), h = bb:getHeight() }
    if Screen.rotation ~= self.layout then
        self.misplaced = self.misplaced + 1
    end
end
function fm:onSetRotationMode(mode)
    if mode ~= Screen.rotation then
        Screen:setRotationMode(mode)
    end
    self.layout = mode
end
require("apps/filemanager/filemanager").instance = fm
UIManager:show(fm)
Env.tick()

-- Three notes, newest first in the list: Gamma, Beta, Alpha.
local ids = {}
for i, name in ipairs({ "Alpha", "Beta", "Gamma" }) do
    local note = store:create(os.time() + i)
    note.name = name
    store:save(note)
    ids[name] = note.id
end

-- Back to the file manager alone, KOReader turned to `rotation` and the
-- file manager laid out for it, the landscape setting as given, and an
-- empty log. Whatever a failed case left open is closed first.
local function start(rotation, landscape)
    while Env.top() ~= fm do
        UIManager:close(Env.top())
    end
    Env.tick()
    if Screen.rotation ~= rotation then
        set_rotation(Screen, rotation)
    end
    fm.layout, fm.misplaced = rotation, 0
    settings:set("landscape", landscape and true or false)
    for k in pairs(log) do
        log[k] = nil
    end
    Env.tick()
end

-- The modes of the turns logged since `from` (an index into the log).
local function turns(from)
    local out = {}
    for i = from or 1, #log do
        if log[i].kind == "turn" then
            out[#out + 1] = log[i].mode
        end
    end
    return out
end

local function mark()
    return #log + 1
end

local function canvas()
    local c = Canvas.current()
    assert(c and Env.top() == c, "no note on top")
    return c
end

local function top_list()
    local menu = Env.top()
    assert(menu and menu.kind == "menu" and menu.title == "Notes", "the notes list is not on top")
    return menu
end

local function tap(c, x, y)
    Env.advance(0.5)
    c:onTouch()
    c:onTap(nil, { pos = { x = x, y = y } })
    Env.tick()
end

-- Taps a side bar button of the note on top with a finger, opening the
-- side bar first when it is closed.
local function press_side(id)
    local c = canvas()
    if not c.state.side_open then
        c:on_button("side")
        Env.tick()
    end
    local r = c.toolbar:side_cell_rect(id)
    assert(r, "no side bar cell " .. id)
    tap(c, 30, r[2] + r[4] / 2)
end

-- Opens a note from KOReader's Draw menu with no note open.
local function open_from_koreader(name)
    plugin:open_note(ids[name])
    Env.tick()
    return canvas()
end

-- The note on top, turned sideways with the Turn button from upright.
local function sideways_note(name)
    local c = open_from_koreader(name)
    T.eq(Screen.rotation, 0, "the note opens upright")
    press_side("rotate")
    T.eq(Screen.rotation, 1, "Turn turned the screen")
    return c
end

-- Checks that since `from` the screen turned exactly once, to `rotation`,
-- and that a refresh of the whole screen was asked for after that turn,
-- with the size of the turned screen, and the file manager painted in it.
local function check_turned_back(from, rotation, label)
    T.same(turns(from), { rotation }, label .. ": one turn back")
    T.eq(Screen.rotation, rotation, label .. ": the rotation")
    local turned, full, painted
    for i = from, #log do
        local e = log[i]
        if e.kind == "turn" then
            turned = i
        elseif turned and e.kind == "dirty" and e.mode == "full" and e.region == nil and e.rotation == rotation then
            full = full or i
        elseif full and e.kind == "paint" and e.rotation == rotation then
            painted = painted or e
        end
    end
    T.truthy(full, label .. ": a full refresh of the turned screen after the turn")
    T.truthy(painted, label .. ": the file manager painted after that")
    local w, h = W, H
    if rotation % 2 == 1 then
        w, h = H, W
    end
    T.eq(painted.w, w, label .. ": painted at the turned width")
    T.eq(painted.h, h, label .. ": painted at the turned height")
    T.eq(fm.misplaced, 0, label .. ": the file manager was never painted turned the wrong way")
end

-- The X of the list on top.
local function close_list()
    top_list():onClose()
    Env.tick()
end

-- The Close button of the note on top; the Draw dialog it shows goes.
local function close_note()
    press_side("close")
    T.eq(Canvas.current(), nil, "the note closed")
    T.eq(Env.top().kind, "buttons", "the Draw dialog")
    Env.dismiss("buttons")
end

T.case("Notes from a sideways note: the list is sideways; its X turns back once and repaints all", function()
    start(0, false)
    local a = sideways_note("Alpha")
    local from = mark()
    press_side("notes")
    T.falsy(Env.shown(a), "the note closed")
    top_list()
    T.eq(Screen.rotation, 1, "the list is sideways")
    T.same(turns(from), {}, "no turn on the way")
    from = mark()
    close_list()
    T.eq(Env.top(), fm, "the file manager is back")
    check_turned_back(from, 0, "X")
    Env.advance(10)
    T.same(turns(from), { 0 }, "and nothing turns later")
    Env.check_errors()
end)

T.case("the list closed any other way turns back the same way", function()
    start(0, false)
    sideways_note("Alpha")
    press_side("notes")
    local from = mark()
    -- The X and the back key run Menu:onClose (as close_list does); here
    -- the list is closed without it.
    UIManager:close(top_list())
    Env.tick()
    check_turned_back(from, 0, "close")
    Env.check_errors()
end)

T.case("a note tapped in the sideways list opens sideways; its Close turns back once", function()
    start(0, false)
    sideways_note("Alpha")
    press_side("notes")
    local from = mark()
    Env.tap_item("Beta")
    local b = canvas()
    T.eq(b.note.id, ids.Beta)
    T.eq(Screen.rotation, 1, "Beta is sideways")
    T.same(turns(from), {}, "no turn between the list and the note")
    T.eq(b.sw, H, "Beta is laid out sideways")
    from = mark()
    close_note()
    check_turned_back(from, 0, "Close")
    Env.check_errors()
end)

T.case("+ New note and the plus icon in the sideways list: the new note is sideways, Close turns back", function()
    for _, how in ipairs({ "line", "icon" }) do
        start(0, false)
        sideways_note("Alpha")
        press_side("notes")
        local count = #store:list()
        local from = mark()
        if how == "line" then
            Env.tap_item("+ New note")
        else
            top_list():onLeftButtonTap()
            Env.tick()
        end
        local c = canvas()
        T.eq(#store:list(), count + 1, how .. ": a new note")
        T.eq(Screen.rotation, 1, how .. ": the new note is sideways")
        T.same(turns(from), {}, how .. ": no turn")
        from = mark()
        close_note()
        check_turned_back(from, 0, how .. ": Close")
        store:delete(c.note.id)
    end
    Env.check_errors()
end)

T.case("Delete from a sideways note: the list is sideways; X or the next note's Close turns back", function()
    for _, after in ipairs({ "x", "open" }) do
        start(0, false)
        local note = store:create(os.time() + 100)
        note.name = "Spare"
        store:save(note)
        ids.Spare = note.id
        sideways_note("Spare")
        local from = mark()
        press_side("delete_note")
        T.eq(Env.top().kind, "confirm")
        Env.press("Delete")
        T.falsy(store:exists(note.id), after .. ": the note is deleted")
        top_list()
        T.eq(Screen.rotation, 1, after .. ": the list is sideways")
        T.same(turns(from), {}, after .. ": no turn on the way")
        from = mark()
        if after == "x" then
            close_list()
            check_turned_back(from, 0, "X after Delete")
        else
            Env.tap_item("Gamma")
            T.eq(canvas().note.id, ids.Gamma)
            T.eq(Screen.rotation, 1, "Gamma is sideways")
            T.same(turns(from), {}, "no turn between the list and the note")
            close_note()
            check_turned_back(from, 0, "Close after Delete")
        end
    end
    Env.check_errors()
end)

-- Draw > Notes in KOReader's top menu, opened over the note with the
-- side bar's Menu button. As KOReader's TouchMenu does, the item runs
-- while the menu is shown, and the menu closes after it.
local function draw_notes_over(c)
    local menu = Env.open_menu(c)
    for _, item in ipairs(plugin:draw_menu()) do
        if item.text == "Notes" then
            item.callback()
        end
    end
    UIManager:close(menu)
    Env.tick()
end

T.case("Draw > Notes over a sideways note: the list is sideways; X turns back once", function()
    start(0, false)
    local a = sideways_note("Alpha")
    local from = mark()
    draw_notes_over(a)
    T.falsy(Env.shown(a), "the note closed")
    top_list()
    T.eq(Screen.rotation, 1, "the list is sideways")
    T.same(turns(from), {}, "no turn on the way")
    from = mark()
    close_list()
    check_turned_back(from, 0, "X after Draw > Notes")
    Env.check_errors()
end)

T.case("Draw > Notes over a sideways note, then a note from the list: Close turns back once", function()
    start(0, false)
    draw_notes_over(sideways_note("Alpha"))
    local from = mark()
    Env.tap_item("Beta")
    T.eq(canvas().note.id, ids.Beta)
    T.eq(Screen.rotation, 1)
    T.same(turns(from), {})
    close_note()
    check_turned_back(from, 0, "Close")
    Env.check_errors()
end)

T.case("a chain A, B, C through the list: one turn back, at the last Close", function()
    start(0, false)
    sideways_note("Alpha")
    local from = mark()
    press_side("notes")
    Env.tap_item("Beta")
    T.eq(canvas().note.id, ids.Beta)
    press_side("notes")
    Env.tap_item("Gamma")
    T.eq(canvas().note.id, ids.Gamma)
    T.eq(Screen.rotation, 1, "C is sideways")
    T.same(turns(from), {}, "no turn on the way")
    close_note()
    check_turned_back(from, 0, "Close of C")
    Env.advance(10)
    T.same(turns(from), { 0 }, "only once")
    Env.check_errors()
end)

T.case("a chain where B turns upright and C sideways again: the list and C follow, Close turns back once", function()
    start(0, false)
    sideways_note("Alpha")
    press_side("notes")
    Env.tap_item("Beta")
    press_side("rotate")
    T.eq(Screen.rotation, 0, "B turned upright")
    T.falsy(settings:get("landscape"), "the setting follows")
    local from = mark()
    press_side("notes")
    T.eq(Screen.rotation, 0, "the list is upright")
    Env.tap_item("Gamma")
    T.eq(Screen.rotation, 0, "C opens upright")
    T.same(turns(from), {}, "no turn on the way")
    press_side("rotate")
    T.eq(Screen.rotation, 1, "C turned sideways")
    from = mark()
    close_note()
    check_turned_back(from, 0, "Close of C")
    Env.check_errors()
end)

T.case("a note that never turned the screen: nothing handed over, nothing turned or flashed", function()
    for _, rotation in ipairs({ 0, 1 }) do
        local label = "KOReader at " .. rotation
        start(rotation, false)
        local a = open_from_koreader("Alpha")
        T.eq(Screen.rotation, rotation, label .. ": the note did not turn")
        T.eq(a.rotation_before, nil)
        local from = mark()
        press_side("notes")
        top_list()
        local shown = mark()
        close_list()
        T.same(turns(from), {}, label .. ": no turn")
        for i = shown, #log do
            T.falsy(log[i].kind == "dirty" and log[i].mode == "full", label .. ": no flash from the list")
        end
        T.eq(Env.top(), fm)
        -- The same through a note opened from the list.
        open_from_koreader("Alpha")
        press_side("notes")
        Env.tap_item("Beta")
        T.eq(canvas().rotation_before, nil, label .. ": Beta has nothing to put back")
        close_note()
        T.same(turns(from), {}, label .. ": still no turn")
        T.eq(fm.misplaced, 0)
    end
    Env.check_errors()
end)

T.case("a note that fails to load from the sideways list: the list comes back sideways and still turns back", function()
    start(0, false)
    local broken = store:create(os.time() + 200)
    broken.name = "Broken"
    store:save(broken)
    sideways_note("Alpha")
    press_side("notes")
    local menu = top_list()
    -- The note's file goes while the list shows it.
    store:delete(broken.id)
    local warnings = #Env.warnings
    local from = mark()
    Env.tap_item("Broken")
    T.truthy(#Env.warnings > warnings and Env.warnings[#Env.warnings]:find("cannot open note", 1, true),
        "the load failed")
    T.eq(Canvas.current(), nil, "no note opened")
    T.eq(Env.top().text, "This note is not on the tablet any more.", "said above the new list")
    UIManager:close(Env.top())
    Env.tick()
    T.truthy(top_list() ~= menu, "a new list")
    T.eq(Screen.rotation, 1, "the new list is sideways")
    T.same(turns(from), {}, "no turn on the way")
    from = mark()
    close_list()
    check_turned_back(from, 0, "X of the new list")
    Env.check_errors()
end)

T.case("Draw > Notes over the note after a rotation picked in KOReader's menu: nothing to put back", function()
    start(0, false)
    local a = sideways_note("Alpha")
    -- A rotation picked in the menu over the note reaches every widget;
    -- the file manager turns the screen and lays itself out for it.
    local menu = Env.open_menu(a)
    UIManager:broadcastEvent(Event:new("SetRotationMode", 3))
    UIManager:close(menu)
    Env.tick()
    T.eq(Screen.rotation, 3)
    T.eq(fm.layout, 3)
    T.eq(a.rotation_before, nil, "the note keeps the picked rotation")
    local from = mark()
    draw_notes_over(a)
    top_list()
    T.eq(Screen.rotation, 3, "the list shows in the picked rotation")
    close_list()
    T.same(turns(from), {}, "no turn back")
    T.eq(fm.misplaced, 0)
    Env.check_errors()
end)

T.case("the list from KOReader with no note open: as before", function()
    for _, rotation in ipairs({ 0, 1 }) do
        local label = "KOReader at " .. rotation
        start(rotation, false)
        local from = mark()
        plugin:show_browser()
        Env.tick()
        top_list()
        T.eq(Screen.rotation, rotation, label .. ": the list in KOReader's rotation")
        close_list()
        T.same(turns(from), {}, label .. ": no turn")
        T.eq(Env.top(), fm)
    end
    -- A note opened from it turns sideways as the setting says, and its
    -- Close turns back, as before.
    start(0, true)
    plugin:show_browser()
    Env.tick()
    local from = mark()
    Env.tap_item("Beta")
    T.eq(Screen.rotation, 1, "turned as the setting says")
    T.same(turns(from), { 1 })
    from = mark()
    close_note()
    check_turned_back(from, 0, "Close")
    Env.check_errors()
end)

T.case("KOReader sideways and the note turned upright: the list is upright, X or Close turns sideways again", function()
    for _, after in ipairs({ "x", "open" }) do
        start(1, true)
        local a = open_from_koreader("Alpha")
        T.eq(Screen.rotation, 1, after .. ": the note opens sideways without a turn")
        T.eq(a.rotation_before, nil)
        press_side("rotate")
        T.eq(Screen.rotation, 0, after .. ": Turn turned it upright")
        local from = mark()
        press_side("notes")
        top_list()
        T.eq(Screen.rotation, 0, after .. ": the list is upright")
        if after == "x" then
            close_list()
            check_turned_back(from, 1, "X")
        else
            Env.tap_item("Beta")
            T.eq(Screen.rotation, 0, "Beta opens upright, as the list")
            T.same(turns(from), {}, "no turn between the list and the note")
            close_note()
            check_turned_back(from, 1, "Close")
        end
    end
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
