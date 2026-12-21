-- Where a page note's units lie on the reader's screen (page_point.lua):
-- the page a stroke belongs to, a screen point to the page and back
-- (PagePoint.view).
local T = require("helper")
local PagePoint = require("kobodraw.page_point")

-- A PDF page 300 points wide at zoom 1.5, its top left corner at (75, 20)
-- and all of it on screen; the note's page is 600 units wide, so a note
-- unit is 0.75 pixels.
local PLACE = { page = 3, zoom = 1.5, ox = 75, oy = 20, x = 75, y = 20, w = 450, h = 630 }
local PAGE = { w = 600, h = 840 }

T.case("a screen point to the page note's units and back", function()
    local px, py = PagePoint.view(PLACE, 300, PAGE):to_canvas(75, 20)
    T.near(px, 0, 1e-9, "the page's corner is 0")
    T.near(py, 0, 1e-9)
    px, py = PagePoint.view(PLACE, 300, PAGE):to_canvas(525, 650)
    T.near(px, 600, 1e-9, "the far corner is the page's size")
    T.near(py, 840, 1e-9)
    for _, p in ipairs({ { 100, 300 }, { 0, 0 }, { 599, 799 }, { 80.25, 33.5 } }) do
        local sx, sy = PagePoint.view(PLACE, 300, PAGE):to_screen(PagePoint.view(PLACE, 300, PAGE):to_canvas(p[1], p[2]))
        T.near(sx, p[1], 1e-9, "round trip")
        T.near(sy, p[2], 1e-9)
    end
    T.near(PagePoint.view(PLACE, 300, PAGE).scale, 0.75, 1e-12)
end)

T.case("zoomed in and scrolled: the page's corner off screen, the units the same", function()
    -- Zoom 3 with the page's corner 200 pixels left of and 500 above the
    -- screen: what shows is the rect (0, 0, 600, 800).
    local place = { page = 7, zoom = 3, ox = -200, oy = -500, x = 0, y = 0, w = 600, h = 800 }
    local px, py = PagePoint.view(place, 300, PAGE):to_canvas(0, 0)
    T.near(px, 200 / 1.5, 1e-9)
    T.near(py, 500 / 1.5, 1e-9)
end)

T.case("a flowing book's page is the view at zoom 1: screen pixels are its units", function()
    local place = { page = 12, zoom = 1, ox = 0, oy = 0, x = 0, y = 0, w = 1264, h = 1680 }
    local px, py = PagePoint.view(place, 1264, { w = 1264, h = 1680 }):to_canvas(640, 900)
    T.eq(px, 640)
    T.eq(py, 900)
end)

T.case("a stroke belongs to the page whose screen rect holds its first point", function()
    -- Continuous mode: two pages with a gap of 8 pixels between them.
    local places = {
        { page = 4, zoom = 1, ox = 0, oy = -300, x = 0, y = 0, w = 600, h = 500 },
        { page = 5, zoom = 1, ox = 0, oy = 508, x = 0, y = 508, w = 600, h = 292 },
    }
    T.eq(PagePoint.place_of(places, 300, 10).page, 4)
    T.eq(PagePoint.place_of(places, 300, 499).page, 4, "the last row of page 4")
    T.eq(PagePoint.place_of(places, 300, 500), nil, "the gap is no page")
    T.eq(PagePoint.place_of(places, 300, 508).page, 5)
    T.eq(PagePoint.place_of(places, 600, 600), nil, "right of the pages")
    T.eq(PagePoint.place_of({}, 1, 1), nil, "no page shows")
end)
