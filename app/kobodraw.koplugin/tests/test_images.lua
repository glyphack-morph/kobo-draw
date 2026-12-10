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
