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

local plugin = KoboDraw:new{}
local store, settings = plugin.shared.store, plugin.shared.settings
local CHECK, BOX = "\u{2713} ", "\u{25A2} "

-- Syncs are not run: the list's request is kept for the script.
local sync_request
plugin.sync_notes = function(_, opts)
    sync_request = opts
end

-- Makes `n` notes named "Note 1" (oldest) to "Note n" (newest), after
-- deleting every note there is, and returns their ids, oldest first.
local function make_notes(n)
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
    T.eq(menu.title, "Notes")
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Note 2", "Note 1" })
    close_list()
    Env.check_errors()
end)

T.case("enter, toggle, select all and none, cancel", function()
    local ids = make_notes(3)
    local menu = open_list()
    Env.tap_item("Delete notes")
    T.eq(menu.title, "Delete notes: 0 selected")
    T.same(texts(), { "Select all", "Delete the selected notes (0)", "Cancel",
        BOX .. "Note 3", BOX .. "Note 2", BOX .. "Note 1" })
    T.truthy(menu.shown[2].dim, "the delete line is dimmed with nothing selected")

    Env.tap_item(BOX .. "Note 2")
    T.eq(menu.title, "Delete notes: 1 selected")
    T.same(texts(), { "Select all", "Delete the selected notes (1)", "Cancel",
        BOX .. "Note 3", CHECK .. "Note 2", BOX .. "Note 1" })
    T.falsy(menu.shown[2].dim, "the delete line is live")
    Env.tap_item(CHECK .. "Note 2")
    T.eq(menu.title, "Delete notes: 0 selected", "a second tap takes the mark away")

    Env.tap_item("Select all")
    T.eq(menu.title, "Delete notes: 3 selected")
    T.same(texts(), { "Select none", "Delete the selected notes (3)", "Cancel",
        CHECK .. "Note 3", CHECK .. "Note 2", CHECK .. "Note 1" })
    Env.tap_item("Select none")
    T.eq(menu.title, "Delete notes: 0 selected")
    T.eq(menu.shown[1].text, "Select all")
    -- Selecting the last unselected note by hand turns the line to none.
    Env.tap_item("Select all")
    Env.tap_item(CHECK .. "Note 1")
    T.eq(menu.shown[1].text, "Select all")
    Env.tap_item(BOX .. "Note 1")
    T.eq(menu.shown[1].text, "Select none")

    Env.tap_item("Cancel")
    T.eq(top_menu(), menu, "the same list stays open")
    T.eq(menu.title, "Notes")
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
    T.eq(menu.title, "Delete notes: 0 selected", "still in select mode")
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
    T.eq(menu.title, "Delete notes: 2 selected")
    T.eq(#store:list(), 4, "nothing deleted")

    Env.tap_item("Delete the selected notes (2)")
    T.eq(Env.top().kind, "confirm")
    Env.press("Delete")
    T.eq(top_menu(), menu, "back in the list")
    T.eq(menu.title, "Notes", "select mode left")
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
    T.eq(menu.title, "Delete notes: 3 selected")
    -- The note goes while the sync runs; its end reloads the list.
    store:delete(ids[2])
    sync_request.on_done()
    Env.tick()
    T.eq(menu.title, "Delete notes: 2 selected", "only notes in the list count")
    T.same(texts(), { "Select none", "Delete the selected notes (2)", "Cancel",
        CHECK .. "Note 3", CHECK .. "Note 1" })
    -- A note with that id coming back is not selected unseen.
    local back = store:create(os.time() + 10)
    store:delete(back.id)
    back.id = ids[2]
    store:save(back)
    sync_request.on_done()
    Env.tick()
    T.eq(menu.title, "Delete notes: 2 selected", "the returned note is not selected")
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
    T.eq(menu.title, "Delete notes: 1 selected")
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
    T.eq(menu.title, "Notes")
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Note 2", "Note 1" })
    T.truthy(ids_in_store()[ids[1]])
    close_list()
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
