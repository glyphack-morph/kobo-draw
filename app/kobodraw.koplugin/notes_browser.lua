--[[
Notes screen: a full screen list of notes, newest first, with name and
date. Tap opens a note, long press offers rename, delete, export and send
to Mac, the first line (or the plus icon) creates a new note, and the
second line sends every note the Mac lacks.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

local Excalidraw = require("kobodraw.excalidraw")
local Store = require("kobodraw.store")

local NotesBrowser = {}
NotesBrowser.__index = NotesBrowser

-- opts: store, settings, on_open(id), on_new(), on_sync(opts) where opts
-- are { ids, note_name, on_done } as for SyncNow:run.
function NotesBrowser.new(opts)
    return setmetatable({
        store = opts.store,
        settings = opts.settings,
        on_open = opts.on_open,
        on_new = opts.on_new,
        on_sync = opts.on_sync,
        menu = nil,
    }, NotesBrowser)
end

function NotesBrowser:items()
    local items = {
        {
            text = _("+ New note"),
            callback = function() self:close_and(self.on_new) end,
        },
        {
            text = _("Sync notes now"),
            callback = function() self:sync() end,
        },
    }
    for __, s in ipairs(self.store:list()) do
        local id = s.id
        items[#items + 1] = {
            text = s.name,
            mandatory = os.date("%Y-%m-%d %H:%M", s.updated),
            note_id = id,
            callback = function() self:close_and(function() self.on_open(id) end) end,
        }
    end
    return items
end

function NotesBrowser:close_and(fn)
    if self.menu then
        UIManager:close(self.menu)
        self.menu = nil
    end
    fn()
end

function NotesBrowser:show()
    local browser = self
    self.menu = Menu:new{
        title = _("Notes"),
        item_table = self:items(),
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        title_bar_left_icon = "plus",
        onLeftButtonTap = function()
            browser:close_and(browser.on_new)
        end,
        onMenuHold = function(__, item)
            if item.note_id then
                browser:show_actions(item)
            end
            return true
        end,
    }
    UIManager:show(self.menu)
end

function NotesBrowser:reload()
    if self.menu then
        self.menu:switchItemTable(_("Notes"), self:items())
    end
end

function NotesBrowser:show_actions(item)
    local dialog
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
                        self:delete(item.note_id, item.text)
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
                        self:sync(item.note_id, item.text)
                    end,
                },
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

function NotesBrowser:rename(id)
    local note = self.store:load(id)
    if not note then
        return
    end
    local dialog
    dialog = InputDialog:new{
        title = _("Rename note"),
        input = note.name,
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
                        note.name = name
                        note:touch(os.time())
                        self.store:save(note)
                        self:reload()
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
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

function NotesBrowser:delete(id, name)
    NotesBrowser.confirm_delete(name, function()
        self.store:delete(id)
        self:reload()
    end)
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
-- pictures inside, so it opens on its own.
function NotesBrowser:export(id)
    local note = self.store:load(id)
    local raw = self.store:export_document(id)
    if not note or not raw then
        return
    end
    local dir = self:export_dir()
    util.makePath(dir)
    local path = dir .. "/" .. Excalidraw.safe_name(note.name) .. Store.EXT
    local ok, err = Store.write_atomic(path, raw)
    UIManager:show(InfoMessage:new{
        text = ok and T(_("Exported to\n%1"), path) or T(_("Export failed: %1"), tostring(err)),
    })
end

return NotesBrowser
