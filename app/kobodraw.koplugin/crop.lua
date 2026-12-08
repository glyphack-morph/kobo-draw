--[[
The arithmetic of the crop screen of "Draw: picture of this page": the
rectangle dragged over the page picture, in screen pixels.

No KOReader requires.
]]

local Crop = {}

-- A rectangle smaller than this on either side is taken as a slip, not a
-- choice.
Crop.MIN = 40

-- The rectangle between two corners, inside a screen of sw by sh pixels,
-- as { x, y, w, h } in whole pixels. Returns nil when it is smaller than
-- Crop.MIN on either side.
function Crop.rect(x0, y0, x1, y1, sw, sh)
    local function clamp(v, hi)
        return math.max(0, math.min(hi, math.floor(v + 0.5)))
    end
    local ax, bx = clamp(math.min(x0, x1), sw), clamp(math.max(x0, x1), sw)
    local ay, by = clamp(math.min(y0, y1), sh), clamp(math.max(y0, y1), sh)
    if bx - ax < Crop.MIN or by - ay < Crop.MIN then
        return nil
    end
    return { x = ax, y = ay, w = bx - ax, h = by - ay }
end

-- The whole screen as a rectangle.
function Crop.whole(sw, sh)
    return { x = 0, y = 0, w = sw, h = sh }
end

-- True when the point lies in the rectangle `r` ({ x, y, w, h }).
function Crop.inside(r, x, y)
    return r ~= nil and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h
end

return Crop
