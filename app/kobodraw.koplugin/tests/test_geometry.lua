local T = require("helper")
local G = require("kobodraw.geometry")

T.case("viewport screen to canvas and back", function()
    local v = G.Viewport.new(100, -50, 2)
    local cx, cy = v:to_canvas(40, 60)
    T.near(cx, 120); T.near(cy, -20)
    local sx, sy = v:to_screen(cx, cy)
    T.near(sx, 40); T.near(sy, 60)
end)

T.case("viewport matches excalidraw scroll terms", function()
    local v = G.Viewport.from_scroll(-100, 50, 2)
    T.near(v.x, 100); T.near(v.y, -50); T.near(v.scale, 2)
    -- A scene point p shows at (p + scroll) * zoom.
    local px, py = 130, 10
    local sx, sy = v:to_screen(px, py)
    T.near(sx, (px + -100) * 2); T.near(sy, (py + 50) * 2)
    local a, b, z = v:scroll()
    T.near(a, -100); T.near(b, 50); T.near(z, 2)
end)

T.case("zoom keeps the point under the finger", function()
    local v = G.Viewport.new(10, 20, 1)
    local before_x, before_y = v:to_canvas(300, 400)
    v:zoom_at(300, 400, 2.5)
    local after_x, after_y = v:to_canvas(300, 400)
    T.near(after_x, before_x, 1e-9); T.near(after_y, before_y, 1e-9)
    T.near(v.scale, 2.5)
end)

T.case("zoom to a scale: exactly that scale, the point under it kept", function()
    local v = G.Viewport.new(10, 20, 1)
    v:zoom_at(300, 400, 1.25)
    v:zoom_at(300, 400, 1.25)
    v:zoom_at(300, 400, 1.7)
    local before_x, before_y = v:to_canvas(300, 400)
    v:zoom_to(300, 400, 1)
    T.eq(v.scale, 1)
    local after_x, after_y = v:to_canvas(300, 400)
    T.near(after_x, before_x, 1e-9); T.near(after_y, before_y, 1e-9)
    v:zoom_to(0, 0, 1e6)
    T.eq(v.scale, G.MAX_SCALE)
end)

T.case("zoom is clamped", function()
    local v = G.Viewport.new(0, 0, 1)
    v:zoom_at(0, 0, 1000)
    T.eq(v.scale, G.MAX_SCALE)
    v:zoom_at(0, 0, 1e-9)
    T.eq(v.scale, G.MIN_SCALE)
end)

T.case("pinch from a start view moves and zooms", function()
    local start = G.Viewport.new(0, 0, 1)
    local v = start:copy()
    v:pinch_from(start, 100, 100, 150, 120, 2)
    local cx, cy = v:to_canvas(150, 120)
    T.near(cx, 100); T.near(cy, 100); T.near(v.scale, 2)
end)

T.case("pan follows the finger", function()
    local v = G.Viewport.new(0, 0, 2)
    v:pan_screen(20, -10)
    T.near(v.x, -10); T.near(v.y, 5)
end)

T.case("fit centres a box", function()
    local v = G.Viewport.new(0, 0, 1)
    v:fit({ 0, 0, 200, 100 }, 0, 56, 1000, 600, 0)
    T.near(v.scale, 5)
    local sx, sy = v:to_screen(100, 50)
    T.near(sx, 500); T.near(sy, 356)
end)

T.case("align rect grows to 16 and clamps", function()
    local x, y, w, h = G.align_rect(17, 33, 10, 10, 16, 1264, 1680)
    T.eq(x, 16); T.eq(y, 32); T.eq(w, 16); T.eq(h, 16)
    x, y, w, h = G.align_rect(-5, 1675, 20, 20, 16, 1264, 1680)
    T.eq(x, 0); T.eq(y, 1664); T.eq(w, 16); T.eq(h, 16)
    T.eq(G.align_rect(2000, 10, 5, 5, 16, 1264, 1680), nil)
end)

T.case("segment stamps cover both ends and reuse the buffer", function()
    local out = {}
    local n = G.segment_stamps(0, 0, 10, 0, 4, out)
    T.eq(out[1], -2); T.eq(out[2], -2)
    T.eq(out[2 * n - 1], 8); T.eq(out[2 * n], -2)
    -- Neighbouring stamps overlap: step is at most half the width.
    for i = 1, n - 1 do
        T.truthy(out[2 * i + 1] - out[2 * i - 1] <= 2)
    end
    local n2 = G.segment_stamps(5, 5, 5.2, 5.1, 4, out)
    T.eq(n2, 1)
end)

T.case("the last stamp sits on the end point", function()
    local out = {}
    local n = G.segment_stamps(0.4, 0.4, 7.9, 3.2, 3, out)
    T.eq(out[1], -1); T.eq(out[2], -1)
    T.eq(out[2 * n - 1], 6); T.eq(out[2 * n], 2)
end)

T.case("a continued segment skips its start and still reaches its end", function()
    local whole, rest = {}, {}
    local n = G.segment_stamps(0, 0, 10, 6, 4, whole)
    local m = G.segment_stamps(0, 0, 10, 6, 4, rest, true)
    T.eq(m, n - 1)
    for i = 1, 2 * m do
        T.eq(rest[i], whole[i + 2])
    end
    -- Both ends in one pixel: nothing new to paint.
    T.eq(G.segment_stamps(5, 5, 5.2, 5.1, 4, rest, true), 0)
    -- A step shorter than a pixel that crosses into the next one paints it.
    T.eq(G.segment_stamps(5.9, 5, 6.1, 5, 4, rest, true), 1)
    T.eq(rest[1], 4); T.eq(rest[2], 3)
end)

T.case("chained segments paint the same pixels as separate ones", function()
    local pts = { { 3, 4 }, { 9.5, 4.2 }, { 9.9, 4.4 }, { 20, 15 }, { 20, 15 }, { 12.3, 30.7 } }
    local function cover(continued)
        local seen, out = {}, {}
        for i = 2, #pts do
            local a, b = pts[i - 1], pts[i]
            local n = G.segment_stamps(a[1], a[2], b[1], b[2], 3, out, continued and i > 2)
            for k = 1, n do
                for dx = 0, 2 do
                    for dy = 0, 2 do
                        seen[(out[2 * k - 1] + dx) .. "," .. (out[2 * k] + dy)] = true
                    end
                end
            end
        end
        return seen
    end
    T.same(cover(true), cover(false))
end)

T.case("rotate touch matches gesture rotation", function()
    local x, y = G.rotate_touch(10, 20, 1, 1680, 1264)
    T.eq(x, 1660); T.eq(y, 10)
    x, y = G.rotate_touch(10, 20, 3, 1680, 1264)
    T.eq(x, 20); T.eq(y, 1254)
    x, y = G.rotate_touch(10, 20, 2, 1264, 1680)
    T.eq(x, 1254); T.eq(y, 1660)
    x, y = G.rotate_touch(10, 20, 0, 1264, 1680)
    T.eq(x, 10); T.eq(y, 20)
end)

T.case("point to segment distance", function()
    T.near(G.dist_sq_point_segment(5, 3, 0, 0, 10, 0), 9)
    T.near(G.dist_sq_point_segment(-3, 4, 0, 0, 10, 0), 25)
    T.near(G.dist_sq_point_segment(1, 1, 2, 2, 2, 2), 2)
end)

T.case("rect union and clip", function()
    local x, y, w, h = G.rect_union(0, 0, 10, 10, 20, 5, 5, 20)
    T.eq(x, 0); T.eq(y, 0); T.eq(w, 25); T.eq(h, 25)
    local ux, _, uw = G.rect_union(0, 0, 0, 0, 3, 4, 5, 6)
    T.eq(ux, 3); T.eq(uw, 5)
    x, y, w, h = G.rect_clip(0, 0, 10, 10, 5, 5, 10, 10)
    T.eq(x, 5); T.eq(y, 5); T.eq(w, 5); T.eq(h, 5)
    T.eq(G.rect_clip(0, 0, 1, 1, 5, 5, 1, 1), nil)
end)
