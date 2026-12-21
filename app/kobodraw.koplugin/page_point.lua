--[[
Where a page note's units lie on the reader's screen: the pure parts of
the ink painted over a page (page_overlay.lua) and of the ink written on
it (page_ink.lua). No KOReader requires, so the unit tests run it
(tests/test_page_point.lua).

A place is what PageOverlay.places gives for a page the reader shows:
{ page, zoom, ox, oy, x, y, w, h }, (ox, oy) the screen point of the
native page's top left corner and (x, y, w, h) the screen rect the page
is drawn into.
]]

local Geometry = require("kobodraw.geometry")

local PagePoint = {}

-- The viewport that maps a page note's units to the screen where its page
-- shows at `place`, unclipped: the page's top left corner at (ox, oy), at
-- the scale zoom * native page width / page.w (native_w is the page's
-- width in the document, page.w in the note). The one formula between a
-- page note and the reader's screen.
function PagePoint.view(place, native_w, page)
    local s = place.zoom * native_w / page.w
    return Geometry.Viewport.new(-place.ox / s, -place.oy / s, s)
end

-- A screen point to the page note's units, and back.
function PagePoint.to_page(place, native_w, page, sx, sy)
    return PagePoint.view(place, native_w, page):to_canvas(sx, sy)
end

function PagePoint.to_screen(place, native_w, page, px, py)
    return PagePoint.view(place, native_w, page):to_screen(px, py)
end

-- Of the places, the one whose screen rect holds the point, or nil: the
-- page a stroke starting there belongs to.
function PagePoint.place_of(places, sx, sy)
    for __, p in ipairs(places) do
        if sx >= p.x and sx < p.x + p.w and sy >= p.y and sy < p.y + p.h then
            return p
        end
    end
    return nil
end

return PagePoint
