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

-- A fake renderer: the clip rect, fills and diagonals recorded and a
-- colour cache.
local function fake_renderer(x, y, w, h)
    local r = { cx = x, cy = y, cw = w, ch = h, fills = {}, diagonals = {}, polygons = {}, rough = false,
        boxes = false }
    function r:color(hex) return hex end
    function r:fill_polygon(_, flat, c)
        self.polygons[#self.polygons + 1] = { n = #flat, c = c }
    end
    function r:fill(_, fx, fy, fw, fh, c) self.fills[#self.fills + 1] = { fx, fy, fw, fh, c } end
    function r:diagonal(_, dx, dy, dw, dh, line, rising, c)
        self.diagonals[#self.diagonals + 1] = { dx, dy, dw, dh, line, rising, c }
    end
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

T.case("with boxes set a box stands in: white inside, black border and cross, nothing decoded or blitted", function()
    local images, log = painter({ f1 = "200x100" })
    local canvas = fake_bb(100, 100)
    local el = image("i1", "f1", 10, 20, 40, 20)
    local r = fake_renderer(0, 0, 100, 100)
    r.boxes = true
    T.falsy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), r), "no picture painted")
    T.eq(log.decoded, 0)
    T.eq(#log.scaled, 0)
    T.eq(#canvas.blits, 0)
    local line = Images.BOX_LINE
    T.eq(line, 2)
    T.same(r.fills, {
        { 10, 20, 40, 20, "#ffffff" },
        { 10, 20, 40, 2, "#000000" },
        { 10, 38, 40, 2, "#000000" },
        { 10, 20, 2, 20, "#000000" },
        { 48, 20, 2, 20, "#000000" },
    })
    T.same(r.diagonals, {
        { 10, 20, 40, 20, 2, false, "#000000" },
        { 10, 20, 40, 20, 2, true, "#000000" },
    })
    -- With its copy ready, rough as a pan's frames are, still the box.
    r.boxes = false
    T.truthy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), r))
    T.eq(#canvas.blits, 1)
    r.fills, r.diagonals = {}, {}
    r.boxes, r.rough = true, true
    images:begin_gesture(1)
    images:begin_frame()
    T.falsy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 2), r))
    T.eq(#canvas.blits, 1, "nothing blitted")
    T.eq(#log.scaled, 1, "nothing scaled")
    T.eq(images.stretching.n, 0, "nothing stretched")
    T.eq(images.stretching.outlines, 0, "no outline counted")
    T.same(r.fills[1], { 20, 40, 80, 40, "#ffffff" }, "the box at zoom 2")
    images:end_gesture()
end)

T.case("a box too small for its lines gets thinner ones and no cross; outside the clip nothing", function()
    local images = painter({ f1 = "10x10" })
    local canvas = fake_bb(100, 100)
    local r = fake_renderer(0, 0, 100, 100)
    r.boxes = true
    images:draw(canvas, image("i1", "f1", 10, 10, 6, 20), Geometry.Viewport.new(0, 0, 1), r)
    T.eq(#r.fills, 5)
    T.eq(r.fills[2][4], 1, "one pixel lines")
    T.eq(#r.diagonals, 2, "a cross of one pixel lines")
    T.eq(r.diagonals[1][5], 1)
    r.fills, r.diagonals = {}, {}
    images:draw(canvas, image("i0", "f1", 10, 10, 4, 20), Geometry.Viewport.new(0, 0, 1), r)
    T.eq(r.fills[2][4], 1, "one pixel lines")
    T.eq(#r.diagonals, 0, "no cross in a box 4 pixels wide")
    r.fills = {}
    images:draw(canvas, image("i2", "f1", 10, 10, 8, 8), Geometry.Viewport.new(0, 0, 1), r)
    T.eq(r.fills[2][4], 2, "two pixel lines from 8 pixels on")
    T.eq(#r.diagonals, 0, "no cross in an 8 pixel box")
    r.fills = {}
    images:draw(canvas, image("i3", "f1", 10, 10, 9, 9), Geometry.Viewport.new(0, 0, 1), r)
    T.eq(#r.diagonals, 2, "a cross from 9 pixels on")
    r.fills, r.diagonals = {}, {}
    local clip = fake_renderer(60, 60, 10, 10)
    clip.boxes = true
    images:draw(canvas, image("i4", "f1", 0, 0, 40, 40), Geometry.Viewport.new(0, 0, 1), clip)
    T.eq(#clip.fills, 0)
    T.eq(#clip.diagonals, 0)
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

-- Stored copies (stored_copy.lua), with the disk faked: `disk` maps a
-- copy's path to { bb, pw, ph, order }.

local function copy_painter(files, disk, extra)
    local log = { wanted = {}, reads = 0, writes = 0 }
    local opts = {
        copy_path = function(id) return "/c/" .. id end,
        want_copy = function(id) log.wanted[#log.wanted + 1] = id end,
        write_file = function() return true end,
        order = "bgr",
        read_copy = function(path, sw, sh, order, new_bb)
            log.reads = log.reads + 1
            local c = disk[path]
            if not (c and c.order == order) then
                return nil
            end
            local w, h = require("kobodraw.stored_copy").size(c.pw, c.ph, sw, sh)
            if w ~= c.bb.w or h ~= c.bb.h then
                return nil
            end
            local bb = new_bb(c.bb.w, c.bb.h, c.bb.kind)
            bb.from_disk = true
            return bb
        end,
        write_copy = function(path, bb, pw, ph, order, write_file)
            log.writes = log.writes + 1
            if not write_file(path, "data") then
                return nil
            end
            disk[path] = { bb = bb, pw = pw, ph = ph, order = order }
            return 1234
        end,
    }
    for k, v in pairs(extra or {}) do opts[k] = v end
    local images, plog = painter(files, opts)
    log.decoded, log.scaled, log.missing = function() return plog.decoded end, plog.scaled, plog.missing
    return images, log
end

T.case("a picture larger than the screen asks for its stored copy once, which then stands in for it", function()
    local disk = {}
    -- On the 100 x 100 test screen a 300 x 150 picture shrinks to 100 x 50.
    local images, log = copy_painter({ f1 = "300x150", f2 = "80x60" }, disk)
    local canvas = fake_bb(100, 100, "canvas")
    local view = Geometry.Viewport.new(0, 0, 1)
    images:draw(canvas, image("a", "f1", 0, 0, 60, 30), view, fake_renderer(0, 0, 100, 100))
    images:draw(canvas, image("b", "f2", 0, 40, 40, 30), view, fake_renderer(0, 0, 100, 100))
    T.eq(log.decoded(), 2)
    T.same(log.wanted, { "f1" }, "only the large picture")
    T.eq(log.reads, 2)
    local original = images.decoded.f1.bb
    T.truthy(images.decoded.f1.wants_copy)
    -- Made later, while the pen is away.
    local written, w, h = images:save_copy("f1")
    T.eq(written, 1234)
    T.eq(w, 100)
    T.eq(h, 50)
    T.truthy(original.freed, "the original is freed")
    local entry = images.decoded.f1
    T.eq(entry.bb:getWidth(), 100)
    T.falsy(entry.wants_copy)
    T.eq(images.decoded_bytes, 100 * 50 * 4 + 80 * 60 * 4)
    T.same(log.scaled[#log.scaled], { 100, 50 })
    local c = disk["/c/f1"]
    T.eq(c.pw, 300)
    T.eq(c.ph, 150)
    T.eq(c.order, "bgr")
    -- Asked again, or for the small picture: nothing to do.
    T.eq(images:save_copy("f1"), nil)
    T.eq(images:save_copy("f2"), nil)
    T.eq(log.writes, 1)
    -- The next time the note opens the copy loads instead of the decode,
    -- and the scaled copy is made from its 100 x 50 pixels.
    local again, log2 = copy_painter({ f1 = "300x150" }, disk)
    local scaled_from
    local scale = again.scale
    again.scale = function(bb, sw, sh)
        scaled_from = bb
        return scale(bb, sw, sh)
    end
    again:draw(canvas, image("a", "f1", 0, 0, 60, 30), view, fake_renderer(0, 0, 100, 100))
    T.eq(log2.decoded(), 0)
    T.eq(#log2.wanted, 0)
    T.truthy(scaled_from.from_disk)
    T.eq(again:save_copy("f1"), nil, "nothing to make")
    again:free()
    images:free()
end)

T.case("a broken or foreign stored copy is ignored: the original is decoded and the copy made again", function()
    local disk = {}
    local images, log = copy_painter({ f1 = "300x150" }, disk)
    -- A copy for another pixel order, as a broken one reads: nothing.
    disk["/c/f1"] = { bb = fake_bb(100, 50), pw = 300, ph = 150, order = "rgb" }
    local canvas = fake_bb(100, 100, "canvas")
    images:draw(canvas, image("a", "f1", 0, 0, 60, 30), Geometry.Viewport.new(0, 0, 1), fake_renderer(0, 0, 100, 100))
    T.eq(log.decoded(), 1)
    T.same(log.wanted, { "f1" })
    T.eq(images:save_copy("f1"), 1234)
    T.eq(disk["/c/f1"].order, "bgr")
    -- A write that fails leaves the copy in the cache all the same and
    -- the next open tries again.
    local disk2 = {}
    local failing, flog = copy_painter({ f1 = "300x150" }, disk2, { write_file = function() return false end })
    failing:draw(canvas, image("a", "f1", 0, 0, 60, 30), Geometry.Viewport.new(0, 0, 1), fake_renderer(0, 0, 100, 100))
    T.eq(failing:save_copy("f1"), nil)
    T.eq(flog.writes, 1)
    T.eq(failing.decoded.f1.bb:getWidth(), 100)
    T.eq(next(disk2), nil)
end)

T.case("a stored copy without its original counts as missing", function()
    local disk = { ["/c/f1"] = { bb = fake_bb(100, 50), pw = 300, ph = 150, order = "bgr" } }
    local images, log = copy_painter({}, disk)
    local r = fake_renderer(0, 0, 100, 100)
    T.falsy(images:draw(fake_bb(100, 100), image("a", "f1", 0, 0, 60, 30), Geometry.Viewport.new(0, 0, 1), r))
    T.eq(log.reads, 0)
    T.same(log.missing, { "f1" })
    T.eq(#r.fills, 4, "an outline")
end)

T.case("a picture that arrives undrawn gets its copy from its file, once", function()
    local ImageFiles = require("kobodraw.image_files")
    local Fakes = require("fakes")
    local disk = {}
    local big, small = Fakes.png(300, 150), Fakes.png(80, 60)
    local images, log = copy_painter({ f1 = big, f2 = small }, disk, {
        decode = function(data)
            local _, _, w, h = ImageFiles.sniff(data)
            return fake_bb(w, h, "rgb")
        end,
    })
    T.eq(images:save_copy("f2"), nil, "small enough")
    T.eq(images:save_copy("f1"), 1234)
    T.eq(disk["/c/f1"].bb:getWidth(), 100)
    T.eq(images.decoded.f1.bb:getWidth(), 100, "kept for drawing")
    T.eq(images:save_copy("gone"), nil, "no bytes")
    T.eq(#log.wanted, 0)
end)

T.case("a stored copy is made in steps: decode, scale, write", function()
    local ImageFiles = require("kobodraw.image_files")
    local Fakes = require("fakes")
    local disk = {}
    local images, log = copy_painter({ f1 = Fakes.png(300, 150), f2 = Fakes.png(300, 150) }, disk, {
        decode = function(data)
            local _, _, w, h = ImageFiles.sniff(data)
            return fake_bb(w, h, "rgb")
        end,
    })
    T.eq(images:copy_step("f1"), false, "decoded")
    local original = images.decoded.f1.bb
    T.eq(original:getWidth(), 300)
    T.truthy(images.decoded.f1.wants_copy)
    T.eq(#log.scaled, 0)
    T.eq(images:copy_step("f1"), false, "scaled")
    T.same(log.scaled[1], { 100, 50 })
    T.eq(log.writes, 0)
    local done, written, w, h = images:copy_step("f1")
    T.eq(done, true)
    T.eq(written, 1234)
    T.eq(w, 100)
    T.eq(h, 50)
    T.truthy(original.freed)
    T.eq(images.decoded.f1.bb:getWidth(), 100)
    T.eq(images:copy_step("f1"), nil, "nothing more")
    -- The picture forgotten between steps (its bytes came again): the
    -- scaled copy is freed and nothing is written.
    images:copy_step("f2")
    images:copy_step("f2")
    local small = images.making.f2.bb
    images:forget("f2")
    T.truthy(small.freed)
    T.eq(log.writes, 1)
    -- Evicted between the scale and the write: the copy still goes in.
    images:copy_step("f2")
    images:copy_step("f2")
    images.decoded.f2.bb:free()
    images.decoded_bytes = images.decoded_bytes - images.decoded.f2.bytes
    images.decoded.f2 = nil
    T.eq(images:copy_step("f2"), true)
    T.eq(images.decoded.f2.bb:getWidth(), 100)
    T.eq(log.writes, 2)
    -- Closed between the scale and the write: free() frees it.
    images:forget("f1")
    images:copy_step("f1")
    images:copy_step("f1")
    local pending = images.making.f1.bb
    images:free()
    T.truthy(pending.freed)
    T.eq(next(images.making), nil)
    T.eq(log.writes, 2)
end)

T.case("without copy_path nothing is stored, as in shares and the speed test's own painters", function()
    local images = painter({ f1 = "300x150" })
    images:draw(fake_bb(100, 100), image("a", "f1", 0, 0, 60, 30), Geometry.Viewport.new(0, 0, 1),
        fake_renderer(0, 0, 100, 100))
    T.falsy(images.decoded.f1.wants_copy)
    T.eq(images:save_copy("f1"), nil)
end)

-- Zoomed in past a picture's own pixels, its copy is stretched from it.

local function cell_painter(files, extra)
    local images, log = memory_painter(files, extra)
    local new_bb = images.new_bb
    images.new_bb = function(w, h, t)
        local bb = new_bb(w, h, t)
        bb.free = function() end
        return bb
    end
    images.decode = function(data)
        local w, h = data:match("(%d+)x(%d+)")
        local bb = images.new_bb(tonumber(w), tonumber(h))
        for y = 0, bb.h - 1 do
            for x = 0, bb.w - 1 do
                bb.data[bb:index(x, y)] = cell(x, y)
            end
        end
        return bb
    end
    return images, log
end

T.case("zoomed in past its pixels a picture is enlarged with nearest neighbour, not scaled", function()
    local images, log = cell_painter({ f1 = "40x20" }, { enlarge = true })
    local canvas = FakeBB.new(200, 200)
    local el = image("i1", "f1", 0, 0, 40, 20)
    -- Zoom 2.5: 100 x 50, each pixel the source pixel under its centre.
    T.truthy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 2.5), fake_renderer(0, 0, 200, 200)))
    T.eq(log.scaled, 0)
    T.truthy(images.copies.i1.enlarged)
    for _, p in ipairs({ { 0, 0 }, { 1, 1 }, { 2, 2 }, { 3, 4 }, { 99, 49 }, { 57, 23 } }) do
        local x, y = p[1], p[2]
        T.eq(canvas:pixel(x, y), cell(math.floor((x + 0.5) * 0.4), math.floor((y + 0.5) * 0.4)), x .. "," .. y)
    end
    -- At 1x, even placed larger than its pixels, the scaler makes it.
    local big = image("i2", "f1", 0, 100, 80, 40)
    images:draw(canvas, big, Geometry.Viewport.new(0, 0, 1), fake_renderer(0, 0, 200, 200))
    T.eq(log.scaled, 1)
    T.falsy(images.copies.i2.enlarged)
    -- Zoomed in but still smaller than its pixels: the scaler.
    local small = image("i3", "f1", 0, 0, 10, 5)
    images:draw(canvas, small, Geometry.Viewport.new(0, 0, 2), fake_renderer(0, 0, 200, 200))
    T.eq(log.scaled, 2)
    -- With Safe painting the scaler makes it too.
    Stretch.safe = true
    local ok, err = pcall(function()
        images:draw(canvas, image("i4", "f1", 0, 0, 40, 20), Geometry.Viewport.new(0, 0, 3), fake_renderer(0, 0, 200, 200))
    end)
    Stretch.safe = false
    assert(ok, err)
    T.eq(log.scaled, 3)
    T.falsy(images.copies.i4.enlarged)
    -- Without opts.enlarge (shares) as before.
    local plain, plog = cell_painter({ f1 = "40x20" })
    plain:draw(canvas, el, Geometry.Viewport.new(0, 0, 2.5), fake_renderer(0, 0, 200, 200))
    T.eq(plog.scaled, 1)
end)

T.case("an enlarged copy of the part on screen takes the pixels the whole picture puts there", function()
    local images, log = cell_painter({ f1 = "40x20" }, { enlarge = true })
    local canvas = FakeBB.new(200, 200)
    -- At zoom 8 the picture is 320 x 160, larger than the 200 x 200 screen
    -- holds, and starts 160 pixels left of it: the copy holds 160..319.
    local el = image("i1", "f1", 0, 0, 40, 20)
    T.truthy(images:draw(canvas, el, Geometry.Viewport.new(20, 0, 8), fake_renderer(0, 0, 200, 200)))
    T.eq(log.scaled, 0)
    local copy = images.copies.i1
    T.eq(copy.ox, 160)
    T.eq(copy.w, 160)
    for _, p in ipairs({ { 0, 0 }, { 7, 7 }, { 8, 8 }, { 159, 159 }, { 83, 41 } }) do
        local x, y = p[1], p[2]
        T.eq(canvas:pixel(x, y), cell(20 + math.floor(x / 8), math.floor(y / 8)), x .. "," .. y)
    end
    T.eq(canvas:pixel(160, 10), WHITE, "right of the picture")
end)

-- Turned pictures (Excalidraw's angle).

T.case("Stretch.turned maps each pixel onto the source through the affine map, only inside it, at 8, 24 and 32 bits", function()
    local ffi = require("ffi")
    local function raw(w, h, bytes)
        -- A row one byte longer than its pixels at 24 bits, as strides may be.
        local stride = w * bytes + (bytes == 3 and 1 or 0)
        local data = ffi.new("uint8_t[?]", stride * h)
        return { data = data, stride = stride,
            getWidth = function() return w end, getHeight = function() return h end,
            getBpp = function() return bytes * 8 end }
    end
    local function byte_at(bb, bytes, x, y, k)
        return bb.data[y * bb.stride + x * bytes + k]
    end
    for _, bytes in ipairs({ 1, 3, 4 }) do
        local src, dst = raw(23, 11, bytes), raw(60, 50, bytes)
        for y = 0, 10 do
            for x = 0, 22 do
                for k = 0, bytes - 1 do
                    src.data[y * src.stride + x * bytes + k] = (x * 7 + y * 31 + k * 3) % 250 + 1
                end
            end
        end
        ffi.fill(dst.data, dst.stride * 50, 0)
        -- Turned by 0.3 and shrunk to 0.8 of a source pixel per pixel.
        local c, s, k = math.cos(0.3) * 0.8, math.sin(0.3) * 0.8, 0.8
        local u0, v0 = -5.3, 3.7
        local n = Stretch.turned(dst, 5, 4, 55, 45, src, u0, c, s, v0, -s, c)
        -- Positions step in 1/65536 of a pixel, so one within a hundredth
        -- of a pixel edge may land on either side of it.
        local function matches(x, y, u, v)
            for _, du in ipairs({ -0.01, 0.01 }) do
                for _, dv in ipairs({ -0.01, 0.01 }) do
                    local fu, fv = math.floor(u + du), math.floor(v + dv)
                    local same = true
                    for b = 0, bytes - 1 do
                        local want = 0
                        if x >= 5 and x < 55 and y >= 4 and y < 45 and fu >= 0 and fu < 23 and fv >= 0 and fv < 11 then
                            want = byte_at(src, bytes, fu, fv, b)
                        end
                        same = same and byte_at(dst, bytes, x, y, b) == want
                    end
                    if same then
                        return true
                    end
                end
            end
            return false
        end
        local inside = 0
        for y = 0, 49 do
            for x = 0, 59 do
                local u = u0 + c * (x + 0.5) + s * (y + 0.5)
                local v = v0 - s * (x + 0.5) + c * (y + 0.5)
                if not matches(x, y, u, v) then
                    error(string.format("%d bytes: pixel %d,%d (source %.3f, %.3f)", bytes, x, y, u, v))
                end
                if byte_at(dst, bytes, x, y, 0) ~= 0 then
                    inside = inside + 1
                end
            end
        end
        T.eq(n, inside, bytes .. " bytes: the pixels written")
        T.truthy(inside > 100 / k, "a fair share of the rect")
    end
end)

T.case("a turned picture is drawn from its upright copy, each pixel taking the copy pixel it turns back onto", function()
    local images, log = memory_painter({ f1 = "40x20" })
    local canvas = FakeBB.new(200, 200)
    -- 40 by 20 at (50, 50), a quarter turned around (70, 60): it shows from
    -- x 60 to 80 and from y 40 to 80. The clip ends at x 75.
    local el = image("i1", "f1", 50, 50, 40, 20)
    el.angle = math.pi / 2
    local c, s = math.cos(el.angle), math.sin(el.angle)
    T.truthy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), fake_renderer(0, 0, 75, 200)))
    T.eq(log.scaled, 1)
    local copy = images.copies.i1
    T.same({ copy.W, copy.H, copy.w, copy.h }, { 40, 20, 40, 20 }, "the copy is upright, as for any picture")
    local function want(x, y, cx, cy, k, W, H)
        local dx, dy = x + 0.5 - cx, y + 0.5 - cy
        local u, v = W / 2 + c * dx + s * dy, H / 2 - s * dx + c * dy
        if u < 0 or u >= W or v < 0 or v >= H then
            return WHITE
        end
        return cell(math.floor(u * k), math.floor(v * k))
    end
    for y = 30, 90 do
        for x = 40, 100 do
            local w = x < 75 and want(x, y, 70, 60, 1, 40, 20) or WHITE
            if canvas:pixel(x, y) ~= w then
                error(string.format("pixel %d,%d is %x, want %x", x, y, canvas:pixel(x, y), w))
            end
        end
    end
    T.eq(canvas:pixel(55, 60), WHITE, "nothing where its left end was upright")
    T.truthy(canvas:pixel(70, 45) ~= WHITE, "it shows where it turned to")
    -- A rough frame at zoom 2 stretches that copy, turned.
    canvas:fill(WHITE)
    images:begin_gesture(1)
    images:begin_frame()
    local r = fake_renderer(0, 0, 200, 200)
    r.rough = true
    T.truthy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 2), r))
    images:end_frame()
    T.eq(log.scaled, 1, "nothing scaled")
    T.eq(images.stretching.n, 1)
    T.eq(#r.polygons, 0, "no outline")
    for y = 70, 170, 3 do
        for x = 110, 170, 3 do
            T.eq(canvas:pixel(x, y), want(x, y, 140, 120, 0.5, 80, 40), x .. "," .. y)
        end
    end
    images:end_gesture()
end)

T.case("a turned picture's box and outline are turned polygons; with Safe painting the outline stands in", function()
    local images = memory_painter({ f1 = "40x20" })
    local canvas = FakeBB.new(200, 200)
    local el = image("i1", "f1", 50, 50, 40, 20)
    el.angle = 0.4
    local r = fake_renderer(0, 0, 200, 200)
    r.boxes = true
    T.falsy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), r))
    T.eq(#r.fills, 0, "no upright fill")
    T.eq(#r.diagonals, 0, "no upright diagonal")
    T.eq(#r.polygons, 4, "white inside, the border ring and two diagonals")
    T.same({ r.polygons[1].n, r.polygons[1].c }, { 8, "#ffffff" })
    T.same({ r.polygons[2].n, r.polygons[2].c }, { 20, "#000000" })
    T.same({ r.polygons[3].n, r.polygons[4].n }, { 8, 8 })
    Stretch.safe = true
    r = fake_renderer(0, 0, 200, 200)
    local ok, painted = pcall(images.draw, images, canvas, el, Geometry.Viewport.new(0, 0, 1), r)
    Stretch.safe = false
    assert(ok, painted)
    T.falsy(painted)
    T.eq(#r.polygons, 1)
    T.same({ r.polygons[1].n, r.polygons[1].c }, { 20, Images.OUTLINE })
    -- A clip rect in a corner of the turned picture's box that the
    -- picture does not reach paints nothing.
    r = fake_renderer(50, 40, 3, 3)
    T.falsy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 1), r))
end)

T.case("a turned picture larger than the screen gets a copy of the part the screen shows, turned back", function()
    local images = memory_painter({ f1 = "40x20" })
    local canvas = FakeBB.new(200, 200)
    -- At zoom 8 the picture is 320 by 160 around (160, 80); a quarter turn
    -- shows it from x 80 to 240 and from y -80 to 240. Turned back, the
    -- 200 by 200 screen shows the part from u 80 to 280 and from v 40 to
    -- 160 of it.
    local el = image("i1", "f1", 0, 0, 40, 20)
    el.angle = math.pi / 2
    local c, s = math.cos(el.angle), math.sin(el.angle)
    T.truthy(images:draw(canvas, el, Geometry.Viewport.new(0, 0, 8), fake_renderer(0, 0, 200, 200)))
    local copy = images.copies.i1
    T.same({ copy.ox, copy.oy, copy.w, copy.h }, { 80, 40, 200, 120 })
    for y = 0, 199, 7 do
        for x = 0, 199, 7 do
            local dx, dy = x + 0.5 - 160, y + 0.5 - 80
            local u, v = 160 + c * dx + s * dy, 80 - s * dx + c * dy
            local want = WHITE
            if u >= 0 and u < 320 and v >= 0 and v < 160 then
                want = cell(math.floor(u) - 80, math.floor(v) - 40)
            end
            T.eq(canvas:pixel(x, y), want, x .. "," .. y)
        end
    end
end)
