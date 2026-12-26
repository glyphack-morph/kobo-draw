--[[
Smoke test of the notes list (notes_browser.lua) as main.lua shows it,
over the stand-ins of tests/smoke_env.lua: select mode, select all and
none, deleting several notes after one question, the last note setting,
that a toggle keeps the page, and Recently deleted (deleted_browser.lua). Only the top widget is ever pressed.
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
-- deleting every note there is for good (also those that cannot be read
-- and those in Recently deleted), and returns their ids, oldest first.
-- Whatever a failed case left on the screen is closed first, so one
-- failure does not fail the cases after it.
local function make_notes(n)
    while Env.top() do
        Env.UIManager:close(Env.top())
    end
    Env.tick()
    local notes, broken = store:list()
    for _, list in ipairs({ notes, broken }) do
        for _, s in ipairs(list) do
            store:delete(s.id)
        end
    end
    store.deleted:delete()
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
    T.eq(box.text, "Delete 2 notes from this device?\n"
        .. "The notes go to Recently deleted, where you can restore them for 30 days. The Mac keeps its copies.")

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
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Recently deleted (2)", "Note 3", "Note 1" })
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
    T.eq(Env.top().text, "Delete 1 note from this device?\n"
        .. "The note goes to Recently deleted, where you can restore it for 30 days. The Mac keeps its copy.")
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
    T.same(texts(), { "+ New note", "Sync notes now", "Recently deleted (5)" })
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
    T.same(texts(), { "+ New note", "Sync notes now", "Recently deleted (3)" })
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

-- Writes `data` over the file of note `id`, as a damaged card or a cut
-- copy would leave it.
local function break_note(id, data)
    local f = assert(io.open(store:path(id), "wb"))
    f:write(data or "{ broken")
    f:close()
end

local function file_of(id)
    local f = io.open(store:path(id), "rb")
    if not f then
        return nil
    end
    local data = f:read("*a")
    f:close()
    return data
end

-- The line of the page shown whose text is `text`, or nil.
local function line(text)
    for _, item in ipairs(top_menu().shown) do
        if item.text == text then
            return item
        end
    end
    return nil
end

T.case("a note that cannot be read stays in the list, marked, and says what is wrong", function()
    local ids = make_notes(3)
    break_note(ids[2])
    local menu = open_list()
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Note 2", "Note 3", "Note 1" },
        "listed first, under the name it had")
    local item = line("Note 2").entry
    T.eq(item.mandatory, "cannot be read", "marked where the date goes")
    -- A tap says why and where the file is, and opens nothing.
    Env.tap_item("Note 2")
    T.eq(Canvas.current(), nil, "no note opened")
    local box = Env.top()
    T.eq(box.kind, "confirm", "a question on top")
    T.truthy(box.text:find("cannot be read: the file is cut short or damaged", 1, true), box.text)
    T.truthy(box.text:find(store:path(ids[2]), 1, true), "names the file")
    T.truthy(box.text:find("stays on the tablet as it is", 1, true))
    T.eq(box.ok_text, "Delete")
    T.eq(box.cancel_text, "Close")
    Env.press_top("Close")
    T.eq(top_menu(), menu)
    -- A long press says the same; the other actions are not offered.
    Env.hold_item("Note 2")
    T.eq(Env.top().kind, "confirm")
    T.truthy(Env.top().text:find("cannot be read", 1, true))
    Env.press_top("Close")
    T.eq(file_of(ids[2]), "{ broken", "the file is left as it was")
    -- Select mode leaves it alone: it shows, dimmed, and is never selected.
    Env.tap_item("Delete notes")
    T.same(texts(), { "Select all", "Delete the selected notes (0)", "Cancel",
        "Note 2", BOX .. "Note 3", BOX .. "Note 1" })
    T.truthy(line("Note 2").dim, "dimmed")
    Env.tap_item("Select all")
    T.eq(menu.shown_title, "Delete notes: 2 selected")
    Env.tap_item("Delete the selected notes (2)")
    Env.press_top("Delete")
    T.eq(file_of(ids[2]), "{ broken", "deleting the selected notes leaves it")
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Recently deleted (2)", "Note 2" })
    close_list()
    Env.check_errors()
end)

T.case("a note that cannot be read is deleted only after two questions", function()
    local ids = make_notes(2)
    break_note(ids[1], "")
    settings:set("last_note", ids[1])
    open_list()
    Env.tap_item("Note 1")
    T.truthy(Env.top().text:find("the file is empty", 1, true), Env.top().text)
    Env.press_top("Delete")
    local box = Env.top()
    T.eq(box.kind, "confirm", "a second question")
    T.truthy(box.text:find("Note 1", 1, true))
    Env.press_top("Cancel")
    T.eq(file_of(ids[1]), "", "kept after Cancel")
    Env.tap_item("Note 1")
    Env.press_top("Delete")
    Env.press_top("Delete")
    T.eq(file_of(ids[1]), nil, "deleted")
    T.eq(settings:get("last_note"), nil, "and forgotten as the last note")
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Recently deleted (1)", "Note 2" })
    -- It keeps the name it had, and comes back as it was.
    Env.tap_item("Recently deleted (1)")
    T.same(texts(), { "Delete all for good", "Note 1" })
    Env.tap_item("Note 1")
    Env.press_top("Restore")
    T.eq(file_of(ids[1]), "", "restored as it was")
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Note 1", "Note 2" })
    close_list()
    Env.check_errors()
end)

T.case("a note mended with a file of the same size is read again", function()
    local ids = make_notes(1)
    local good = file_of(ids[1])
    -- Broken with the same size, then the good copy put back (as over
    -- USB): only the modification time tells them apart.
    break_note(ids[1], "{" .. string.rep(" ", #good - 1))
    os.execute('touch -d @1700000000 "' .. store:path(ids[1]) .. '"')
    open_list()
    T.eq(line("Note 1").entry.mandatory, "cannot be read")
    close_list()
    break_note(ids[1], good)
    os.execute('touch -d @1700000100 "' .. store:path(ids[1]) .. '"')
    open_list()
    T.truthy(line("Note 1"), "listed")
    T.truthy(line("Note 1").entry.mandatory ~= "cannot be read", "readable again")
    close_list()
    Env.check_errors()
end)

T.case("a note saved by a newer Draw says to update", function()
    local ids = make_notes(1)
    break_note(ids[1], '{"type":"excalidraw","elements":[],"kobodraw":{"id":"' .. ids[1] .. '","format":99}}')
    open_list()
    Env.tap_item("Note 1")
    T.truthy(Env.top().text:find("saved by a newer version of Draw", 1, true), Env.top().text)
    Env.press_top("Close")
    close_list()
    Env.check_errors()
end)

T.case("a note that breaks while the list shows it: open, rename, export, share and send say so and change nothing", function()
    local ids = make_notes(2)
    settings:set("export_dir", Env.data_dir .. "/export")
    local shares = 0
    local share = plugin.share
    plugin.share = function() shares = shares + 1 end
    for _, action in ipairs({ "Rename", "Export", "Share by email", "Send to Mac" }) do
        local menu = open_list()
        -- The file breaks after the list was made.
        break_note(ids[1])
        sync_request = nil
        Env.hold_item("Note 1")
        Env.press(action)
        local text = Env.top().text
        T.truthy(text and text:find("cannot be read", 1, true), action .. ": " .. tostring(text))
        Env.UIManager:close(Env.top())
        Env.tick()
        T.eq(top_menu(), menu, action .. ": the same list")
        T.eq(line("Note 1").entry.mandatory, "cannot be read", action .. ": now marked")
        T.eq(file_of(ids[1]), "{ broken", action .. ": the file is left as it was")
        T.eq(sync_request, nil, action .. ": nothing sent")
        close_list()
        -- Readable again for the next action.
        local note = assert(store:create(os.time() + 100))
        store:delete(note.id)
        note.id, note.name = ids[1], "Note 1"
        assert(store:save(note))
    end
    T.eq(shares, 0, "nothing shared")
    open_list()
    break_note(ids[1])
    Env.tap_item("Note 1")
    T.eq(Canvas.current(), nil, "no note opened")
    T.truthy(Env.top().text:find("cannot be read", 1, true))
    Env.UIManager:close(Env.top())
    Env.tick()
    T.eq(line("Note 1").entry.mandatory, "cannot be read")
    -- Open last note on it says the same over the list, where it shows.
    settings:set("last_note", ids[1])
    close_list()
    plugin:open_last()
    Env.tick()
    T.eq(Canvas.current(), nil)
    T.truthy(Env.top().text:find("cannot be read", 1, true))
    Env.UIManager:close(Env.top())
    Env.tick()
    T.eq(line("Note 1").entry.mandatory, "cannot be read", "the list under it shows it marked")
    close_list()
    T.eq(file_of(ids[1]), "{ broken")
    plugin.share = share
    settings:set("export_dir", nil)
    Env.check_errors()
end)

T.case("Export: two notes whose names give one file name get a file each", function()
    local ids = make_notes(2)
    local out = Env.data_dir .. "/export-names"
    settings:set("export_dir", out)
    -- Both names become Plan_ in a file name.
    for i, name in ipairs({ "Plan?", "Plan*" }) do
        local note = assert(store:load(ids[i]))
        note.name = name
        assert(store:save(note))
    end
    local paths = {}
    for i, name in ipairs({ "Plan?", "Plan*", "Plan?" }) do
        open_list()
        Env.hold_item(name)
        Env.press("Export")
        local text = Env.top().text
        paths[i] = text:match("Exported to\n(.*)$")
        T.truthy(paths[i], tostring(text))
        Env.UIManager:close(Env.top())
        Env.tick()
        close_list()
    end
    T.eq(paths[1], out .. "/Plan_.excalidraw")
    T.eq(paths[2], out .. "/Plan_ (2).excalidraw", "the second note does not write over the first")
    T.eq(paths[3], paths[1], "a note writes over its own export again")
    local codec = require("kobodraw.jsoncodec")
    for i = 1, 2 do
        local f = assert(io.open(paths[i], "rb"))
        T.eq(codec.decode(f:read("*a")).kobodraw.id, ids[i])
        f:close()
    end
    os.execute('rm -rf "' .. out .. '"')
    settings:set("export_dir", nil)
    Env.check_errors()
end)

T.case("Rename: a failed save says so and keeps the old name; ink stored meanwhile stays", function()
    local ids = make_notes(1)
    local menu = open_list()
    Env.hold_item("Note 1")
    Env.press_top("Rename")
    local dialog = Env.top()
    T.eq(dialog.kind, "input")
    dialog.typed = "Renamed"
    store.save = function() return nil, "No space left on device" end
    local ok, err = pcall(Env.press_top, "Rename")
    store.save = nil
    assert(ok, err)
    T.eq(Env.top().text, "The note could not be renamed: No space left on device\nIt keeps its old name.")
    Env.UIManager:close(Env.top())
    Env.tick()
    T.eq(top_menu(), menu)
    T.truthy(line("Note 1"), "listed under its old name")
    T.eq(store:load(ids[1]).name, "Note 1")
    -- A sync stores ink while the dialog is open: the rename keeps it.
    Env.hold_item("Note 1")
    Env.press_top("Rename")
    Env.top().typed = "Renamed"
    local note = store:load(ids[1])
    local count = #note.elements
    note:put_remote({ id = "from-mac", type = "freedraw", x = 10, y = 10, points = { { 0, 0 }, { 20, 20 } }, updated = os.time() * 1000 })
    assert(#note.elements == count + 1, "a stroke added")
    assert(store:save(note))
    Env.press_top("Rename")
    local after = store:load(ids[1])
    T.eq(after.name, "Renamed")
    T.eq(#after.elements, count + 1, "the ink stored meanwhile stays")
    T.truthy(line("Renamed"))
    close_list()
    Env.check_errors()
end)

T.case("Send to Mac, Rename and Delete on page 2 stay on page 2", function()
    make_notes(12)
    local menu = open_list()
    menu:onNextPage()
    T.eq(menu.page, 2)
    -- Send to Mac: the list is built again when the sending ends.
    Env.hold_item("Note 3")
    Env.press_top("Send to Mac")
    T.truthy(sync_request and sync_request.on_done, "a sending asked")
    sync_request.on_done()
    Env.tick()
    T.eq(top_menu(), menu)
    T.eq(menu.page, 2, "still on page 2 after Send to Mac")
    -- Rename.
    Env.hold_item("Note 3")
    Env.press_top("Rename")
    Env.top().typed = "Note 3 renamed"
    Env.press_top("Rename")
    T.eq(top_menu(), menu)
    T.eq(menu.page, 2, "still on page 2 after Rename")
    local renamed
    for _, item in ipairs(menu.item_table) do
        renamed = renamed or item.text == "Note 3 renamed"
    end
    T.truthy(renamed, "listed under the new name")
    -- Delete.
    Env.hold_item("Note 2")
    Env.press_top("Delete")
    Env.press_top("Delete")
    T.eq(top_menu(), menu)
    T.eq(menu.page, 2, "still on page 2 after Delete")
    T.eq(line("Note 2"), nil)
    close_list()
    Env.check_errors()
end)

T.case("a note opened by a gesture over the Draw window: one Draw window after Close", function()
    local ids = make_notes(2)
    settings:set("last_note", ids[1])
    local function draw_windows()
        local n = 0
        for _, entry in ipairs(Env.UIManager._window_stack) do
            if entry.widget.title == "Draw" then
                n = n + 1
            end
        end
        return n
    end
    plugin:open_note(ids[2])
    Env.tick()
    Canvas.current():on_button("close")
    Env.tick()
    local home = Env.top()
    T.eq(home.title, "Draw", "the Draw window after Close")
    -- A gesture opens the last note while the Draw window shows.
    plugin:onKoboDrawOpen()
    Env.tick()
    local c = Canvas.current()
    T.truthy(c, "the note opened")
    T.falsy(Env.shown(home), "the Draw window went when the note opened")
    c:on_button("close")
    Env.tick()
    T.eq(draw_windows(), 1, "one Draw window")
    -- However it comes to be shown twice, one stays.
    plugin:show_home()
    T.eq(draw_windows(), 1, "still one")
    Env.press_top("Close")
    T.eq(Env.top(), nil)
    settings:set("last_note", nil)
    Env.check_errors()
end)

T.case("page notes get no line of their own, their book one, and are never the last note alone", function()
    local ids = make_notes(1)
    local book = { title = "Mechanics", authors = {}, file = "/b/m.pdf", id = "md5-m" }
    local page = assert(store:new_page(os.time() + 5, book, { n = 41, w = 600, h = 800 }))
    assert(store:save(page))
    local broken = assert(store:new_page(os.time() + 6, book, { n = 42, w = 600, h = 800 }))
    assert(store:save(broken))
    store:list()
    local f = assert(io.open(store:path(broken.id), "wb"))
    f:write("{ cut")
    f:close()
    open_list()
    -- The book has no note of its own: a line stands in for it, named
    -- after the title, the one that cannot be read included in it.
    T.same(texts(), { "+ New note", "Sync notes now", "Delete notes", "Mechanics", "Note 1" })
    close_list()
    local notes = store:list()
    T.eq(#notes, 2, "the store still lists it, so it syncs")
    settings:set("last_note", ids[1])
    plugin:open_note(page.id)
    Env.tick()
    T.eq(settings:get("last_note"), ids[1], "opening a page note keeps the last note")
    Canvas.current():on_button("close")
    Env.tick()
    T.eq(settings:get("last_note"), ids[1], "closing it too")
    while Env.top() do
        Env.UIManager:close(Env.top())
    end
    Env.tick()
    settings:set("last_note", nil)
    Env.check_errors()
end)

T.case("Recently deleted: restore one, delete one for good, delete all, one line for a book", function()
    local ids = make_notes(3)
    local book = { title = "Mechanics", authors = {}, file = "/b/m.pdf", id = "md5-m" }
    for n = 1, 2 do
        local page = assert(store:new_page(os.time() + 5 + n, book, { n = n, w = 600, h = 800 }))
        page:put_remote({ id = "r", type = "rectangle", x = 1, y = 1, width = 9, height = 9, updated = 5 })
        assert(store:save(page))
    end
    local list = open_list()
    Env.tap_item("Delete notes")
    Env.tap_item("Select all")
    Env.tap_item("Delete the selected notes (4)")
    T.truthy(Env.top().text:find("With them go the notes of 2 pages of their books", 1, true), Env.top().text)
    Env.press_top("Delete")
    T.same(texts(), { "+ New note", "Sync notes now", "Recently deleted (4)" })

    Env.tap_item("Recently deleted (4)")
    local menu = top_menu()
    T.eq(menu.title, "Recently deleted")
    local lines = {}
    for _, item in ipairs(menu.item_table) do
        lines[item.text] = item.mandatory or ""
    end
    T.same(lines, { ["Delete all for good"] = "", ["Note 1"] = "30 days left", ["Note 2"] = "30 days left",
        ["Note 3"] = "30 days left", ["Mechanics, the notes of 2 pages"] = "30 days left" })
    -- Restore.
    Env.tap_item("Note 2")
    T.eq(Env.top().kind, "buttons")
    Env.press_top("Restore")
    T.eq(top_menu(), menu, "the list stays")
    T.eq(line("Note 2"), nil)
    T.eq(#store:load(ids[2]).elements, 0)
    Env.tap_item("Mechanics, the notes of 2 pages")
    Env.press_top("Restore")
    T.eq(select(2, store:book_page_ids(book)), 2, "both pages")
    -- One for good, after a question.
    Env.tap_item("Note 1")
    Env.press_top("Delete for good")
    T.eq(Env.top().text, "Delete \"Note 1\" for good?\nNothing on this device brings it back. Copies on the Mac stay as they are.")
    Env.press_top("Cancel")
    T.truthy(line("Note 1"), "kept after Cancel")
    Env.tap_item("Note 1")
    Env.press_top("Delete for good")
    Env.press_top("Delete")
    T.same(texts(), { "Delete all for good", "Note 3" })
    T.falsy(store:exists(ids[1]) or store.deleted.trash:exists(ids[1]))
    -- A restore that fails says so and keeps the note.
    store.deleted.trash.save = function() return false, "disk full" end
    Env.tap_item("Note 3")
    Env.press_top("Restore")
    store.deleted.trash.save = nil
    T.eq(Env.top().text, "That did not work: disk full\nWhat is left is still in Recently deleted.")
    Env.UIManager:close(Env.top())
    Env.tick()
    T.truthy(line("Note 3"))
    -- The rest; the empty list closes and the notes list shows what is there.
    Env.tap_item("Delete all for good")
    Env.press_top("Delete")
    T.eq(top_menu(), list, "back in the notes list")
    local after = texts()
    T.eq(#after, 5, "no line for Recently deleted")
    T.truthy(line("Note 2") and line("Mechanics"))
    close_list()
    Env.check_errors()
end)

T.case("closing Recently deleted shows the notes list brought up to date, and it opens without what is too old", function()
    make_notes(2)
    local list = open_list()
    Env.hold_item("Note 1")
    Env.press_top("Delete")
    Env.press_top("Delete")
    Env.tap_item("Recently deleted (1)")
    -- One more goes meanwhile.
    store.deleted:put({ store:list()[1].id })
    top_menu():onClose()
    Env.tick()
    T.eq(top_menu(), list)
    T.same(texts(), { "+ New note", "Sync notes now", "Recently deleted (2)" })
    close_list()
    -- Opened a month later, the list lets them go for good. The notes made
    -- here are a second or two ahead of the clock, so their days start when
    -- the list opens a day later.
    local clock = store.clock
    for _, step in ipairs({ { 1, "Recently deleted (2)" }, { 32, "Sync notes now" } }) do
        store.clock = function() return clock() + step[1] * 24 * 3600 * 1000 end
        open_list()
        T.eq(texts()[#texts()], step[2])
        close_list()
    end
    store.clock = clock
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
