local T = require("helper")
local Images = require("kobodraw.images")
local Geometry = require("kobodraw.geometry")

-- A fake BlitBuffer that records what is done to it.
local function fake_bb(w, h, kind)
    local bb = { w = w, h = h, kind = kind or "rgb32", blits = {}, freed = false, fills = {} }
    function bb:getWidth() return self.w end
    function bb:getHeight() return self.h end
    function bb:getType() return self.kind end
    function bb:getBpp() return 32 end
    function bb:free() self.freed = true end
    function bb:paintRect(x, y, pw, ph, c) self.fills[#self.fills + 1] = { x, y, pw, ph, c } end
    function bb:blitFrom(src, dx, dy, ox, oy, bw, bh)
        self.blits[#self.blits + 1] = { src = src, dx = dx, dy = dy, ox = ox, oy = oy, w = bw, h = bh }
    end
    bb.alphablitFrom = bb.blitFrom
    return bb
end

-- A fake renderer: the clip rect, fills recorded and a colour cache.
local function fake_renderer(x, y, w, h)
    local r = { cx = x, cy = y, cw = w, ch = h, fills = {}, rough = false }
    function r:color(hex) return hex end
    function r:fill(_, fx, fy, fw, fh, c) self.fills[#self.fills + 1] = { fx, fy, fw, fh, c } end
    return r
end

local function painter(files, extra)
    local log = { decoded = 0, scaled = {}, missing = {} }
    local opts = {
        file_path = function(id) return files[id] and ("/p/" .. id) or nil end,
        read = function(path) return files[path:match("/p/(.*)")] end,
        decode = function(data)
            log.decoded = log.decoded + 1
            local w, h = data:match("(%d+)x(%d+)")
            if not w then return nil end
            return fake_bb(tonumber(w), tonumber(h), "rgba")
        end,
        scale = function(bb, w, h)
            log.scaled[#log.scaled + 1] = { w, h }
            return fake_bb(w, h, "rgba")
        end,
        new_bb = function(w, h, kind) return fake_bb(w, h, kind) end,
        white = "white",
        screen_w = 100, screen_h = 100,
        on_missing = function(id) log.missing[#log.missing + 1] = id end,
    }
    for k, v in pairs(extra or {}) do opts[k] = v end
    return Images.new(opts), log
end

local function image(id, file, x, y, w, h)
    return { id = id, type = "image", fileId = file, x = x, y = y, width = w, height = h }
end

T.case("a picture is decoded once and scaled once per zoom", function()
    local images, log = painter({ f1 = "200x100" })
    local canvas = fake_bb(100, 100, "canvas")
    local view = Geometry.Viewport.new(0, 0, 1)
    local el = image("i1", "f1", 10, 20, 40, 20)
    images:draw(canvas, el, view, fake_renderer(0, 0, 100, 100))
    images:draw(canvas, el, view, fake_renderer(0, 0, 100, 100))
    T.eq(log.decoded, 1)
    T.eq(#log.scaled, 1)
    T.eq(log.scaled[1][1], 40)
    T.eq(log.scaled[1][2], 20)
    local b = canvas.blits[2]
    T.eq(b.dx, 10)
    T.eq(b.dy, 20)
    T.eq(b.w, 40)
    T.eq(b.h, 20)
    T.eq(b.src:getType(), "canvas")
    T.eq(b.src.fills[1][5], "white")
    images:draw(canvas, el, Geometry.Viewport.new(0, 0, 2), fake_renderer(0, 0, 100, 100))
    T.eq(log.decoded, 1)
    T.eq(#log.scaled, 2)
    T.eq(log.scaled[2][1], 80)
end)

T.case("only the part inside the clip rect is blitted", function()
    local images = painter({ f1 = "40x40" })
    local canvas = fake_bb(100, 100)
    local el = image("i1", "f1", 0, 0, 40, 40)
    images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), fake_renderer(30, 10, 50, 5))
    local b = canvas.blits[1]
    T.eq(b.dx, 30)
    T.eq(b.dy, 10)
    T.eq(b.ox, 30)
    T.eq(b.oy, 10)
    T.eq(b.w, 10)
    T.eq(b.h, 5)
    canvas.blits = {}
    images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), fake_renderer(60, 60, 10, 10))
    T.eq(#canvas.blits, 0)
end)

T.case("a picture larger than the screen is scaled only where it shows", function()
    local images, log = painter({ f1 = "1000x1000" })
    local canvas = fake_bb(100, 100)
    local el = image("i1", "f1", 0, 0, 1000, 1000)
    images:draw(canvas, el, Geometry.Viewport.new(200, 300, 1), fake_renderer(0, 0, 100, 100))
    T.eq(log.scaled[1][1], 100)
    T.eq(log.scaled[1][2], 100)
    local copy = images.copies.i1
    T.eq(copy.ox, 200)
    T.eq(copy.oy, 300)
    T.eq(canvas.blits[1].ox, 0)
end)

T.case("missing bytes draw an outline and are asked for once", function()
    local files = {}
    local images, log = painter(files)
    local canvas = fake_bb(100, 100)
    local r = fake_renderer(0, 0, 100, 100)
    local el = image("i1", "f1", 0, 0, 10, 10)
    images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), r)
    images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), r)
    T.eq(#canvas.blits, 0)
    T.eq(#r.fills, 8)
    T.eq(r.fills[1][5], Images.OUTLINE)
    T.eq(#log.missing, 1)
    T.truthy(images:is_missing("f1"))
    files.f1 = "10x10"
    images:forget("f1")
    images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), r)
    T.eq(#canvas.blits, 1)
end)

T.case("rough frames never scale: an outline stands in", function()
    local images, log = painter({ f1 = "10x10" })
    local canvas = fake_bb(100, 100)
    local el = image("i1", "f1", 0, 0, 10, 10)
    local r = fake_renderer(0, 0, 100, 100)
    r.rough = true
    images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), r)
    T.eq(log.decoded, 0)
    T.eq(#r.fills, 4)
    r.rough = false
    images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), r)
    r.rough = true
    images:draw(canvas, el, Geometry.Viewport.new(-5, 0, 1), r)
    T.eq(#log.scaled, 1)
    T.eq(#canvas.blits, 2)
    T.eq(canvas.blits[2].dx, 5)
end)

T.case("caches stay inside their budgets and free() frees all", function()
    local images = painter({ f1 = "10x10", f2 = "10x10" }, { decoded_budget = 500, copy_budget = 500 })
    local canvas = fake_bb(100, 100)
    local r = fake_renderer(0, 0, 100, 100)
    local view = Geometry.Viewport.new(0, 0, 1)
    images:draw(canvas, image("a", "f1", 0, 0, 10, 10), view, r)
    local first = images.decoded.f1.bb
    images:draw(canvas, image("b", "f2", 0, 0, 10, 10), view, r)
    T.eq(images.decoded.f1, nil)
    T.truthy(first.freed)
    T.eq(images.copies.a, nil)
    T.truthy(images.decoded_bytes <= 500)
    -- Counted for the picture speed test.
    T.eq(images.evicted_decoded, 1)
    T.eq(images.evicted_copies, 1)
    local last = images.copies.b.bb
    images:free()
    T.truthy(last.freed)
    T.eq(next(images.copies), nil)
end)

-- Stretching in rough frames, on buffers with memory (tests/fakebb.lua).

local FakeBB = require("fakebb")
local Stretch = require("kobodraw.stretch")

-- The value the fake scaler gives the pixel (x, y) of a copy.
local function cell(x, y)
    return x + 1000 * y + 1
end

-- A painter whose buffers have memory: the scaler fills a copy with
-- cell(x, y), so a stretched pixel tells where it came from.
local function memory_painter(files, extra)
    local log = { scaled = 0 }
    local function new_bb(w, h)
        local bb = FakeBB.new(w, h)
        bb.alphablitFrom = bb.blitFrom
        return bb
    end
    local opts = {
        file_path = function(id) return files[id] and ("/p/" .. id) or nil end,
        read = function(path) return files[path:match("/p/(.*)")] end,
        decode = function(data)
            local w, h = data:match("(%d+)x(%d+)")
            return new_bb(tonumber(w), tonumber(h))
        end,
        scale = function(_, w, h)
            log.scaled = log.scaled + 1
            local bb = new_bb(w, h)
            for y = 0, h - 1 do
                for x = 0, w - 1 do
                    bb.data[bb:index(x, y)] = cell(x, y)
                end
            end
            return bb
        end,
        new_bb = new_bb,
        white = FakeBB.color(0xFF, 0xFF, 0xFF),
        screen_w = 200, screen_h = 200,
    }
    for k, v in pairs(extra or {}) do opts[k] = v end
    return Images.new(opts), log
end

local WHITE = 0xFFFFFFFF

T.case("rough frames stretch the copy made at another zoom, nearest neighbour, only inside the clip", function()
    local images, log = memory_painter({ f1 = "40x20" })
    local canvas = FakeBB.new(200, 200)
    local el = image("i1", "f1", 10, 20, 40, 20)
    T.truthy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), fake_renderer(0, 0, 200, 200)))
    T.eq(log.scaled, 1)
    canvas:fill(WHITE)
    images:begin_gesture(1)
    images:begin_frame()
    local r = fake_renderer(0, 0, 70, 200)
    r.rough = true
    -- At zoom 2 the picture covers 20..100 by 40..80; the clip ends at 70.
    T.truthy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 2), r))
    images:end_frame()
    T.eq(log.scaled, 1, "nothing scaled")
    T.eq(#r.fills, 0, "no outline")
    for _, p in ipairs({ { 20, 40 }, { 21, 41 }, { 22, 42 }, { 69, 79 }, { 45, 60 } }) do
        local x, y = p[1], p[2]
        T.eq(canvas:pixel(x, y), cell(math.floor((x - 20) / 2), math.floor((y - 40) / 2)), x .. "," .. y)
    end
    T.eq(canvas:pixel(70, 50), WHITE, "outside the clip")
    T.eq(canvas:pixel(19, 50), WHITE, "outside the picture")
    T.eq(canvas:pixel(30, 80), WHITE, "below the picture")
    local s = images.stretching
    T.eq(s.n, 1)
    T.eq(s.outlines, 0)
    T.eq(s.frames, 1)
    T.falsy(s.off)
    images:end_gesture()
    T.eq(images.stretching, nil)
end)

T.case("an outline stands in without a gesture, with Safe painting, without a copy or for other buffers", function()
    local images, log = memory_painter({ f1 = "40x20", f2 = "40x20" })
    local canvas = FakeBB.new(200, 200)
    local el = image("i1", "f1", 0, 0, 40, 20)
    images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), fake_renderer(0, 0, 200, 200))
    local function rough_draw(e)
        local r = fake_renderer(0, 0, 200, 200)
        r.rough = true
        local painted = images:draw(canvas, e, Geometry.Viewport.new(0, 0, 2), r)
        return painted, #r.fills
    end
    -- No gesture begun.
    local painted, fills = rough_draw(el)
    T.falsy(painted)
    T.eq(fills, 4)
    images:begin_gesture(1)
    images:begin_frame()
    Stretch.safe = true
    painted, fills = rough_draw(el)
    Stretch.safe = false
    T.falsy(painted)
    T.eq(fills, 4)
    -- A picture never drawn has no copy.
    painted, fills = rough_draw(image("i2", "f2", 50, 0, 40, 20))
    T.falsy(painted)
    T.eq(fills, 4)
    -- A canvas of another type than the copy.
    local grey = FakeBB.new(200, 200, 0, 0, FakeBB.TYPE_BB8)
    local r = fake_renderer(0, 0, 200, 200)
    r.rough = true
    T.falsy(images:draw(grey, el, Geometry.Viewport.new(0, 0, 2), r))
    T.eq(#r.fills, 4)
    images:end_frame()
    T.eq(images.stretching.n, 0)
    T.eq(images.stretching.outlines, 3)
    T.eq(log.scaled, 1)
    -- Without a budget nothing is stretched.
    images:begin_gesture(0)
    images:begin_frame()
    T.falsy(rough_draw(el))
    images:end_frame()
    T.truthy(images.stretching.off)
end)

T.case("a frame that stretched longer than the budget stops the stretching for the rest of the gesture", function()
    local t = 0
    local images = memory_painter({ f1 = "40x20" }, { clock = function() t = t + 0.01; return t end })
    local canvas = FakeBB.new(200, 200)
    local el = image("i1", "f1", 0, 0, 40, 20)
    images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), fake_renderer(0, 0, 200, 200))
    images:begin_gesture(0.005)
    local s = images.stretching
    for frame = 1, 3 do
        images:begin_frame()
        local r = fake_renderer(0, 0, 200, 200)
        r.rough = true
        local painted = images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1 + frame / 10), r)
        images:end_frame()
        T.eq(painted, frame == 1, "frame " .. frame)
        T.eq(#r.fills, frame == 1 and 0 or 4)
        T.eq(s.n, frame == 1 and 1 or 0, "stretched in frame " .. frame)
        T.eq(s.outlines, frame == 1 and 0 or 1, "outlines in frame " .. frame)
        T.truthy(s.off, "off after frame " .. frame)
        if frame == 1 then
            T.near(s.spent * 1000, 10, 1e-6)
        end
    end
    T.eq(s.frames, 3)
    images:end_gesture()
    -- The next gesture stretches again.
    images:begin_gesture(0.005)
    images:begin_frame()
    local r = fake_renderer(0, 0, 200, 200)
    r.rough = true
    T.truthy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1.5), r))
end)

T.case("the time per pixel measured in a gesture keeps a frame inside its budget", function()
    local t = 0
    local images = memory_painter({ f1 = "50x50" }, { clock = function() t = t + 0.004; return t end })
    local canvas = FakeBB.new(200, 200)
    local els = { image("a", "f1", 0, 0, 50, 50), image("b", "f1", 50, 0, 50, 50), image("c", "f1", 0, 50, 50, 50) }
    for _, el in ipairs(els) do
        images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), fake_renderer(0, 0, 200, 200))
    end
    -- Each stretch of 100 x 100 pixels takes 4 ms; the budget is 10 ms.
    images:begin_gesture(0.01)
    images:begin_frame()
    local r = fake_renderer(0, 0, 200, 200)
    r.rough = true
    T.truthy(images:draw(canvas, els[1], Geometry.Viewport.new(0, 0, 2), r))
    T.truthy(images:draw(canvas, els[2], Geometry.Viewport.new(0, 0, 2), r))
    -- A third would end at 12 ms: the outline instead, and no more
    -- stretching in this gesture.
    T.falsy(images:draw(canvas, els[3], Geometry.Viewport.new(0, 0, 2), r))
    T.eq(#r.fills, 4)
    images:end_frame()
    local s = images.stretching
    T.eq(s.n, 2)
    T.near(s.spent * 1000, 8, 1e-6)
    T.truthy(s.off)
    T.eq(s.frames, 1)
end)

T.case("a copy of part of a large picture is stretched where it reaches, with the outline round all of it", function()
    local images = memory_painter({ f1 = "1000x1000" })
    local canvas = FakeBB.new(200, 200)
    local el = image("i1", "f1", 0, 0, 1000, 1000)
    images:draw(canvas, el, Geometry.Viewport.new(200, 300, 1), fake_renderer(0, 0, 200, 200))
    local copy = images.copies.i1
    T.eq(copy.ox, 200)
    T.eq(copy.w, 200)
    canvas:fill(WHITE)
    images:begin_gesture(1)
    images:begin_frame()
    local r = fake_renderer(0, 0, 200, 200)
    r.rough = true
    -- At zoom 0.5 from (100, 150) the picture starts at (-50, -75) and the
    -- copy's part lands at 50..150 by 75..175, each pixel taking the copy
    -- pixel under its centre.
    T.truthy(images:draw(canvas, el, Geometry.Viewport.new(100, 150, 0.5), r))
    images:end_frame()
    T.eq(#r.fills, 4, "the outline")
    T.eq(canvas:pixel(50, 75), cell(1, 1))
    T.eq(canvas:pixel(149, 174), cell(199, 199))
    T.eq(canvas:pixel(100, 100), cell(101, 51))
    T.eq(canvas:pixel(49, 100), WHITE)
    T.eq(canvas:pixel(150, 100), WHITE)
end)
