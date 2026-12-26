--[[
The list of Recently deleted (deleted_notes.lua), a full screen list over
the notes list: one line per deleted note, and per book as in the notes
list, the last deleted first, with the days left before it goes for good.
A tap on a line offers Restore and Delete for good, the first line deletes
all of them for good; deleting asks first. The list closes when nothing is
left in it.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

local Messages = require("kobodraw.messages")

local DeletedBrowser = {}

-- Shows the list of `deleted` (a DeletedNotes) and calls on_close() once it
-- is closed.
function DeletedBrowser.show(deleted, on_close)
    local menu, items

    -- Runs one of the actions, says when it failed and shows what is left.
    local function act(name, ids)
        local ok, err = deleted[name](deleted, ids)
        local now = items()
        if now[2] then
            menu:switchItemTable(nil, now, -1)
        else
            UIManager:close(menu)
        end
        if not ok then
            UIManager:show(InfoMessage:new{ text = Messages.still_deleted(err) })
        end
    end

    -- `name` and `ids` nil: everything here.
    local function ask_delete(name, ids)
        UIManager:show(ConfirmBox:new{
            text = Messages.delete_for_good(name),
            ok_text = _("Delete"),
            ok_callback = function() act("delete", ids) end,
        })
    end

    local function ask_what(name, ids)
        local dialog
        dialog = ButtonDialog:new{
            title = name,
            buttons = {
                {
                    {
                        text = _("Restore"),
                        callback = function()
                            UIManager:close(dialog)
                            act("restore", ids)
                        end,
                    },
                    {
                        text = _("Delete for good"),
                        callback = function()
                            UIManager:close(dialog)
                            ask_delete(name, ids)
                        end,
                    },
                },
            },
        }
        UIManager:show(dialog)
    end

    function items()
        local out = { { text = _("Delete all for good"), callback = function() ask_delete() end } }
        for i, line in ipairs(deleted:lines()) do
            local name = line.pages > 0 and T("%1, %2", line.name, Messages.pages_phrase(line.pages)) or line.name
            out[i + 1] = {
                text = name,
                mandatory = line.days == 1 and _("1 day left") or T(_("%1 days left"), line.days),
                callback = function() ask_what(name, line.ids) end,
            }
        end
        return out
    end

    menu = Menu:new{
        title = _("Recently deleted"),
        item_table = items(),
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        -- However the list closes, as in the notes list.
        onCloseWidget = function(this)
            on_close()
            return Menu.onCloseWidget(this)
        end,
    }
    UIManager:show(menu)
end

return DeletedBrowser
