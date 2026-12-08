--[[
The crop screen of "Draw: picture of this page": shows a picture of the
page and lets the reader drag a rectangle over the part to keep, with the
pen or a finger. Whole page keeps all of it, Cancel leaves.

A full screen widget over the reader. The rectangle arithmetic is in
crop.lua.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local _ = require("gettext")

local Crop = require("kobodraw.crop")

local Screen = Device.screen

-- Width of the rectangle's black outline and the white line inside it,
-- in pixels.
local OUTLINE = 4
local INNER = 2

local CropScreen = InputContainer:extend{
    -- The picture of the page: a BlitBuffer of the screen's size. The
    -- crop screen does not free it.
    picture = nil,
    -- Called with the chosen rectangle { x, y, w, h }. The crop screen
    -- stays open; call clear() to drag again or close it.
    on_rect = nil,
    -- Called after Cancel closed the crop screen.
    on_cancel = nil,
    covers_fullscreen = true,
}

function CropScreen:init()
    self.sw, self.sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.sw, h = self.sh }
    local range = self.dimen
    self.ges_events = {
        CropTouch = { GestureRange:new{ ges = "touch", range = range } },
        CropPan = { GestureRange:new{ ges = "pan", range = range } },
        CropRelease = { GestureRange:new{ ges = "pan_release", range = range } },
        CropSwipe = { GestureRange:new{ ges = "swipe", range = range } },
        CropTap = { GestureRange:new{ ges = "tap", range = range } },
    }
    local buttons = ButtonTable:new{
        width = self.sw - 2 * Size.padding.default,
        buttons = {
            {
                {
                    text = _("Whole page"),
                    callback = function() self:choose(Crop.whole(self.sw, self.sh)) end,
                },
                {
                    text = _("Cancel"),
                    callback = function() self:cancel() end,
                },
            },
        },
    }
    self.bar = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        padding = Size.padding.default,
        VerticalGroup:new{
            align = "center",
            TextWidget:new{
                text = _("Drag over the part of the page to keep"),
                face = Font:getFace("cfont", 20),
            },
            buttons,
        },
    }
    self.bar_h = self.bar:getSize().h
    -- The bar is the only child, so its buttons get taps first.
    self[1] = self.bar
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    self.rect = nil
end

function CropScreen:paintTo(bb, x, y)
    bb:blitFrom(self.picture, x, y, 0, 0, self.sw, self.sh)
    local r = self.rect
    if r then
        bb:paintBorder(x + r.x, y + r.y, r.w, r.h, OUTLINE, Blitbuffer.COLOR_BLACK)
        if r.w > 2 * OUTLINE + 2 * INNER and r.h > 2 * OUTLINE + 2 * INNER then
            bb:paintBorder(x + r.x + OUTLINE, y + r.y + OUTLINE, r.w - 2 * OUTLINE, r.h - 2 * OUTLINE,
                INNER, Blitbuffer.COLOR_WHITE)
        end
    end
    self.bar:paintTo(bb, x, y + self.sh - self.bar_h)
end

-- Shows a new rectangle, refreshing only the part of the screen that
-- changed.
function CropScreen:set_rect(r)
    local old = self.rect
    self.rect = r
    local box
    for __, b in ipairs({ old, r }) do
        if b then
            local g = Geom:new{ x = b.x, y = b.y, w = b.w, h = b.h }
            box = box and box:combine(g) or g
        end
    end
    if box then
        UIManager:setDirty(self, function() return "fast", box end)
    end
end

-- Takes the rectangle away, so a new one can be dragged.
function CropScreen:clear()
    self:set_rect(nil)
end

function CropScreen:on_bar(pos)
    return pos.y >= self.sh - self.bar_h
end

function CropScreen:onCropTouch(__, ges)
    return not self:on_bar(ges.pos)
end

function CropScreen:onCropPan(__, ges)
    local from = ges.start_pos
    if not from or self:on_bar(from) then
        return false
    end
    self:set_rect(Crop.rect(from.x, from.y, ges.pos.x, ges.pos.y, self.sw, self.sh))
    return true
end

function CropScreen:onCropRelease(__, ges)
    if self.rect then
        self:choose(self.rect)
    end
    return true
end

function CropScreen:onCropSwipe(__, ges)
    if self:on_bar(ges.pos) or not ges.end_pos then
        return false
    end
    local r = Crop.rect(ges.pos.x, ges.pos.y, ges.end_pos.x, ges.end_pos.y, self.sw, self.sh)
    if r then
        self:set_rect(r)
        self:choose(r)
    end
    return true
end

-- Taps on the page do nothing; taps on the buttons reach them first.
function CropScreen:onCropTap()
    return true
end

function CropScreen:choose(r)
    if self.on_rect then
        self.on_rect(r)
    end
end

function CropScreen:cancel()
    UIManager:close(self)
    if self.on_cancel then
        self.on_cancel()
    end
end

function CropScreen:onShow()
    UIManager:setDirty(self, "full")
end

function CropScreen:onCloseWidget()
    UIManager:setDirty(nil, "full")
end

-- The back key leaves, as Cancel does.
function CropScreen:onClose()
    self:cancel()
    return true
end

return CropScreen
