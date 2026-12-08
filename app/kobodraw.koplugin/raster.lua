--[[
Writes pixels straight into a BlitBuffer's memory: spans, rects and thick
segments drawn with a square brush.

A target describes one buffer and a clip rect. For a 32 bit RGB buffer
without the inverse flag, in any rotation, pixels are written through an
FFI pointer: a logical pixel (x, y) lives at base + x * ax + y * ay in the
buffer's memory, counted in pixels, which covers all four rotations with
one formula. A run of pixels along a memory row (rotation 0) is one call
to the C library's wmemset, a 32 bit memset. Any other buffer (8 bit grey,
inverted, an odd stride) is painted through the buffer's own
paintRectRGB32, one call per span, which KOReader converts as it always
does.

A thick line looks exactly like the old stamp painter's: the union of
squares of side `w` whose top left corners Geometry.segment_stamps lists
for each segment. The squares are not painted one by one. The stamps of a
polyline are cut into runs in which x and y never turn back; neighbouring
stamps are never more than a width apart, so the squares of a run cover
exactly one span per row: from the x of the first stamp over that row to
the x of the last one, plus w. Each run is then painted one span per row,
so every pixel of a run is written once.

Both passes are single flat loops (collect the stamps, then paint the
rows): LuaJIT compiles such loops well and stumbles over short inner
loops, which is what made per square painting slow.

No KOReader requires, only the FFI.
]]

local bit = require("bit")
local ffi = require("ffi")

local ceil, floor, sqrt = math.ceil, math.floor, math.sqrt
local tobit = bit.tobit

local Raster = {}

-- KOReader's buffer type id for 32 bit RGB (ffi/blitbuffer.lua).
Raster.TYPE_BBRGB32 = 5

local uint32pt = ffi.typeof("uint32_t *")

-- wmemset fills 32 bit values on Linux, where wchar_t is 32 bits wide.
-- Declared with int32_t, which is passed the same way, under its own name
-- so it never clashes with a declaration elsewhere.
local wmemset_fn = nil
do
    local ok = pcall(ffi.cdef, "void *kobodraw_wmemset(void *s, int32_t c, size_t n) __asm__(\"wmemset\");")
    if ok and ffi.sizeof("wchar_t") == 4 then
        local found, fn = pcall(function() return ffi.C.kobodraw_wmemset end)
        if found then
            wmemset_fn = fn
        end
    end
end
local wmemset = wmemset_fn

-- Packs a ColorRGB32 (fields r, g, b, alpha) into the 32 bit value of a
-- pixel in memory (byte order r, g, b, alpha on a little endian CPU).
local function pack(c)
    return c.r + c.g * 0x100 + c.b * 0x10000 + c.alpha * 0x1000000
end
Raster.pack = pack

-- For tests: paint spans with a plain loop (false) or wmemset (true, when
-- the C library has it). Returns whether wmemset is in use now.
function Raster.use_wmemset(on)
    wmemset = on and wmemset_fn or nil
    return wmemset ~= nil
end

-- A fresh target. Bind it to a buffer before painting.
function Raster.target()
    return {
        bb = nil, config = nil,
        -- Logical size of the buffer.
        w = 0, h = 0,
        -- Direct access: pixel pointer, base index and steps per x and y.
        fast = false, ptr = nil, base = 0, ax = 1, ay = 0,
        -- True when a row of the buffer is one run of memory (rotation 0
        -- and full rows contiguous), so whole rect fills can be one write.
        packed = false,
        -- Clip rect as edges: x0 <= x < x1, y0 <= y < y1, inside the buffer.
        x0 = 0, y0 = 0, x1 = 0, y1 = 0,
    }
end

-- Points a target at a buffer and clips it to (x, y, w, h) inside the
-- buffer. Returns the target.
function Raster.bind(t, bb, x, y, w, h)
    t.bb = bb
    t.config = bb.config
    local lw, lh = bb:getWidth(), bb:getHeight()
    t.w, t.h = lw, lh
    t.fast = false
    t.packed = false
    if bb:getType() == Raster.TYPE_BBRGB32 and bb:getInverse() == 0 then
        local stride = tonumber(bb.stride)
        local pw, ph = tonumber(bb.w), tonumber(bb.h)
        if stride % 4 == 0 then
            local ps = stride / 4
            local r = bb:getRotation()
            t.fast = true
            t.ptr = ffi.cast(uint32pt, bb.data)
            if r == 0 then
                t.base, t.ax, t.ay = 0, 1, ps
                t.packed = ps == pw
            elseif r == 1 then
                t.base, t.ax, t.ay = pw - 1, ps, -1
            elseif r == 2 then
                t.base, t.ax, t.ay = (ph - 1) * ps + pw - 1, -1, -ps
            elseif r == 3 then
                t.base, t.ax, t.ay = (ph - 1) * ps, -ps, 1
            else
                t.fast = false
            end
        end
    end
    Raster.clip(t, x or 0, y or 0, w or lw, h or lh)
    return t
end

-- Sets the clip rect (x, y, w, h), kept inside the buffer. Callers pass
-- whole pixels; fractional edges are snapped outward.
function Raster.clip(t, x, y, w, h)
    local x0, y0 = floor(x), floor(y)
    local x1, y1 = ceil(x + w), ceil(y + h)
    if x0 < 0 then x0 = 0 end
    if y0 < 0 then y0 = 0 end
    if x1 > t.w then x1 = t.w end
    if y1 > t.h then y1 = t.h end
    t.x0, t.y0, t.x1, t.y1 = x0, y0, x1, y1
end

-- Paints the pixels x0 <= x < x1 of row y, already clipped. `v` is the
-- packed colour, `c` the ColorRGB32 for buffers painted the slow way.
local function span(t, x0, x1, y, v, c)
    if not t.fast then
        t.bb:paintRectRGB32(x0, y, x1 - x0, 1, c)
        return
    end
    local ax = t.ax
    local p = t.ptr + (t.base + x0 * ax + y * t.ay)
    if ax == 1 then
        if wmemset then
            wmemset(p, tobit(v), x1 - x0)
            return
        end
        for i = 0, x1 - x0 - 1 do
            p[i] = v
        end
        return
    end
    for i = 0, (x1 - x0 - 1) * ax, ax do
        p[i] = v
    end
end

-- Paints the rect (x, y, w, h) clipped to the clip rect, snapped to the
-- pixel grid the way KOReader's paintRect does (x and y down, w and h up).
-- `v` is the packed colour, `c` the ColorRGB32 for buffers painted the
-- slow way.
function Raster.fill(t, x, y, w, h, v, c)
    local x0, y0 = floor(x), floor(y)
    local x1, y1 = x0 + ceil(w), y0 + ceil(h)
    if x0 < t.x0 then x0 = t.x0 end
    if y0 < t.y0 then y0 = t.y0 end
    if x1 > t.x1 then x1 = t.x1 end
    if y1 > t.y1 then y1 = t.y1 end
    if x1 <= x0 or y1 <= y0 then
        return
    end
    if not t.fast then
        t.bb:paintRectRGB32(x0, y0, x1 - x0, y1 - y0, c)
        return
    end
    if t.ax == 1 then
        local ay = t.ay
        if t.packed and x0 == 0 and x1 == t.w then
            -- Whole rows are one run of memory: one write for the rect.
            local p, n = t.ptr + y0 * ay, (y1 - y0) * ay
            if v == 0xFFFFFFFF then
                ffi.fill(p, n * 4, 0xFF)
                return
            end
            if wmemset then
                wmemset(p, tobit(v), n)
                return
            end
        end
        if v == 0xFFFFFFFF then
            -- White is every byte 0xFF: a plain memset per row.
            local n = (x1 - x0) * 4
            for y = y0, y1 - 1 do
                ffi.fill(t.ptr + (x0 + y * ay), n, 0xFF)
            end
            return
        end
    end
    for y = y0, y1 - 1 do
        span(t, x0, x1, y, v, c)
    end
end

-- Paints the pixels x0 <= x < x1 of row y, clipped to the clip rect.
function Raster.span(t, x0, x1, y, v, c)
    if y < t.y0 or y >= t.y1 then
        return
    end
    if x0 < t.x0 then x0 = t.x0 end
    if x1 > t.x1 then x1 = t.x1 end
    if x1 > x0 then
        span(t, x0, x1, y, v, c)
    end
end

-- Stamps of the polyline being painted: top left corners in sx[1 .. n]
-- and sy[1 .. n]. Run k holds the stamps starts[k] .. starts[k + 1] - 1
-- and goes down (ydir[k] >= 0) or up (ydir[k] < 0).
local sx, sy, stamps_cap = nil, nil, 0
local starts, ydir, runs_cap = nil, nil, 0

local function grow_stamps(keep)
    local cap = math.max(1024, 2 * stamps_cap)
    local nx, ny = ffi.new("int32_t[?]", cap + 2), ffi.new("int32_t[?]", cap + 2)
    if keep > 0 then
        ffi.copy(nx, sx, (keep + 1) * 4)
        ffi.copy(ny, sy, (keep + 1) * 4)
    end
    sx, sy, stamps_cap = nx, ny, cap
end

local function grow_runs(keep)
    local cap = math.max(256, 2 * runs_cap)
    local ns, nd = ffi.new("int32_t[?]", cap + 2), ffi.new("int8_t[?]", cap + 2)
    if keep > 0 then
        ffi.copy(ns, starts, (keep + 1) * 4)
        ffi.copy(nd, ydir, keep + 1)
    end
    starts, ydir, runs_cap = ns, nd, cap
end

-- Paints the runs 1 .. runs (stamps 1 .. n) of squares of side w: walks
-- each run's rows top down with two pointers into its stamps (counting
-- along y, so a run that goes up is read from its end). One flat loop:
-- each pass sets up a run, moves a pointer or paints a row.
local function paint_runs(t, runs, n, w, v, c)
    starts[runs + 1] = n + 1
    local x0, x1, ylo, yhi = t.x0, t.x1, t.y0, t.y1 - 1
    -- Every temporary lives outside the loop and holds a number, so the
    -- loop's stack slots keep one type (LuaJIT gives up on a loop whose
    -- slots change type).
    local k, setup = 1, 1
    local o, d, m, r, last, top, bottom = 0, 1, 0, 0, 0, 1, 0
    local s, e, a, b = 0, 0, 0, 0
    while true do
        if setup == 1 then
            if k > runs then
                break
            end
            s, e = starts[k], starts[k + 1] - 1
            m = e - s + 1
            if ydir[k] < 0 then
                o, d = e + 1, -1
            else
                o, d = s - 1, 1
            end
            r, last = sy[o + d], sy[o + d * m] + w - 1
            if r < ylo then r = ylo end
            if last > yhi then last = yhi end
            top, bottom = 1, 0
            if r <= last then
                setup = 0
            else
                k = k + 1
            end
        elseif bottom < m and sy[o + d * (bottom + 1)] <= r then
            -- bottom: the last stamp with y <= r.
            bottom = bottom + 1
        elseif top <= bottom and sy[o + d * top] <= r - w then
            -- top: the first stamp with y > r - w.
            top = top + 1
        else
            if top <= bottom then
                a, b = sx[o + d * top], sx[o + d * bottom]
                if a > b then
                    a, b = b, a
                end
                b = b + w
                if a < x0 then a = x0 end
                if b > x1 then b = x1 end
                if b > a then
                    span(t, a, b, r, v, c)
                end
            end
            r = r + 1
            if r > last then
                k = k + 1
                setup = 1
            end
        end
    end
end

-- Paints the polyline through the first `n` points of the flat list with
-- a square brush of side w: a dot at the first point (unless `no_dot`)
-- and a continued segment to each next point, the same squares as
-- Geometry.segment_stamps with the same arithmetic, so every stamp lands
-- on the same pixel. One flat loop: each pass adds one stamp or sets up
-- the next segment. A segment wholly past one side of the clip rect adds
-- nothing and ends the run.
local function polyline(t, flat, n, w, v, c, no_dot)
    if stamps_cap == 0 then
        grow_stamps(0)
        grow_runs(0)
    end
    local half = floor(w / 2)
    local step = w > 2 and w / 2 or 1
    local cx0, cy0, cx1, cy1 = t.x0, t.y0, t.x1, t.y1
    -- count: stamps so far; runs: runs so far, the last one open; dirx,
    -- diry: the open run's directions, 0 while unknown; dirx 2 closes it.
    local count, runs, dirx, diry = 0, 0, 0, 0
    local lx, ly = flat[1], flat[2]
    local i = 2
    local k, steps = 1, 0
    local x1, y1, dx, dy, ex, ey = 0, 0, 0, 0, 0, 0
    -- Loop temporaries, outside the loop and all numbers (see paint_runs).
    local fresh, sgx, sgy, f, qx, qy, sx0, sy0 = 0, 0, 0, 0, 0, 0, 0, 0
    -- The stamp waiting to be added (pending 1): first the dot, then each
    -- stamp of each segment.
    local px, py = floor(lx) - half, floor(ly) - half
    local pending = 0
    if not no_dot and px < cx1 and px + w > cx0 and py < cy1 and py + w > cy0 then
        pending = 1
    end
    while true do
        if pending == 1 then
            -- A stamp that turns back in x or y starts a new run.
            pending = 0
            fresh = (count == 0 or dirx == 2) and 1 or 0
            if fresh == 0 and px == sx[count] and py == sy[count] then
                -- The same square again (short segments when zoomed out)
                -- paints nothing new.
                fresh = 2
            elseif fresh == 0 then
                sgx, sgy = px - sx[count], py - sy[count]
                sgx = sgx > 0 and 1 or sgx < 0 and -1 or 0
                sgy = sgy > 0 and 1 or sgy < 0 and -1 or 0
                if (sgx ~= 0 and dirx ~= 0 and sgx ~= dirx) or (sgy ~= 0 and diry ~= 0 and sgy ~= diry) then
                    fresh = 1
                else
                    if sgx ~= 0 then dirx = sgx end
                    if sgy ~= 0 then diry = sgy end
                    ydir[runs] = diry
                end
            end
            if fresh == 1 then
                runs = runs + 1
                if runs >= runs_cap then
                    grow_runs(runs - 1)
                end
                starts[runs] = count + 1
                ydir[runs] = 0
                dirx, diry = 0, 0
            end
            if fresh ~= 2 then
                count = count + 1
                if count >= stamps_cap then
                    grow_stamps(count - 1)
                end
                sx[count], sy[count] = px, py
            end
        elseif k < steps then
            f = k / steps
            px, py = floor(x1 + dx * f) - half, floor(y1 + dy * f) - half
            pending = 1
            k = k + 1
        elseif k == steps then
            px, py = ex, ey
            pending = 1
            k = k + 1
        else
            if i > n then
                break
            end
            qx, qy = flat[2 * i - 1], flat[2 * i]
            i = i + 1
            sx0, sy0 = floor(lx) - half, floor(ly) - half
            ex, ey = floor(qx) - half, floor(qy) - half
            steps = 0
            -- Stamps lie between the two end stamps, so when both ends
            -- are past the same side of the clip rect, all of them are.
            if (sx0 >= cx1 and ex >= cx1) or (sx0 + w <= cx0 and ex + w <= cx0)
                or (sy0 >= cy1 and ey >= cy1) or (sy0 + w <= cy0 and ey + w <= cy0) then
                -- The next stamp starts a new run.
                dirx = 2
            elseif ex ~= sx0 or ey ~= sy0 then
                x1, y1, dx, dy = lx, ly, qx - lx, qy - ly
                steps = ceil(sqrt(dx * dx + dy * dy) / step)
            end
            k = 1
            lx, ly = qx, qy
        end
    end
    if runs > 0 then
        paint_runs(t, runs, count, w, v, c)
    end
end

local pair = { 0, 0, 0, 0 }

-- Paints the segment (x1, y1) to (x2, y2) with a square brush of side `w`,
-- the same pixels as the squares Geometry.segment_stamps lists. With
-- `continued` the start point was painted by the segment before it and its
-- square is left out.
function Raster.segment(t, x1, y1, x2, y2, w, v, c, continued)
    pair[1], pair[2], pair[3], pair[4] = x1, y1, x2, y2
    polyline(t, pair, 2, w, v, c, continued)
end

-- Paints the polyline through the first `n` points of the flat list x1,
-- y1, x2, y2, ... with a square brush of side `w`: the same pixels as a
-- dot at the first point followed by a continued segment to each next
-- point.
function Raster.polyline(t, flat, n, w, v, c)
    if n >= 1 then
        polyline(t, flat, n, w, v, c, false)
    end
end

return Raster
