local T = require("helper")
local Crop = require("kobodraw.crop")

T.case("a dragged rectangle is ordered, rounded and kept on the screen", function()
    T.same(Crop.rect(300.4, 500, 100, 200.6, 1000, 1400), { x = 100, y = 201, w = 200, h = 299 })
    T.same(Crop.rect(-50, -10, 2000, 3000, 1000, 1400), { x = 0, y = 0, w = 1000, h = 1400 })
end)

T.case("a rectangle smaller than the minimum is no choice", function()
    T.eq(Crop.rect(10, 10, 10 + Crop.MIN - 1, 400, 1000, 1400), nil)
    T.eq(Crop.rect(10, 10, 400, 30, 1000, 1400), nil)
    T.truthy(Crop.rect(10, 10, 10 + Crop.MIN, 10 + Crop.MIN, 1000, 1400))
    -- Dragged off the screen it shrinks to what is left.
    T.eq(Crop.rect(990, 10, 1200, 400, 1000, 1400), nil)
end)

T.case("whole page and inside", function()
    local r = Crop.whole(1000, 1400)
    T.same(r, { x = 0, y = 0, w = 1000, h = 1400 })
    T.truthy(Crop.inside(r, 0, 0))
    T.falsy(Crop.inside(r, 1000, 10))
    T.falsy(Crop.inside(nil, 1, 1))
end)
