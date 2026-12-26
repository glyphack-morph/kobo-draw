--[[
Smoke test of the side bar: the Mouse and Mac buttons that show only
while connected, the Delete button that deletes the open note and shows
the notes list, the Rename button that renames it (the file, the notes
list and the email subject follow; an empty name, the same name and a
failed save; none on the card screen), finger taps on the page while Lock is on, and pen taps
outside the selection frame with every tool. Loads the real main.lua and
canvas over the stand-ins of tests/smoke_env.lua. Run on its own:

  luajit tests/smoke_sidebar.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_sidebar.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Cards = require("kobodraw.cards")

-- A book open in a fake reader, for the card screen.
local book_file = Env.data_dir .. "/A Book.pdf"
io.open(book_file, "wb"):close()
local reader = Env.new_reader{ file = book_file, page = 12 }
Env.ReaderUI.instance = reader
local plugin = KoboDraw:new{ ui = reader }
local shared = plugin.shared

local function canvas()
    return Canvas.current()
end

local differing = Env.differing
local full_render = Env.full_render

-- The canvas buffer equals a full render, and the screen shows it.
local function clean(c, label)
    Env.advance(1)
    Env.UIManager:repaint_dirty()
    T.eq(differing(full_render(c), c.canvas_bb, 0, 0, c.sw, c.sh), 0, label .. ": canvas buffer")
    T.eq(differing(Env.Screen.bb, c.canvas_bb, 0, 0, c.sw, c.sh), 0, label .. ": screen")
end

local function tap(c, x, y)
    Env.advance(0.5)
    c:onTouch()
    c:onTap(nil, { pos = { x = x, y = y } })
    Env.tick()
end

local function pen_tap(x, y)
    Env.advance(1)
    Env.pen_down(x, y)
    Env.pen_up(x, y)
    Env.advance(1)
end

-- Taps the side bar cell of a button with a finger.
local function tap_side(c, id)
    local r = c.toolbar:side_cell_rect(id)
    assert(r, "no side bar cell " .. id)
    tap(c, 30, r[2] + r[4] / 2)
end

local function side_ids(c)
    local ids = {}
    for i, cell in ipairs(c.toolbar.side_cells) do ids[i] = cell.def.id end
    return "," .. table.concat(ids, ",") .. ","
end

-- Records the rects refresh_chrome is asked to refresh while fn runs.
local function chrome_refreshes(c, fn)
    local rects = {}
    local real = c.refresh_chrome
    c.refresh_chrome = function(self, x, y, w, h)
        rects[#rects + 1] = { x, y, w, h }
        return real(self, x, y, w, h)
    end
    fn()
    c.refresh_chrome = nil
    return rects
end

local READY = { state = "ready", queued = 0 }
local OFFLINE = { state = "offline", queued = 0 }

T.case("Mouse and Mac show only while connected, and the open side bar is laid out again", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    Env.stroke({ 150, 300, 200, 320, 260, 330 })
    c:on_button("side")
    T.falsy(c.toolbar:side_cell_rect("mouse") or c.toolbar:side_cell_rect("screenshot"), side_ids(c))
    clean(c, "offline")
    local rects = chrome_refreshes(c, function() c:on_sync_status(READY) end)
    T.truthy(c.toolbar:side_cell_rect("mouse"), side_ids(c))
    T.truthy(c.toolbar:side_cell_rect("screenshot"), side_ids(c))
    T.truthy(#rects > 0 and rects[#rects][3] == c:drawable_left() and rects[#rects][4] == c.sh,
        "the whole side strip is refreshed")
    clean(c, "connected")
    -- Only the count of waiting messages changed: only the sync cell.
    rects = chrome_refreshes(c, function() c:on_sync_status({ state = "ready", queued = 3 }) end)
    T.eq(#rects, 1)
    T.same(rects[1], c.toolbar:side_cell_rect("sync"))
    clean(c, "count")
    c:on_sync_status(READY)
    -- Mouse mode on, then the connection drops: Mouse stays so it can be
    -- switched off, Mac goes.
    tap_side(c, "mouse")
    T.truthy(c.state.mouse)
    c:on_sync_status(OFFLINE)
    T.truthy(c.toolbar:side_cell_rect("mouse"), side_ids(c))
    T.falsy(c.toolbar:side_cell_rect("screenshot"), side_ids(c))
    clean(c, "offline with mouse mode on")
    tap_side(c, "mouse")
    T.falsy(c.state.mouse)
    T.falsy(c.toolbar:side_cell_rect("mouse"), side_ids(c))
    clean(c, "mouse mode switched off while offline")
    Env.check_errors()
end)

T.case("a connection made while the pen is down lays the side bar out at pen up", function()
    local c = canvas()
    Env.advance(1)
    Env.pen_down(300, 500)
    Env.pen_move(320, 510)
    c:on_sync_status(READY)
    T.falsy(c.toolbar:side_cell_rect("screenshot"), "not while the pen is down")
    Env.pen_move(340, 520)
    Env.pen_up(340, 520)
    T.truthy(c.toolbar:side_cell_rect("screenshot"), side_ids(c))
    clean(c, "after pen up")
    -- A status change with the side bar closed repaints nothing of it.
    c:on_button("side")
    c:on_sync_status(OFFLINE)
    c:on_button("side")
    T.falsy(c.toolbar:side_cell_rect("screenshot"), side_ids(c))
    clean(c, "reopened")
    Env.check_errors()
end)

T.case("Delete sits between Clear and Close; Cancel keeps the note", function()
    local c = canvas()
    T.truthy(side_ids(c):find(",clear,delete_note,close,$"), side_ids(c))
    local id = c.note.id
    tap_side(c, "delete_note")
    local box = Env.top()
    T.eq(box.kind, "confirm", "a confirmation is on top of the note")
    T.truthy(box.text:find("The note goes to Recently deleted", 1, true), box.text)
    Env.press("Cancel")
    T.truthy(canvas() == c and c.active, "the note is still open")
    T.truthy(shared.store:exists(id))
    Env.check_errors()
end)

T.case("Delete deletes the open note, saved first, and shows the notes list", function()
    local c = canvas()
    local id = c.note.id
    Env.stroke({ 150, 500, 200, 520, 260, 530 })
    T.truthy(c.autosaver.dirty, "a change waits to be saved")
    T.eq(shared.settings:get("last_note"), id)
    local real = shared.store.save
    shared.store.save = function() return false, "disk full" end
    tap_side(c, "delete_note")
    Env.press("Delete")
    shared.store.save = real
    T.truthy(canvas() == c and c.active and shared.store:exists(id), "with ink that cannot be saved it stays")
    Env.dismiss("info")
    tap_side(c, "delete_note")
    Env.press("Delete")
    T.falsy(canvas(), "the note closed")
    T.falsy(c.active)
    T.falsy(shared.store:exists(id), "the note file is gone")
    T.eq(#shared.store.deleted.trash:load(id).elements, #c.note.elements, "Recently deleted has the last stroke")
    T.eq(shared.settings:get("last_note"), nil, "it is no longer the last note")
    T.eq(Env.top().kind, "menu")
    T.eq(Env.top().title, "Notes")
    for _, item in ipairs(Env.top().item_table) do
        T.truthy(item.note_id ~= id, "the list does not show the deleted note")
    end
    T.falsy(shared.sync.on_status, "the sync client was let go of")
    Env.advance(30)
    T.falsy(shared.store:exists(id), "nothing saved it again")
    Env.check_errors()
    Env.UIManager:close(Env.top())
end)

T.case("Delete in write in box mode: nothing writes the note back", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local id = c.note.id
    c:on_button("rectangle")
    Env.stroke({ 200, 300, 300, 380, 350, 420 })
    c:on_button("pen")
    local box = c.note.elements[#c.note.elements]
    c:enter_write_mode(box.id)
    Env.tick()
    T.truthy(c.writing)
    -- Ink past the outline: leaving the mode grows the box, a change.
    Env.stroke({ 60, 500, 300, 700, 590, 790 })
    Env.advance(5)
    T.falsy(c.autosaver.dirty, "saved before the delete")
    c:on_button("side")
    tap_side(c, "delete_note")
    Env.press("Delete")
    T.falsy(canvas(), "the note closed")
    T.falsy(shared.store:exists(id))
    Env.advance(30)
    T.falsy(shared.store:exists(id), "nothing saved it again")
    Env.check_errors()
    Env.UIManager:close(Env.top())
end)

T.case("no Delete without a notes list to go to", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    c.on_notes = nil
    c:on_button("side")
    T.falsy(c.toolbar:side_cell_rect("delete_note"), side_ids(c))
    c:confirm_delete_note()
    T.falsy(Env.top().kind == "confirm")
    clean(c, "without a notes list")
    c:on_button("side")
    Env.check_errors()
end)

-- Taps Rename on the side bar (opened first when closed) and returns the
-- dialog, which must be on top.
local function open_rename(c)
    if not c.state.side_open then
        c:on_button("side")
    end
    tap_side(c, "rename_note")
    local dialog = Env.top()
    T.eq(dialog and dialog.kind, "input", "the rename dialog is on top of the note")
    return dialog
end

-- The notes list's line of a note id, opened with the Notes button; the
-- list is closed again and the note opened, which is returned.
local function listed_name(c, id)
    local name
    tap_side(c, "notes")
    T.eq(Env.top().title, "Notes")
    for _, item in ipairs(Env.top().item_table) do
        if item.note_id == id then name = item.text end
    end
    Env.UIManager:close(Env.top())
    plugin:open_note(id)
    Env.tick()
    return name, canvas()
end

T.case("Rename sits next to Notes and renames the open note: file, notes list and email follow", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local id, old = c.note.id, c.note.name
    c:on_button("side")
    T.truthy(side_ids(c):find(",notes,rename_note,share,", 1, true), side_ids(c))
    Env.stroke({ 150, 300, 200, 320, 260, 330 })
    T.truthy(c.autosaver.dirty, "a stroke waits to be saved")
    local dialog = open_rename(c)
    T.eq(dialog.title, "Rename note")
    T.eq(dialog.input, old, "the dialog starts with the name")
    T.truthy(dialog.modal, "the dialog is modal")
    T.falsy(c.autosaver.dirty, "the note was saved as the dialog opened")
    -- The Mac adds a stroke while the dialog is open: it stays.
    c:on_remote({ t = "update", note = id, el = { id = "from-mac", type = "freedraw", x = 10, y = 10,
        points = { { 0, 0 }, { 20, 20 } }, updated = c.note.clock() + 1000 } })
    local count = #c.note.elements
    dialog.typed = "Lecture notes"
    Env.press_top("Rename")
    T.eq(c.note.name, "Lecture notes")
    T.truthy(Env.top() == c, "nothing else is shown")
    T.falsy(c.autosaver.dirty, "saved at once")
    local stored = shared.store:load(id)
    T.eq(stored.name, "Lecture notes", "the file has the new name")
    T.eq(#stored.elements, count, "with the stroke and the Mac's stroke")
    T.truthy(stored.by_id["from-mac"])
    local listed
    listed, c = listed_name(c, id)
    T.eq(listed, "Lecture notes", "the notes list shows the new name")
    -- Share by email takes the subject from the note it is handed.
    local shared_note
    c.on_share = function(n) shared_note = n end
    c:on_button("share")
    T.eq(require("kobodraw.messages").share_subject(shared_note.name, false), "Lecture notes")
    clean(c, "after the rename")
    Env.check_errors()
end)

T.case("Rename of the open note: an empty name, the same name and a failed save do what the notes list does", function()
    local c = canvas()
    local id = c.note.id
    local name, updated = c.note.name, c.note.updated
    local shown = #Env.widgets
    -- An empty name changes nothing.
    open_rename(c).typed = "   "
    Env.press_top("Rename")
    T.eq(c.note.name, name)
    T.truthy(Env.top() == c, "nothing is said")
    -- The same name saves again, as in the list, and says nothing.
    Env.advance(5)
    open_rename(c).typed = name
    Env.press_top("Rename")
    T.eq(c.note.name, name)
    T.truthy(Env.top() == c, "nothing is said")
    T.truthy(shared.store:load(id).updated > updated, "saved again")
    T.eq(#Env.widgets_of("info", shown), 0)
    -- A failed save says so; the note keeps its old name, in memory too,
    -- so a later save does not write the new one.
    Env.stroke({ 150, 500, 200, 520, 260, 530 })
    open_rename(c).typed = "Never saved"
    shared.store.save = function() return nil, "No space left on device" end
    local ok, err = pcall(Env.press_top, "Rename")
    shared.store.save = nil
    assert(ok, err)
    T.eq(Env.top().kind, "info", "the failure is said above the note")
    T.eq(Env.top().text, "The note could not be renamed: No space left on device\nIt keeps its old name.")
    Env.UIManager:close(Env.top())
    Env.tick()
    T.eq(c.note.name, name, "the open note keeps its old name")
    T.truthy(c.autosaver.dirty, "the stroke still waits to be saved")
    -- Closing for the notes list saves it, under the old name.
    local count = #c.note.elements
    T.eq(listed_name(c, id), name, "the notes list shows the old name")
    local stored = shared.store:load(id)
    T.eq(stored.name, name, "the file keeps the old name")
    T.eq(#stored.elements, count, "with the stroke")
    Env.check_errors()
end)

-- Puts a stroke in the note and selects it; returns the frame rect.
local function select_stroke(c)
    local el
    for i = #c.note.elements, 1, -1 do
        if c.note.elements[i].type == "freedraw" then
            el = c.note.elements[i]
            break
        end
    end
    if not el then
        Env.stroke({ 150, 300, 200, 320, 260, 330 })
        el = c.note.elements[#c.note.elements]
    end
    c:select({ el.id })
    return c.selection:frame(c.view)
end

T.case("with Lock on a finger tap on the page does nothing; bars, toggles and popups still answer", function()
    local c = canvas()
    c:on_button("side")
    tap_side(c, "lock")
    T.truthy(c.state.pan_lock)
    select_stroke(c)
    local count = #c.note.elements
    tap(c, 400, 650)
    T.truthy(c.selection, "the selection stays")
    T.eq(#c.note.elements, count)
    -- tap_place (stamps and card headers) is not even asked.
    local placed = 0
    c.tap_place = function() placed = placed + 1 end
    c:deselect()
    tap(c, 400, 650)
    T.eq(placed, 0, "no place dialog")
    c.tap_place = nil
    -- The top toggle, a top bar button and a popup value.
    tap(c, 10, 10)
    T.truthy(c.state.top_open, "the top toggle answers")
    local color
    for _, b in ipairs(c.toolbar.buttons) do
        if b.def.id == "color" then color = b end
    end
    tap(c, color.x + color.w / 2, 30)
    T.eq(c.toolbar.popup, "color")
    -- A tap on the page under the popup leaves it open.
    tap(c, 400, 650)
    T.eq(c.toolbar.popup, "color", "the popup stays open")
    local cell = c.toolbar.popup_cells[2]
    tap(c, cell.x + cell.w / 2, cell.y + cell.h / 2)
    T.eq(c.state.color, cell.value, "the popup answers")
    T.falsy(c.toolbar.popup)
    clean(c, "locked")
    -- Without Lock a finger tap drops the selection as before.
    tap_side(c, "lock")
    T.falsy(c.state.pan_lock)
    select_stroke(c)
    tap(c, 400, 650)
    T.falsy(c.selection, "the tap dropped the selection")
    local tapped = 0
    c.tap_place = function() tapped = tapped + 1 end
    tap(c, 400, 650)
    T.eq(tapped, 1, "an unlocked tap still asks for a place")
    c.tap_place = nil
    c:on_button("pen")
    clean(c, "unlocked")
    Env.check_errors()
end)

T.case("with Lock on the Done button of write in box mode answers a finger tap", function()
    local c = canvas()
    c:on_button("lock")
    T.truthy(c.state.pan_lock)
    c:on_button("rectangle")
    Env.stroke({ 300, 450, 400, 550, 450, 600 })
    c:on_button("pen")
    local box = c.note.elements[#c.note.elements]
    T.eq(box.type, "rectangle")
    c:enter_write_mode(box.id)
    Env.tick()
    T.truthy(c.writing, "write in box mode is on")
    local d = c.toolbar:done_rect(c.state)
    tap(c, d[1] + d[3] / 2, d[2] + d[4] / 2)
    T.falsy(c.writing, "Done answered")
    c:on_button("lock")
    clean(c, "after Done")
    Env.check_errors()
end)

local TOOLS = { "pen", "eraser", "rectangle", "diamond", "ellipse", "line", "arrow", "text", "select" }

T.case("a pen tap outside the selection frame drops it with every tool, locked or not, bars open or closed", function()
    local c = canvas()
    for _, lock in ipairs({ false, true }) do
        for _, bars in ipairs({ false, true }) do
            if c.state.top_open ~= bars then c:on_button("top") end
            if c.state.side_open ~= bars then c:on_button("side") end
            c.state.pan_lock = lock
            for _, tool in ipairs(TOOLS) do
                c:on_button(tool)
                local count = #c.note.elements
                local shown = #Env.UIManager._window_stack
                select_stroke(c)
                pen_tap(420, 700)
                Env.tick()
                local label = string.format("%s, lock %s, bars %s", tool, tostring(lock), tostring(bars))
                T.falsy(c.selection, label .. ": the selection is dropped")
                T.eq(#c.note.elements, count, label .. ": nothing was added")
                T.eq(#Env.UIManager._window_stack, shown, label .. ": nothing opened")
            end
            clean(c, string.format("lock %s, bars %s", tostring(lock), tostring(bars)))
        end
    end
    c.state.pan_lock = false
    c:on_button("pen")
    c:on_button("top")
    c:on_button("side")
    Env.check_errors()
end)

T.case("the card screen of a book note shows no Delete", function()
    canvas():onClose()
    Env.tick()
    Env.dismiss("buttondialog")
    local hl = reader.highlight
    hl.selected_text = {
        pos0 = { x = 10, y = 20, page = 12 }, pos1 = { x = 200, y = 40, page = 12 },
        text = "A sentence the reader highlighted.",
        datetime = "2026-12-09 10:00:00",
    }
    hl._highlight_buttons["12_draw_note"](hl, nil).callback()
    Env.tick()
    local c = canvas()
    T.truthy(c and c.card, "on the card screen")
    c:on_button("side")
    T.falsy(c.toolbar:side_cell_rect("delete_note"), side_ids(c))
    c:confirm_delete_note()
    T.falsy(Env.top().kind == "confirm", "no confirmation either")
    T.falsy(c.toolbar:side_cell_rect("rename_note"), "no Rename: " .. side_ids(c))
    c:rename_note()
    T.truthy(Env.top() == c, "no rename dialog either")
    clean(c, "card screen with the side bar")
    -- The whole book note, as in the notes list, can be deleted.
    c:leave_card(true)
    Env.tick()
    T.truthy(c.toolbar:side_cell_rect("delete_note"), side_ids(c))
    T.eq(#Cards.list(c.note), 1)
    clean(c, "whole book note")
    -- And renamed, as in the notes list: it stays the book's note.
    local book = c.note.book
    open_rename(c).typed = "My reading notes"
    Env.press_top("Rename")
    T.eq(shared.store:load(c.note.id).name, "My reading notes")
    T.eq(shared.store:find_book(book), c.note.id, "still the book's note")
    T.eq(#Cards.list(c.note), 1)
    clean(c, "renamed book note")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
