-- The guard against taps on buttons KOReader never painted
-- (unpainted_taps.lua), on stand-ins for Button and IconButton: their tap
-- handlers with the parts that get a place on screen at the first paint.
local T = require("helper")

local taps = {}
local Button = {}
function Button:onTapSelectButton() taps[#taps + 1] = self.id return true end
local IconButton = {}
function IconButton:onTapIconButton() taps[#taps + 1] = self.id return true end

local names = { "ui/widget/button", "ui/widget/iconbutton", "kobodraw.unpainted_taps" }
local before = {}
for _, n in ipairs(names) do before[n] = package.loaded[n] end
package.loaded["ui/widget/button"] = Button
package.loaded["ui/widget/iconbutton"] = IconButton
package.loaded["kobodraw.unpainted_taps"] = nil
local UnpaintedTaps = require("kobodraw.unpainted_taps")
UnpaintedTaps.install()
UnpaintedTaps.install()

local function button(id, painted)
    return setmetatable({ id = id, { dimen = painted and { x = 10, y = 20 } or nil } }, { __index = Button })
end
local function icon(id, painted)
    return setmetatable({ id = id, image = { dimen = painted and { x = 10, y = 20 } or nil } }, { __index = IconButton })
end

T.case("a tap on a button never painted is taken and does nothing", function()
    taps = {}
    T.eq(button("b", false):onTapSelectButton(), true, "the tap went on to the widgets under it")
    T.eq(icon("i", false):onTapIconButton(), true)
    T.eq(#taps, 0, "the button's own tap ran")
end)

T.case("a tap on a painted button does what KOReader does, once", function()
    taps = {}
    T.eq(button("b", true):onTapSelectButton(), true)
    T.eq(icon("i", true):onTapIconButton(), true)
    T.eq(table.concat(taps, " "), "b i", "a tap was lost or ran twice")
end)

for _, n in ipairs(names) do package.loaded[n] = before[n] end
