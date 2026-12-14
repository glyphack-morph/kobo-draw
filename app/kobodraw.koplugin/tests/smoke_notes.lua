--[[
Smoke test of the notes list (notes_browser.lua) as main.lua shows it,
over the stand-ins of tests/smoke_env.lua: select mode, select all and
none, deleting several notes after one question, the last note setting,
and that a toggle keeps the page. Only the top widget is ever pressed.
Run on its own:

  luajit tests/smoke_notes.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_notes.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local NotesBrowser = require("kobodraw.notes_browser")

local plugin = KoboDraw:new{}
local store, settings = plugin.shared.store, plugin.shared.settings
-- A selected note has a filled box in front of its name, the others an
-- empty box.
local CHECK, BOX = "\u{25A0} ", "\u{25A1} "

-- Syncs are not run: the list's request is kept for the script.
local sync_request
plugin.sync_notes = function(_, opts)
    sync_request = opts
end

-- Makes `n` notes named "Note 1" (oldest) to "Note n" (newest), after
-- deleting every note there is, and returns their ids, oldest first.
-- Whatever a failed case left on the screen is closed first, so one
-- failure does not fail the cases after it.
local function make_notes(n)
    while Env.top() do
        Env.UIManager:close(Env.top())
    end
    Env.tick()
    for _, s in ipairs(store:list()) do
        store:delete(s.id)
    end
    local ids = {}
    for i = 1, n do
        local note = store:create(os.time() + i)
        note.name = "Note " .. i
        store:save(note)
        ids[i] = note.id
    end
    return ids
end

local function ids_in_store()
    local set = {}
    for _, s in ipairs(store:list()) do
        set[s.id] = true
    end
    return set
end

local function top_menu()
    local menu = Env.top()
    assert(menu and menu.kind == "menu", "the notes list is not on top")
    return menu
end

-- The texts of the page shown.
local function texts()
    local out = {}
    for i, item in ipairs(top_menu().shown) do
        out[i] = item.text
    end
    return out
end

local function open_list()
    plugin:show_browser()
    Env.tick()
    return top_menu()
end

local function close_list()
    top_menu():onClose()
    Env.tick()
    T.eq(Env.top(), nil, "the list is closed")
end

T.case("normal mode: Delete notes only when there are notes", function()
    make_notes(0)
    open_list()
    T.same(texts(), { "+ New note", "Sync notes now" })
    close_list()
    make_notes(2)
    local menu = open_list()
    T.eq(menu.shown_title, "Notes")
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Note 2", "Note 1" })
    close_list()
    Env.check_errors()
end)

T.case("enter, toggle, select all and none, cancel", function()
    local ids = make_notes(3)
    local menu = open_list()
    Env.tap_item("Delete notes")
    T.eq(menu.shown_title, "Delete notes: 0 selected")
    T.same(texts(), { "Select all", "Delete the selected notes (0)", "Cancel",
        BOX .. "Note 3", BOX .. "Note 2", BOX .. "Note 1" })
    T.truthy(menu.shown[2].dim, "the delete line is dimmed with nothing selected")

    Env.tap_item(BOX .. "Note 2")
    T.eq(menu.shown_title, "Delete notes: 1 selected")
    T.same(texts(), { "Select all", "Delete the selected notes (1)", "Cancel",
        BOX .. "Note 3", CHECK .. "Note 2", BOX .. "Note 1" })
    T.falsy(menu.shown[2].dim, "the delete line is live")
    Env.tap_item(CHECK .. "Note 2")
    T.eq(menu.shown_title, "Delete notes: 0 selected", "a second tap takes the mark away")

    Env.tap_item("Select all")
    T.eq(menu.shown_title, "Delete notes: 3 selected")
    T.same(texts(), { "Select none", "Delete the selected notes (3)", "Cancel",
        CHECK .. "Note 3", CHECK .. "Note 2", CHECK .. "Note 1" })
    Env.tap_item("Select none")
    T.eq(menu.shown_title, "Delete notes: 0 selected")
    T.eq(menu.shown[1].text, "Select all")
    -- Selecting the last unselected note by hand turns the line to none.
    Env.tap_item("Select all")
    Env.tap_item(CHECK .. "Note 1")
    T.eq(menu.shown[1].text, "Select all")
    Env.tap_item(BOX .. "Note 1")
    T.eq(menu.shown[1].text, "Select none")

    Env.tap_item("Cancel")
    T.eq(top_menu(), menu, "the same list stays open")
    T.eq(menu.shown_title, "Notes")
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Note 3", "Note 2", "Note 1" })
    local kept = ids_in_store()
    for _, id in ipairs(ids) do
        T.truthy(kept[id], "nothing deleted by Cancel")
    end
    close_list()
    Env.check_errors()
end)

T.case("delete with nothing selected does nothing", function()
    make_notes(2)
    local menu = open_list()
    Env.tap_item("Delete notes")
    local confirms = #Env.widgets_of("confirm")
    Env.tap_item("Delete the selected notes (0)")
    T.eq(#Env.widgets_of("confirm"), confirms, "no question")
    T.eq(top_menu(), menu)
    T.eq(menu.shown_title, "Delete notes: 0 selected", "still in select mode")
    close_list()
    Env.check_errors()
end)

T.case("delete several: one question, exactly those notes go", function()
    local ids = make_notes(4)
    local menu = open_list()
    Env.tap_item("Delete notes")
    Env.tap_item(BOX .. "Note 4")
    Env.tap_item(BOX .. "Note 2")
    Env.tap_item("Delete the selected notes (2)")
    local box = Env.top()
    T.eq(box.kind, "confirm", "a question on top")
    T.eq(box.text, "Delete 2 notes from this device?\nThe hub keeps its copies.")

    -- Cancel keeps the selection and select mode.
    Env.press("Cancel")
    T.eq(top_menu(), menu)
    T.eq(menu.shown_title, "Delete notes: 2 selected")
    T.eq(#store:list(), 4, "nothing deleted")

    Env.tap_item("Delete the selected notes (2)")
    T.eq(Env.top().kind, "confirm")
    Env.press("Delete")
    T.eq(top_menu(), menu, "back in the list")
    T.eq(menu.shown_title, "Notes", "select mode left")
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Note 3", "Note 1" })
    local left = ids_in_store()
    T.falsy(left[ids[4]], "Note 4 deleted")
    T.falsy(left[ids[2]], "Note 2 deleted")
    T.truthy(left[ids[3]] and left[ids[1]], "the others kept")
    close_list()
    Env.check_errors()
end)

T.case("one selected note: singular question", function()
    make_notes(2)
    open_list()
    Env.tap_item("Delete notes")
    Env.tap_item(BOX .. "Note 1")
    Env.tap_item("Delete the selected notes (1)")
    T.eq(Env.top().text, "Delete 1 note from this device?\nThe hub keeps its copy.")
    Env.press("Cancel")
    close_list()
    Env.check_errors()
end)

T.case("deleting N notes writes the index once", function()
    make_notes(5)
    open_list()
    Env.tap_item("Delete notes")
    Env.tap_item("Select all")
    Env.tap_item("Delete the selected notes (5)")
    local save, writes = store._save_index, 0
    store._save_index = function(...)
        writes = writes + 1
        return save(...)
    end
    local lists, list = 0, store.list
    store.list = function(...)
        lists = lists + 1
        return list(...)
    end
    Env.press("Delete")
    store._save_index, store.list = nil, nil
    T.eq(writes, 1, "index writes")
    T.eq(lists, 1, "list reloads")
    T.eq(#store:list(), 0)
    T.same(texts(), { "+ New note", "Sync notes now" })
    close_list()
    Env.check_errors()
end)

T.case("a note gone from the list after a sync is dropped from the selection", function()
    local ids = make_notes(3)
    local menu = open_list()
    Env.tap_item("Sync notes now")
    T.truthy(sync_request and sync_request.on_done, "a sync was asked for")
    Env.tap_item("Delete notes")
    Env.tap_item("Select all")
    T.eq(menu.shown_title, "Delete notes: 3 selected")
    -- The note goes while the sync runs; its end reloads the list.
    store:delete(ids[2])
    sync_request.on_done()
    Env.tick()
    T.eq(menu.shown_title, "Delete notes: 2 selected", "only notes in the list count")
    T.same(texts(), { "Select none", "Delete the selected notes (2)", "Cancel",
        CHECK .. "Note 3", CHECK .. "Note 1" })
    -- A note with that id coming back is not selected unseen.
    local back = store:create(os.time() + 10)
    store:delete(back.id)
    back.id = ids[2]
    store:save(back)
    sync_request.on_done()
    Env.tick()
    T.eq(menu.shown_title, "Delete notes: 2 selected", "the returned note is not selected")
    close_list()
    Env.check_errors()
end)

T.case("last_note is cleared when its note is deleted and kept otherwise", function()
    local ids = make_notes(3)
    settings:set("last_note", ids[3])
    open_list()
    Env.tap_item("Delete notes")
    Env.tap_item(BOX .. "Note 1")
    Env.tap_item("Delete the selected notes (1)")
    Env.press("Delete")
    T.eq(settings:get("last_note"), ids[3], "kept: its note is still there")
    Env.tap_item("Delete notes")
    Env.tap_item(BOX .. "Note 3")
    Env.tap_item("Delete the selected notes (1)")
    Env.press("Delete")
    T.eq(settings:get("last_note"), nil, "cleared with its note")

    -- The single delete of the long press does the same.
    settings:set("last_note", ids[2])
    Env.hold_item("Note 2")
    T.eq(Env.top().kind, "buttons", "the actions dialog")
    Env.press("Delete")
    T.eq(Env.top().kind, "confirm")
    Env.press("Delete")
    T.eq(settings:get("last_note"), nil, "cleared by the single delete")
    T.same(texts(), { "+ New note", "Sync notes now" })
    close_list()
    Env.check_errors()
end)

T.case("toggling on page 2 keeps page 2 and lays out only that page", function()
    make_notes(12)
    local menu = open_list()
    Env.tap_item("Delete notes")
    T.eq(menu.page, 1)
    menu:onNextPage()
    T.eq(menu.page, 2)
    T.eq(menu.shown[1].text, BOX .. "Note 7", "page 2 starts after 3 lines and 5 notes")
    local layouts, lists = menu.layouts, 0
    local list = store.list
    store.list = function(...)
        lists = lists + 1
        return list(...)
    end
    Env.tap_item(BOX .. "Note 5")
    T.eq(menu.page, 2, "still on page 2")
    T.eq(menu.layouts, layouts + 1, "one layout")
    T.eq(lists, 0, "the store is not listed again")
    store.list = nil
    T.eq(menu.shown_title, "Delete notes: 1 selected")
    close_list()
    Env.check_errors()
end)

T.case("long press: actions in normal mode, nothing in select mode", function()
    make_notes(2)
    local menu = open_list()
    Env.hold_item("Note 2")
    T.eq(Env.top().kind, "buttons", "the actions dialog")
    T.eq(Env.top().title, "Note 2")
    Env.dismiss("buttons")
    T.eq(Env.top(), menu)
    Env.tap_item("Delete notes")
    Env.hold_item(BOX .. "Note 2")
    T.eq(Env.top(), menu, "no dialog in select mode")
    close_list()
    Env.check_errors()
end)

T.case("the plus icon makes no note in select mode", function()
    make_notes(1)
    local menu = open_list()
    Env.tap_item("Delete notes")
    menu:onLeftButtonTap()
    Env.tick()
    T.eq(Env.top(), menu, "the list stays")
    T.eq(#store:list(), 1, "no new note")
    close_list()
    Env.check_errors()
end)

T.case("closing in select mode and opening again starts in normal mode", function()
    local ids = make_notes(2)
    open_list()
    Env.tap_item("Delete notes")
    Env.tap_item("Select all")
    close_list()
    T.eq(#store:list(), 2, "closing deletes nothing")
    local menu = open_list()
    T.eq(menu.shown_title, "Notes")
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Note 2", "Note 1" })
    T.truthy(ids_in_store()[ids[1]])
    close_list()
    Env.check_errors()
end)

T.case("a toggle shows the new mark on the page laid out", function()
    make_notes(2)
    local menu = open_list()
    Env.tap_item("Delete notes")
    local before = menu.layouts
    Env.tap_item(BOX .. "Note 1")
    T.eq(menu.layouts, before + 1)
    -- `shown` holds what the last layout copied, not the live items.
    T.eq(menu.shown[5].text, CHECK .. "Note 1")
    Env.tap_item("Select all")
    T.same(texts(), { "Select none", "Delete the selected notes (2)", "Cancel",
        CHECK .. "Note 2", CHECK .. "Note 1" })
    close_list()
    Env.check_errors()
end)

T.case("a rotation in select mode keeps the select mode title", function()
    make_notes(2)
    local menu = open_list()
    Env.tap_item("Delete notes")
    Env.tap_item(BOX .. "Note 2")
    menu:onScreenResize()
    T.eq(menu.shown_title, "Delete notes: 1 selected")
    Env.tap_item("Cancel")
    menu:onScreenResize()
    T.eq(menu.shown_title, "Notes")
    close_list()
    Env.check_errors()
end)

T.case("every note gone while in select mode", function()
    local ids = make_notes(2)
    local menu = open_list()
    Env.tap_item("Sync notes now")
    Env.tap_item("Delete notes")
    Env.tap_item("Select all")
    store:delete(ids[1])
    store:delete(ids[2])
    sync_request.on_done()
    Env.tick()
    T.eq(menu.shown_title, "Delete notes: 0 selected")
    T.same(texts(), { "Select all", "Delete the selected notes (0)", "Cancel" })
    local confirms = #Env.widgets_of("confirm")
    Env.tap_item("Delete the selected notes (0)")
    T.eq(#Env.widgets_of("confirm"), confirms, "no question")
    Env.tap_item("Cancel")
    T.same(texts(), { "+ New note", "Sync notes now" })
    close_list()
    Env.check_errors()
end)

T.case("notes with the same name: only the tapped one goes", function()
    local ids = make_notes(3)
    for _, id in ipairs(ids) do
        local note = store:load(id)
        note.name = "Same"
        store:save(note)
    end
    local menu = open_list()
    Env.tap_item("Delete notes")
    local middle = menu.shown[5].entry
    menu:onMenuSelect(middle)
    Env.tick()
    Env.tap_item("Delete the selected notes (1)")
    Env.press("Delete")
    local left = ids_in_store()
    T.falsy(left[middle.note_id], "the tapped note deleted")
    local kept = 0
    for _, id in ipairs(ids) do
        kept = kept + (left[id] and 1 or 0)
    end
    T.eq(kept, 2, "the other two kept")
    close_list()
    Env.check_errors()
end)

T.case("a selected note gone while the question is open is not deleted twice", function()
    local ids = make_notes(3)
    local menu = open_list()
    Env.tap_item("Sync notes now")
    Env.tap_item("Delete notes")
    Env.tap_item("Select all")
    Env.tap_item("Delete the selected notes (3)")
    T.eq(Env.top().kind, "confirm")
    store:delete(ids[2])
    local extra = store:create(os.time() + 50)
    sync_request.on_done()
    Env.tick()
    T.eq(Env.top().kind, "confirm", "the question stays on top")
    Env.press("Delete")
    T.eq(menu.shown_title, "Notes")
    T.same(T.keys(ids_in_store()), { extra.id }, "only the note that came later is left")
    close_list()
    Env.check_errors()
end)

T.case("show() opens in normal mode", function()
    make_notes(1)
    local b = NotesBrowser.new{ store = store, settings = settings,
        on_open = function() end, on_new = function() end, on_sync = function() end }
    b:enter_select()
    b:show()
    Env.tick()
    T.eq(top_menu().shown_title, "Notes")
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Note 1" })
    close_list()
    Env.check_errors()
end)

T.case("Draw > Notes over an open note closes it first; deleting it there sticks", function()
    local ids = make_notes(3)
    settings:set("last_note", nil)
    plugin:open_note(ids[3])
    Env.tick()
    local c = Canvas.current()
    T.eq(Env.top(), c, "the note is open")
    Env.advance(1)
    Env.stroke({ 300, 400, 320, 420, 340, 430 })
    local notes_item
    for _, item in ipairs(plugin:draw_menu()) do
        if item.text == "Notes" then
            notes_item = item
        end
    end
    -- The side bar's Menu button opens KOReader's top menu over the note;
    -- a tap on an item closes that menu and runs the item.
    Env.close_menu(Env.open_menu(c))
    local dialogs = #Env.widgets_of("buttons")
    notes_item.callback()
    Env.tick()
    local menu = top_menu()
    T.eq(Canvas.current(), nil, "the canvas is closed")
    T.falsy(Env.shown(c), "and gone from the screen")
    T.eq(#Env.widgets_of("buttons"), dialogs, "no Draw dialog, as after Close")
    T.eq(#store:load(ids[3]).elements, 1, "the stroke was saved on the way out")
    T.eq(settings:get("last_note"), ids[3], "closing remembered the note")

    Env.tap_item("Delete notes")
    Env.tap_item("Select all")
    Env.tap_item("Delete the selected notes (3)")
    Env.press("Delete")
    T.eq(#store:list(), 0, "every note deleted")
    T.eq(settings:get("last_note"), nil, "last note forgotten")
    Env.advance(10)
    T.eq(#store:list(), 0, "nothing written back after the autosave delay")
    T.eq(settings:get("last_note"), nil)
    T.eq(top_menu(), menu)
    close_list()
    Env.check_errors()
end)

T.case("a note that cannot be read says so when opened, renamed or exported", function()
    local ids = make_notes(2)
    settings:set("export_dir", Env.data_dir .. "/export")
    local menu = open_list()
    -- The file breaks after the list was made.
    local f = assert(io.open(store:path(ids[1]), "wb"))
    f:write("{ broken")
    f:close()
    local UNREADABLE = "This note could not be read."
    for _, action in ipairs({ "Rename", "Export" }) do
        Env.hold_item("Note 1")
        Env.press(action)
        T.eq(Env.top().text, UNREADABLE, action)
        Env.UIManager:close(Env.top())
        Env.tick()
        T.eq(top_menu(), menu)
    end
    Env.tap_item("Note 1")
    T.eq(Canvas.current(), nil, "no note opened")
    T.eq(Env.top().text, UNREADABLE)
    Env.UIManager:close(Env.top())
    Env.tick()
    top_menu()
    -- Open last note on it says the same.
    settings:set("last_note", ids[1])
    close_list()
    plugin:open_last()
    Env.tick()
    T.eq(Canvas.current(), nil)
    T.eq(Env.top().text, UNREADABLE)
    Env.UIManager:close(Env.top())
    Env.tick()
    close_list()
    settings:set("export_dir", nil)
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
