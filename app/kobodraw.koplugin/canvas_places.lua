-- Places in the open note (places.lua has the rules): naming a place
-- around a selection or at the top left of the screen, the modal list of
-- places, Rename and Remove place, and going to a place at the zoom the
-- note shows at. Every dialog is modal, since the canvas is.

local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local Ink = require("kobodraw.ink")
local Places = require("kobodraw.places")

local CanvasPlaces = {}

-- Room in screen pixels between a place and the top left corner of the
-- drawable area, after a jump and for Add a place here.
CanvasPlaces.MARGIN = 12
-- Note units a place made from a selection reaches past its box.
CanvasPlaces.GROW = 12
-- The size of the strip Add a place here makes, in note units.
CanvasPlaces.STRIP_W, CanvasPlaces.STRIP_H = 400, 80
-- What Name this place and Add a place here say while the Mac's hub is too
-- old for places: it would refuse the note with a place.
CanvasPlaces.OLD_HUB = _("Update kobo-draw on the Mac first: its hub cannot keep places yet.")

function CanvasPlaces.install(Canvas)
    -- Places are in ordinary notes, a book's note and the column of a
    -- book canvas (the active note), not on the card screen and not in a
    -- canvas of one page at a time.
    function Canvas:can_use_places()
        return not self.card and (not self.pages or self.column ~= nil)
    end

    -- The one change path of places: undo, autosave, sync and the redraw.
    local function apply(self, change)
        local effect = self.note:apply(change)
        self:sync_effects({ effect })
        self:after_change()
        self:show_box(self.note:effect_box(effect))
    end

    -- Asks for a name, checked by Places.valid_name; a refused one is
    -- explained and the dialog stays. `done(name)` runs on the note the
    -- dialog was opened on, and only while it is still the open one.
    local function ask_name(self, initial, button, except_id, done)
        local note = self.note
        local dialog
        local function commit()
            local ok, name = Places.valid_name(note, dialog:getInputText(), except_id)
            if not ok then
                UIManager:show(InfoMessage:new{ text = name, modal = true })
                return
            end
            UIManager:close(dialog)
            if self.note == note then
                done(name)
            end
        end
        self.autosaver:flush()
        dialog = InputDialog:new{
            title = _("Name of this place"),
            input = initial or "",
            modal = true,
            enter_callback = commit,
            buttons = { { {
                text = _("Cancel"),
                id = "close",
                callback = function() UIManager:close(dialog) end,
            }, {
                text = button,
                is_enter_default = true,
                callback = commit,
            } } },
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
    end

    -- Asks the name and adds a place with the box { x1, y1, x2, y2 }, in
    -- the open note's units.
    function Canvas:name_place(box)
        if not self:can_use_places() then
            return
        end
        if self.sync and not self.sync:takes_frames() then
            UIManager:show(InfoMessage:new{ text = CanvasPlaces.OLD_HUB, modal = true })
            return
        end
        ask_name(self, "", _("Add"), nil, function(name)
            local note = self.note
            apply(self, Ink.change({}, { Places.frame(note:next_id("frame"), name, box,
                note:now_ms(), note:next_seed()) }))
        end)
    end

    -- The place around a selection's box (Name this place in its menu).
    function Canvas:name_place_around(sel)
        local b = sel:box()
        if b then
            local g = CanvasPlaces.GROW
            self:name_place({ b[1] - g, b[2] - g, b[3] + g, b[4] + g })
        end
    end

    -- A strip at the top left of what the screen shows now, so a place can
    -- be made before anything is written there.
    function Canvas:add_place_here()
        local m = CanvasPlaces.MARGIN
        local x, y = self.view:to_canvas(self:drawable_left() + m, self:drawable_top() + m)
        self:name_place({ x, y, x + CanvasPlaces.STRIP_W, y + CanvasPlaces.STRIP_H })
    end

    function Canvas:rename_place(id)
        local frame = self.note.by_id[id]
        if not (frame and frame.type == "frame") then
            return
        end
        ask_name(self, type(frame.name) == "string" and frame.name or "", _("Rename"), id, function(name)
            local now = self.note.by_id[id]
            if now and now.type == "frame" and now.name ~= name then
                apply(self, Places.rename(now, name, self.note:now_ms()))
            end
        end)
    end

    -- Removes the frame only; ink bound to it is unbound in the same
    -- change, so one Undo brings both back.
    function Canvas:remove_place(id)
        local change = Places.remove(self.note, id)
        if change then
            apply(self, change)
        end
    end

    -- Puts the frame's top left corner at the top left of the drawable
    -- area, MARGIN pixels in. The zoom never changes: a frame wider than
    -- the screen only has its corner aligned.
    function Canvas:go_to_place_frame(id)
        local frame = self.note.by_id[id]
        if not (frame and frame.type == "frame") then
            return
        end
        local v, m = self.view, CanvasPlaces.MARGIN
        v.x = frame.x - (self:drawable_left() + m) / v.scale
        v.y = frame.y - (self:drawable_top() + m) / v.scale
        self:gesture_end()
    end

    -- What a hold on a place in the list offers.
    function Canvas:place_actions(place)
        local dialog
        local function row(text, fn)
            return { {
                text = text,
                callback = function()
                    UIManager:close(dialog)
                    if fn then fn() end
                end,
            } }
        end
        dialog = ButtonDialog:new{
            title = place.name,
            modal = true,
            buttons = {
                row(_("Rename"), function() self:rename_place(place.id) end),
                row(_("Remove place"), function() self:remove_place(place.id) end),
                row(_("Cancel")),
            },
        }
        UIManager:show(dialog)
    end

    -- The list (the Places button): Add a place here, then every place in
    -- reading order. A tap goes there, a hold offers Rename and Remove.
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
        for __, place in ipairs(Places.list(self.note)) do
            items[#items + 1] = {
                text = place.name,
                place = place,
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
            onMenuHold = function(__, item)
                if item.place then
                    UIManager:close(menu)
                    self:place_actions(item.place)
                end
                return true
            end,
        }
        UIManager:show(menu)
    end
end

return CanvasPlaces
