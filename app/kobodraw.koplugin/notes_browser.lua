--[[
Notes screen: a full screen list of notes, newest first, with name and
date. Tap opens a note, long press offers rename, delete, export and send
to Mac, the first line (or the plus icon) creates a new note, the second
line sends every note the Mac lacks and the third ("Delete notes") starts
select mode.

In select mode a selected note has a filled box in front of its name,
the others an empty box, and a tap on a note switches its box. The lines
above the notes then select all notes (or none), delete the selected
notes after one question, and leave select mode.
The selection is a set of note ids. Only ids of notes in the list shown
count and are deleted, so a note that left the list after a sync is never
deleted unseen. Deleting removes notes from this device only: the hub
keeps its copies.

A note whose file cannot be read stays in the list, first, under the name
the index last knew, with "cannot be read" where the date goes. A tap or a
long press says what is wrong and where the file is, and offers Delete,
which asks once more. Nothing else touches it: select mode shows it dimmed
and never selects it, and an action on a note whose file broke while the
list showed it says so, builds the list again and changes nothing.

Opened from a note, the list shows the screen turned as the note had it
and holds the rotation to put back. A note opened from the list takes it
over; closing the list any other way puts it back.

One line per book (Book.entries): the book's own note, or for a book
with page notes and no note of its own a line made up in its place. A
book's line opens the book canvas (on_open gets the book). Its Delete
deletes the whole note of the book: the book's own note and every page
note of the book (delete_book), after a question that counts them. A
line made up for a book has no file of its own: it offers Delete only.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

local Book = require("kobodraw.book")
local Messages = require("kobodraw.messages")

local NotesBrowser = {}
NotesBrowser.__index = NotesBrowser

-- The text of a note line in select mode: a filled box (selected) or an
-- empty box in front of the name. The two squares come from the same
-- block of the same fonts, so they are equally wide and the names line up
-- and stay put when a box changes.
local function mark_text(on, name)
    return (on and "\u{25A0} " or "\u{25A1} ") .. name
end

-- "the notes of N pages": the page notes Delete of a book's note
-- removes beside the book's own note.
local function pages_phrase(n)
    return n == 1 and _("the notes of 1 page") or T(_("the notes of %1 pages"), n)
end

-- opts: store, settings, rotation (the rotation to put back, handed over
-- by the note the list was opened from; nil otherwise), on_open(id,
-- rotation, book) (book: the { id, file } of a book's line, whose id is
-- nil for a line made up for a book), on_new(rotation), on_sync(opts) where opts are { ids,
-- note_name, on_done } as for SyncNow:run. on_open and on_new get the
-- rotation to put back for the note they open.
function NotesBrowser.new(opts)
    return setmetatable({
        store = opts.store,
        settings = opts.settings,
        rotation = opts.rotation,
        on_open = opts.on_open,
        on_new = opts.on_new,
        on_sync = opts.on_sync,
        -- on_share(id) shares the note by email (share_ui.lua); nil hides
        -- Share by email.
        on_share = opts.on_share,
        menu = nil,
        -- Select mode: a set of selected note ids; nil in normal mode.
        selected = nil,
        -- The item table shown and the index of its first note.
        item_table = nil,
        first_note = nil,
    }, NotesBrowser)
end

-- The line of a note whose file cannot be read (Store:list's second
-- list): a tap or a long press says why; dimmed in select mode.
function NotesBrowser:unreadable_item(s)
    return {
        text = s.name,
        name = s.name,
        mandatory = _("cannot be read"),
        note_id = s.id,
        unreadable = s,
        dim = self.selected and true or nil,
        callback = function() self:explain(s) end,
    }
end

-- The key of a line in the selection: the note's id, or for a line made
-- up for a book its book.
local function key_of(s)
    return s.id or ("book:" .. tostring(s.book.id or s.book.file))
end

-- Builds the item table from the store: the lines above the notes, the
-- notes that cannot be read, then the notes, one per book
-- (Book.entries). In select mode it also drops from the selection the
-- keys of notes no longer in the list.
function NotesBrowser:items()
    local notes, broken = Book.entries(self.store:list())
    local items
    local selected = self.selected
    if selected then
        local present = {}
        for i = 1, #notes do
            present[key_of(notes[i])] = true
        end
        for id in pairs(selected) do
            if not present[id] then
                selected[id] = nil
            end
        end
        items = {
            { callback = function() self:select_all() end },
            { callback = function() self:delete_selected() end },
            { text = _("Cancel"), callback = function() self:leave_select() end },
        }
    else
        items = {
            {
                text = _("+ New note"),
                callback = function() self:close_and(self.on_new) end,
            },
            {
                text = _("Sync notes now"),
                callback = function() self:sync() end,
            },
        }
        if #notes + #broken > 0 then
            items[3] = {
                text = _("Delete notes"),
                callback = function() self:enter_select() end,
            }
        end
    end
    for i = 1, #broken do
        items[#items + 1] = self:unreadable_item(broken[i])
    end
    self.first_note = #items + 1
    for i = 1, #notes do
        local s = notes[i]
        local id, book = s.id, s.book
        local item = {
            text = s.name,
            name = s.name,
            mandatory = os.date("%Y-%m-%d %H:%M", s.updated),
            note_id = id,
            key = key_of(s),
            book = book,
            stand_in = s.stand_in,
        }
        if selected then
            item.text = mark_text(selected[item.key], s.name)
            item.callback = function() self:toggle(item) end
        else
            item.callback = function() self:close_and(function(rotation) self.on_open(id, rotation, book) end) end
        end
        items[#items + 1] = item
    end
    self.item_table = items
    if selected then
        self:update_select_lines()
    end
    return items
end

-- The number of selected notes in the list shown, and whether that is all
-- of them.
function NotesBrowser:count_selected()
    local items, n = self.item_table, 0
    for i = self.first_note, #items do
        if self.selected[items[i].key] then
            n = n + 1
        end
    end
    return n, n == #items - self.first_note + 1
end

function NotesBrowser:title()
    if self.selected then
        return T(_("Delete notes: %1 selected"), (self:count_selected()))
    end
    return _("Notes")
end

-- Sets the texts of the select all and delete lines from the selection.
function NotesBrowser:update_select_lines()
    local n, all = self:count_selected()
    local items = self.item_table
    items[1].text = all and n > 0 and _("Select none") or _("Select all")
    items[2].text = T(_("Delete the selected notes (%1)"), n)
    items[2].dim = n == 0 or nil
end

-- Redraws the page shown after the selection changed: same items, same
-- page, new title. Menu:switchItemTable with no new table and a negative
-- item number keeps the page and lays out only that page again.
function NotesBrowser:refresh_select()
    self:update_select_lines()
    self:update_menu(nil, -1)
end

-- Shows `items` (nil: the same items) with the title of the mode, as
-- Menu:switchItemTable does with `itemnumber`. The menu's title field is
-- set too, since Menu:onScreenResize runs init again, which builds the
-- title bar from it.
function NotesBrowser:update_menu(items, itemnumber)
    if self.menu then
        local title = self:title()
        self.menu.title = title
        self.menu:switchItemTable(title, items, itemnumber)
    end
end

function NotesBrowser:toggle(item)
    local key = item.key
    local on = not self.selected[key]
    self.selected[key] = on or nil
    item.text = mark_text(on, item.name)
    self:refresh_select()
end

-- Selects every note in the list, or none when all are selected.
function NotesBrowser:select_all()
    local all = select(2, self:count_selected())
    local items = self.item_table
    for i = self.first_note, #items do
        local item = items[i]
        self.selected[item.key] = not all or nil
        item.text = mark_text(not all, item.name)
    end
    self:refresh_select()
end

function NotesBrowser:enter_select()
    self.selected = {}
    self:reload()
end

function NotesBrowser:leave_select()
    self.selected = nil
    self:reload()
end

-- Asks once, then deletes the selected notes in the list shown and leaves
-- select mode. Cancel in the question keeps the selection.
-- A selected book's line deletes the whole note of the book
-- (delete_book), and the question counts its pages.
function NotesBrowser:delete_selected()
    local chosen, items = {}, self.item_table
    local pages = 0
    for i = self.first_note, #items do
        local item = items[i]
        if self.selected[item.key] then
            chosen[#chosen + 1] = item
            if item.book then
                pages = pages + select(2, self.store:book_page_ids(item.book))
            end
        end
    end
    local n = #chosen
    if n == 0 then
        return
    end
    local text = n == 1 and _("Delete 1 note from this device?") or T(_("Delete %1 notes from this device?"), n)
    if pages > 0 then
        text = text .. "\n" .. T(_("With them go %1 of their books. KOReader's highlights stay in the books."),
            pages_phrase(pages))
    end
    UIManager:show(ConfirmBox:new{
        text = text .. "\n" .. (n == 1 and _("The hub keeps its copy.") or _("The hub keeps its copies.")),
        ok_text = _("Delete"),
        ok_callback = function()
            for __, item in ipairs(chosen) do
                local ok
                if item.book then
                    ok = NotesBrowser.delete_book(self.store, self.settings, item.note_id, item.book)
                else
                    ok = NotesBrowser.delete_notes(self.store, self.settings, { item.note_id }, item.name)
                end
                if not ok then
                    break
                end
            end
            self:leave_select()
        end,
    })
end

-- Closes the list and runs fn(rotation) to open a note, which takes the
-- rotation to put back over: it is taken out first, so closing the list
-- leaves the screen as it is.
function NotesBrowser:close_and(fn)
    local rotation = self.rotation
    self.rotation = nil
    if self.menu then
        UIManager:close(self.menu)
        self.menu = nil
    end
    fn(rotation)
end

-- Puts back the rotation a note handed over, when the list closes without
-- opening a note: the file manager or book under it is laid out for that
-- one. UIManager repaints what lies under the list once it is gone; this
-- asks for a flashing refresh of the whole screen in the turned layout.
function NotesBrowser:restore_rotation()
    local rotation = self.rotation
    self.rotation = nil
    if rotation and rotation ~= Screen:getRotationMode() then
        Screen:setRotationMode(rotation)
        UIManager:setDirty(nil, "full")
    end
end

function NotesBrowser:show()
    self.selected = nil
    local browser = self
    self.menu = Menu:new{
        title = _("Notes"),
        item_table = self:items(),
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        title_bar_left_icon = "plus",
        onLeftButtonTap = function()
            if not browser.selected then
                browser:close_and(browser.on_new)
            end
        end,
        onMenuHold = function(__, item)
            if item.unreadable then
                browser:explain(item.unreadable)
            elseif item.key and not browser.selected then
                browser:show_actions(item)
            end
            return true
        end,
        -- However the list closes: the X, the back key, close_and. Not
        -- close_callback, which Menu also calls after every tap on an item.
        onCloseWidget = function(menu)
            browser:restore_rotation()
            return Menu.onCloseWidget(menu)
        end,
    }
    UIManager:show(self.menu)
end

-- Builds the list again from the store and stays on the page shown (the
-- last one when the list got shorter), so an action on page 2 or later
-- (Send to Mac, Rename, Delete, a sync ending) does not jump to page 1.
function NotesBrowser:reload()
    if self.menu then
        self:update_menu(self:items(), -1)
    end
end

-- Says why a note that cannot be read (Store:list's second list) cannot be
-- read and where its file is, with Delete (which asks once more) and
-- Close. Modal, as every question here.
function NotesBrowser:explain(s)
    UIManager:show(ConfirmBox:new{
        text = Messages.note_unreadable(s.kind, s.error, self.store:path(s.id)),
        ok_text = _("Delete"),
        cancel_text = _("Close"),
        ok_callback = function()
            UIManager:show(ConfirmBox:new{
                text = Messages.delete_unreadable(s.name),
                ok_text = _("Delete"),
                ok_callback = function()
                    NotesBrowser.delete_notes(self.store, self.settings, { s.id })
                    self:reload()
                end,
            })
        end,
    })
end

-- The note `id` for an action of the list, or nil after saying why it
-- cannot be read; the list is built again then, so it shows the note as
-- one that cannot be read. Nothing is written.
function NotesBrowser:load(id)
    local note, err, kind = self.store:load(id)
    if note then
        return note
    end
    UIManager:show(InfoMessage:new{ text = Messages.note_unreadable(kind, err, self.store:path(id)) })
    self:reload()
    return nil
end

function NotesBrowser:show_actions(item)
    local dialog
    if item.stand_in then
        -- No file of its own: nothing to rename, export or send.
        dialog = ButtonDialog:new{
            title = item.text,
            buttons = { { {
                text = _("Delete"),
                callback = function()
                    UIManager:close(dialog)
                    self:delete(item)
                end,
            } } },
        }
        UIManager:show(dialog)
        return
    end
    dialog = ButtonDialog:new{
        title = item.text,
        buttons = {
            {
                {
                    text = _("Rename"),
                    callback = function()
                        UIManager:close(dialog)
                        self:rename(item.note_id)
                    end,
                },
                {
                    text = _("Delete"),
                    callback = function()
                        UIManager:close(dialog)
                        self:delete(item)
                    end,
                },
                {
                    text = _("Export"),
                    callback = function()
                        UIManager:close(dialog)
                        self:export(item.note_id)
                    end,
                },
            },
            {
                {
                    text = _("Send to Mac"),
                    callback = function()
                        UIManager:close(dialog)
                        if self:load(item.note_id) then
                            self:sync(item.note_id, item.text)
                        end
                    end,
                },
                self.on_share and {
                    text = _("Share by email"),
                    callback = function()
                        UIManager:close(dialog)
                        if self:load(item.note_id) then
                            self.on_share(item.note_id)
                        end
                    end,
                } or nil,
            },
        },
    }
    UIManager:show(dialog)
end

-- Sends the note `id` to the Mac, or every note the Mac lacks or holds an
-- older copy of when id is nil. The list reloads afterwards, since copies
-- merged with changes made on the Mac change their dates.
function NotesBrowser:sync(id, name)
    self.on_sync({
        ids = id and { id } or nil,
        note_name = name,
        on_done = function() self:reload() end,
    })
end

-- Asks for a new name for a note and saves it under it: the one rename of
-- the notes list and of the Rename button of an open note. opts: name
-- (the name the dialog starts with); get_note(), the note to rename, asked
-- for when Rename is tapped, so ink a sync stored while the dialog was
-- open stays (nil: it is gone, which get_note said already); save(note),
-- which saves it and returns ok, err; on_done(ok), run after a rename was
-- tried. An empty name changes nothing. A failed save is said, and the
-- note keeps its old name, in memory too, so no later save writes the new
-- one (the file is replaced whole or not at all). The dialog is modal, so
-- it also shows above the canvas.
function NotesBrowser.ask_rename(opts)
    local dialog
    dialog = InputDialog:new{
        title = _("Rename note"),
        input = opts.name,
        modal = true,
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = _("Rename"),
                    is_enter_default = true,
                    callback = function()
                        local name = dialog:getInputText()
                        UIManager:close(dialog)
                        if not name or name:match("^%s*$") then
                            return
                        end
                        local note = opts.get_note()
                        if not note then
                            return
                        end
                        local old = note.name
                        note.name = name
                        note:touch(os.time())
                        local ok, err = opts.save(note)
                        if not ok then
                            note.name = old
                            UIManager:show(InfoMessage:new{
                                text = T(_("The note could not be renamed: %1\nIt keeps its old name."), tostring(err)),
                            })
                        end
                        opts.on_done(ok)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Rename in the list: the note is loaded from its file when Rename is
-- tapped.
function NotesBrowser:rename(id)
    local note = self:load(id)
    if not note then
        return
    end
    NotesBrowser.ask_rename{
        name = note.name,
        get_note = function() return self:load(id) end,
        save = function(now) return self.store:save(now) end,
        on_done = function() self:reload() end,
    }
end

-- Asks whether to delete the note named `name` from this device and runs
-- on_delete when the answer is yes. The canvas asks the same for its
-- Delete button. ConfirmBox is modal, so it also shows above the canvas.
function NotesBrowser.confirm_delete(name, on_delete)
    UIManager:show(ConfirmBox:new{
        text = T(_("Delete the note \"%1\" from this device?\nThe hub keeps its copy."), name),
        ok_text = _("Delete"),
        ok_callback = on_delete,
    })
end

-- Delete of a line: a note, or the whole note of a book.
function NotesBrowser:delete(item)
    if item.book then
        NotesBrowser.confirm_delete_book(self.store, item.name, item.note_id, item.book, function()
            NotesBrowser.delete_book(self.store, self.settings, item.note_id, item.book)
            self:reload()
        end)
        return
    end
    NotesBrowser.confirm_delete(item.name, function()
        NotesBrowser.delete_notes(self.store, self.settings, { item.note_id }, item.name)
        self:reload()
    end)
end

-- Asks whether to delete the whole note of a book from this device: its
-- own note (`sheet`, the id of the free sheet, nil when it has none) and
-- every page note of the book. The question counts the pages written on
-- (Store:book_page_ids), not the empty notes of pages with only
-- highlights, which go too and are made again from KOReader's highlights.
-- Runs on_delete when the answer is yes. The notes list and the Delete
-- button of a book canvas ask this.
function NotesBrowser.confirm_delete_book(store, name, sheet, book, on_delete)
    local __, pages = store:book_page_ids(book)
    if pages == 0 then
        NotesBrowser.confirm_delete(name, on_delete)
        return
    end
    local what = sheet
        and T(_("Delete the whole note of \"%1\" from this device: its free sheet and %2?"), name, pages_phrase(pages))
        or T(_("Delete the notes of \"%1\" from this device: %2?"), name, pages_phrase(pages))
    UIManager:show(ConfirmBox:new{
        text = what .. "\n" .. _("KOReader's highlights stay in the book. The hub keeps its copies."),
        ok_text = _("Delete"),
        ok_callback = on_delete,
    })
end

-- Deletes the whole note of a book: every page note of the book, of every
-- layout, then its own note `sheet` (nil when it has none). The one
-- place page notes are deleted. Stops at the first file that cannot be
-- deleted and says how far it got; what is left stays as it was. Returns
-- true when everything went.
function NotesBrowser.delete_book(store, settings, sheet, book)
    local ids = store:book_page_ids(book)
    if sheet then
        ids[#ids + 1] = sheet
    end
    return NotesBrowser.delete_notes(store, settings, ids, nil, true)
end

-- Deletes the notes `ids` from this device (the hub keeps its copies) and
-- forgets the last opened note when it is one of them, since a stale id
-- is wrong data. The canvas and the list both delete through here. The
-- store writes its index once, at the next list(). A note still open in
-- the canvas closes first without saving, so nothing writes it back;
-- another page's note held by the column of pages is forgotten unsaved
-- (Canvas:note_deleted). Stops at the first note that cannot be deleted
-- and says so (`name`, or for a book's note how many of its files went);
-- the notes after it stay. Returns true when all went.
function NotesBrowser.delete_notes(store, settings, ids, name, of_book)
    local last = settings:get("last_note")
    local Canvas = package.loaded["kobodraw.canvas_widget"]
    local open = Canvas and Canvas.current()
    for i = 1, #ids do
        local id = ids[i]
        if open then
            open:note_deleted(id)
        end
        local ok, err = store:delete(id)
        -- A note already gone (deleted while a question was open) counts
        -- as deleted.
        if not ok and store:exists(id) then
            UIManager:show(InfoMessage:new{ text = Messages.not_deleted(i - 1, #ids, err, of_book and nil or name) })
            return false
        end
        if id == last then
            settings:set("last_note", nil)
        end
    end
    return true
end

-- Folder for exported files: the export setting, else the KOReader home
-- folder, else the root of the USB visible storage.
function NotesBrowser:export_dir()
    local dir = self.settings:get("export_dir")
    if dir and dir ~= "" then
        return dir
    end
    local home = G_reader_settings and G_reader_settings:readSetting("home_dir")
    return (home or "/mnt/onboard") .. "/kobodraw"
end

-- Writes the note to the export folder as <name>.excalidraw, with its
-- pictures inside, so it opens on its own; never over the export of
-- another note (Store:export).
function NotesBrowser:export(id)
    if not self:load(id) then
        return
    end
    local dir = self:export_dir()
    util.makePath(dir)
    local path, err = self.store:export(id, dir)
    UIManager:show(InfoMessage:new{
        text = path and T(_("Exported to\n%1"), path) or T(_("Export failed: %1"), tostring(err)),
    })
end

return NotesBrowser
