-- Named frames in the open note: making a place around a selection or at
-- the current view, listing and editing them, and jumping without changing
-- the zoom.

local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local Ink = require("kobodraw.ink")
local Places = require("kobodraw.places")

local CanvasPlaces = {}

function CanvasPlaces.install(Canvas)
    function Canvas:can_use_places()
        return not self.card and (not self.pages or self.column ~= nil)
    end

    local function apply(self, change)
        local effect = self.note:apply(change)
        self:sync_effects({ effect })
        self:after_change()
        self:show_box(self.note:effect_box(effect))
    end

    -- Asks for the name of a marker frame. `frame_id` makes this a rename;
    -- `box` stays in the active note's own coordinates.
    function Canvas:name_place(box, frame_id)
        if not self:can_use_places() then
            return
        end
        local note = self.note
        local current = frame_id and note.by_id[frame_id]
        if frame_id and not (current and current.type == "frame") then
            return
        end
        local dialog
        local function commit()
            local ok, name = Places.valid_name(self.note, dialog:getInputText(), frame_id)
            if not ok then
                UIManager:show(InfoMessage:new{ text = name, modal = true })
                return
            end
            UIManager:close(dialog)
            local open_note = self.note
            if frame_id then
                local frame = open_note.by_id[frame_id]
                if frame and frame.type == "frame" then
                    apply(self, Places.rename(frame, name, open_note:now_ms()))
                end
                return
            end
            local el = Places.frame(open_note:next_id("frame"), name, box,
                open_note:now_ms(), open_note:next_seed())
            apply(self, Ink.change({}, { el }))
        end
        self.autosaver:flush()
        dialog = InputDialog:new{
            title = _("Name of this place"),
            input = current and type(current.name) == "string" and current.name or "",
            modal = true,
            enter_callback = commit,
            buttons = { { {
                text = _("Cancel"),
                id = "close",
                callback = function() UIManager:close(dialog) end,
            }, {
                text = frame_id and _("Rename") or _("Add"),
                is_enter_default = true,
                callback = commit,
            } } },
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
    end

    function Canvas:add_place_here()
        local x, y = self.view:to_canvas(self:drawable_left() + 12, self:drawable_top() + 20)
        self:name_place({ x, y, x + 400, y + 80 })
    end

    function Canvas:go_to_place_frame(id)
        local frame = self.note.by_id[id]
        if not (frame and frame.type == "frame") then
            return
        end
        local margin = 12 / self.view.scale
        self.view.x = frame.x - self:drawable_left() / self.view.scale - margin
        self.view.y = frame.y - self:drawable_top() / self.view.scale - margin
        self:gesture_end()
    end

    function Canvas:remove_place(id)
        local change = Places.remove(self.note, id)
        if change then
            apply(self, change)
        end
    end

    function Canvas:place_actions(place)
        local dialog
        local function row(text, fn)
            return { {
                text = text,
                callback = function()
                    UIManager:close(dialog)
                    fn()
                end,
            } }
        end
        dialog = ButtonDialog:new{
            title = place.name,
            modal = true,
            buttons = {
                row(_("Rename"), function()
                    local frame = self.note.by_id[place.id]
                    if frame then
                        self:name_place({ frame.x, frame.y, frame.x + frame.width, frame.y + frame.height }, frame.id)
                    end
                end),
                row(_("Remove place"), function() self:remove_place(place.id) end),
                row(_("Cancel"), function() end),
            },
        }
        UIManager:show(dialog)
    end

    -- The modal place list. A hold opens the actions for that frame; a tap
    -- closes the list before adding a place or jumping to its frame.
    function Canvas:places_menu()
        if not self:can_use_places() then
            return
        end
        local menu
        local items = { {
            text = _("Add a place here"),
            callback = function()
                UIManager:close(menu)
                self:add_place_here()
            end,
        } }
        local by_id = {}
        for _, place in ipairs(Places.list(self.note)) do
            by_id[place.id] = place
            items[#items + 1] = {
                text = place.name,
                place_id = place.id,
                callback = function()
                    UIManager:close(menu)
                    self:go_to_place_frame(place.id)
                end,
            }
        end
        menu = Menu:new{
            title = _("Places"),
            item_table = items,
            modal = true,
            covers_fullscreen = true,
            is_borderless = true,
            onMenuHold = function(_, item)
                local place = item.place_id and by_id[item.place_id]
                if place then
                    UIManager:close(menu)
                    self:place_actions(place)
                end
                return true
            end,
        }
        UIManager:show(menu)
    end
end

return CanvasPlaces
