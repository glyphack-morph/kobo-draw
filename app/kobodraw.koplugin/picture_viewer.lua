--[[
KOReader's image viewer with a row of Draw buttons above its own (Scale or
Original size, Rotate, Close), for a long press on a picture in a book
(main.lua). It shows the buttons from the start.

KOReader builds its row in ImageViewer:init as a local table, with no way
in. So after KOReader's init the button table is built again, with the
Draw row first and then KOReader's own rows as they were: the same button
ids, texts and callbacks, so update() still finds "scale" and "rotate" and
sets their texts. All of that is here and nowhere else.

When the row cannot be added (a KOReader whose viewer is built another
way), draw_row_failed is set, the viewer is left as KOReader made it and
not laid out yet, and the caller offers the Draw buttons in a dialog
instead (main.lua).
]]

local ImageViewer = require("ui/widget/imageviewer")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local PictureViewer = ImageViewer:extend{
    -- The Draw buttons, one row as ButtonTable takes it.
    draw_row = nil,
    draw_row_failed = false,
}

local function no_layout() end

function PictureViewer:init()
    -- KOReader's init lays the viewer out once, at its end. That waits
    -- until the Draw row is in, so the picture is scaled only once.
    self.update = no_layout
    local ok, err = pcall(ImageViewer.init, self)
    self.update = nil
    if not ok then
        error(err, 0)
    end
    local added, why = pcall(self.add_draw_row, self)
    if not added then
        logger.warn("kobodraw: cannot add the Draw buttons to KOReader's image viewer:", why)
        self.draw_row_failed = true
        return
    end
    self:update()
end

-- Builds the button table again with the Draw row above KOReader's rows.
-- Nothing changes when this fails.
function PictureViewer:add_draw_row()
    local ButtonTable = require("ui/widget/buttontable")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local Geom = require("ui/geometry")
    local theirs = self.button_table
    local rows = { self.draw_row }
    for __, row in ipairs(theirs.buttons) do
        rows[#rows + 1] = row
    end
    local mine = ButtonTable:new{
        width = theirs.width,
        buttons = rows,
        zero_sep = true,
        show_parent = self,
    }
    if not (mine:getButtonById("scale") and mine:getButtonById("rotate")) then
        error("KOReader's viewer has no scale and rotate buttons")
    end
    local container = CenterContainer:new{
        dimen = Geom:new{ w = self.width, h = mine:getSize().h },
        mine,
    }
    local old = self.button_container
    self.button_table, self.button_container = mine, container
    old:free()
end

-- Closes the viewer: shown, as its Close button does; never shown (after
-- draw_row_failed), by freeing what it took over, as closing does.
function PictureViewer:finish()
    if UIManager:isWidgetShown(self) then
        UIManager:close(self)
        return
    end
    local ok, err = pcall(self.onCloseWidget, self)
    if not ok then
        logger.warn("kobodraw: cannot free the picture viewer:", err)
    end
end

-- Shows a viewer whose Draw row could not be added as KOReader shows it
-- on a long press: with its own buttons, hidden until a tap.
function PictureViewer:show_plain()
    self.buttons_visible = false
    self:update()
    UIManager:show(self)
end

return PictureViewer
