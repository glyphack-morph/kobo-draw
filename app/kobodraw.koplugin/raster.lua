--[[
Writes pixels straight into a BlitBuffer's memory: spans, rects, thick
segments drawn with a square brush and the diagonals of a rect drawn row
by row.

A target describes one buffer and a clip rect. For a 32 bit RGB buffer
without the inverse flag, in any rotation, pixels are written through an
FFI pointer: a logical pixel (x, y) lives at base + x * ax + y * ay in the
buffer's memory, counted in pixels, which covers all four rotations with
one formula. A run of pixels along a memory row (rotation 0) is one call
to the C library's wmemset, a 32 bit memset; other pixels are stored one
by one through the pointer (ptr[index] = v). Neither allocates, even when
LuaJIT interprets the code. Any other buffer (8 bit grey, inverted, an odd
stride) is painted through the buffer's own paintRectRGB32, one call per
span, which KOReader converts as it always does.

A thick line looks exactly like the old stamp painter's: the union of
squares of side `w` whose top left corners Geometry.segment_stamps lists
for each segment. Two painters produce that union.

Narrow brushes (up to STAMP_MAX pixels: every stroke when zoomed out and
most at zoom 1) paint each square on its own, as the old painter did, but
with its w * w stores written out as straight line code: a painter is
generated for each width the first time it is needed. Squares overlap
(they lie at most half a width apart), so pixels are written about twice,
which costs less than working out which pixels are new.

Wider brushes would write too many pixels twice, so their squares are cut
into runs in which x and y never turn back; neighbouring squares are never
more than a width apart, so the squares of a run cover exactly one span
per row: from the leftmost x of the squares over that row to the
rightmost, plus w. Squares of a run on the same row are kept as one group
(their y and their smallest and largest x). Walking a run's rows top down,
the first and the last group over the row each move on by at most one
group per row, which is done with arithmetic instead of a branch. Each
row of a run is then one span, so every pixel of a run is written once.

The hot loops are flat, with as few branches as can be: LuaJIT compiles a
loop into a trace and leaves it at every branch that goes another way than
when it was recorded, and a short inner loop leaves its trace on every
pass, which is what made the first version of this painter slower than
the old one.

With Raster.safe set (the "Safe painting" setting) nothing is written
through a pointer: every buffer is painted through its paintRectRGB32,
and thick lines one call per square, as the painter before this file did.

No KOReader requires, only the FFI.
]]

local Geometry = require("kobodraw.geometry")
local bit = require("bit")
local ffi = require("ffi")

local ceil, floor, sqrt = math.ceil, math.floor, math.sqrt
local max, min = math.max, math.min
local arshift, tobit = bit.arshift, bit.tobit

local Raster = {}

-- KOReader's buffer type id for 32 bit RGB (ffi/blitbuffer.lua).
Raster.TYPE_BBRGB32 = 5

-- Widest brush painted square by square; wider ones are painted by runs.
-- Square by square is faster up to 14 or 15 pixels (measured with the pen
-- strokes of tests/bench_render.lua at each width), and its generated
-- code grows with w * w.
Raster.STAMP_MAX = 14

-- Paint only through the buffer's own paintRectRGB32 (the "Safe painting"
-- setting). Targets pick it up when they are next bound.
Raster.safe = false

-- A coordinate past every pixel.
local FAR = 0x3FFFFFFF

local WHITE = 0xFFFFFFFF

-- Rects at most this many pixels wide are filled down their columns.
local NARROW = 4

local uint32pt = ffi.typeof("uint32_t *")
local uintptr_t = ffi.typeof("uintptr_t")

-- wmemset fills 32 bit values on Linux, where wchar_t is 32 bits wide;
-- memset fills bytes, which does for white (every byte 0xFF) and is the
-- most tuned of all. Both are declared under names of their own, so they
-- never clash with a declaration elsewhere, and take the address as an
-- uintptr_t, which every C calling convention passes as it passes a
-- pointer: the address then is a plain Lua number (the buffer's address
-- plus 4 bytes a pixel, exact below 2^53), and a call allocates nothing
-- even when LuaJIT interprets it, where pointer arithmetic makes a new
-- cdata every time.
-- The value is an int32_t, passed as wmemset's wchar_t is, and the
-- pointer they return is left out, since interpreted FFI calls box a
-- returned pointer in a new cdata.
local wmemset_fn, memset = nil, nil
do
    pcall(ffi.cdef, [[
void kobodraw_wmemset_at(uintptr_t s, int32_t c, size_t n) __asm__("wmemset");
void kobodraw_memset_at(uintptr_t s, int c, size_t n) __asm__("memset");
]])
    local C = ffi.C
    if ffi.sizeof("wchar_t") == 4 then
        local found, fn = pcall(function() return C.kobodraw_wmemset_at end)
        if found then
            wmemset_fn = fn
        end
    end
    memset = C.kobodraw_memset_at
end
local wmemset = wmemset_fn

-- Packs a ColorRGB32 (fields r, g, b, alpha) into the 32 bit value of a
-- pixel in memory (byte order r, g, b, alpha on a little endian CPU).
local function pack(c)
    return c.r + c.g * 0x100 + c.b * 0x10000 + c.alpha * 0x1000000
end
Raster.pack = pack

-- For tests: paint runs of pixels with a plain loop (false) or the C
-- library (true, when it has wmemset). Returns whether C calls are in use.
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
        -- Direct access: pixel pointer, the same as a number (the
        -- buffer's address), base index and steps per x and y.
        fast = false, ptr = nil, addr = 0, base = 0, ax = 1, ay = 0,
        -- Raster.safe as it was at the last bind.
        safe = false,
        -- True when a row of the buffer is one run of memory (rotation 0
        -- and full rows contiguous), so whole rect fills can be one write.
        packed = false,
        -- Clip rect as edges: x0 <= x < x1, y0 <= y < y1, inside the buffer.
        x0 = 0, y0 = 0, x1 = 0, y1 = 0,
        -- The clip rect bind was last given (false for none), nil after
        -- Raster.clip, so bind knows when it is the same.
        cx = nil, cy = nil, cw = nil, ch = nil,
    }
end

local function set_clip(t, x, y, w, h)
    local x0, y0 = floor(x), floor(y)
    local x1, y1 = ceil(x + w), ceil(y + h)
    if x0 < 0 then x0 = 0 end
    if y0 < 0 then y0 = 0 end
    if x1 > t.w then x1 = t.w end
    if y1 > t.h then y1 = t.h end
    t.x0, t.y0, t.x1, t.y1 = x0, y0, x1, y1
end

-- Points a target at a buffer and clips it to (x, y, w, h) inside the
-- buffer (the whole buffer when x is nil). Returns the target.
--
-- Binding again the buffer and rotation (bb.config) the target has, with
-- the same clip, does nothing: the live pen binds two buffers for every
-- pen sample. That check reads only bb.config, a number, so it allocates
-- nothing even when interpreted. A buffer whose memory moved must be a new
-- BlitBuffer object, as KOReader makes them.
function Raster.bind(t, bb, x, y, w, h)
    x, y, w, h = x or false, y or false, w or false, h or false
    if t.bb ~= bb or t.config ~= bb.config or t.safe ~= Raster.safe then
        t.bb = bb
        t.config = bb.config
        t.safe = Raster.safe
        local lw, lh = bb:getWidth(), bb:getHeight()
        t.w, t.h = lw, lh
        t.fast = false
        t.packed = false
        t.ptr = nil
        if not t.safe and bb:getType() == Raster.TYPE_BBRGB32 and bb:getInverse() == 0 then
            local stride = tonumber(bb.stride)
            local pw, ph = tonumber(bb.w), tonumber(bb.h)
            if stride % 4 == 0 then
                local ps = stride / 4
                local r = bb:getRotation()
                t.fast = true
                t.ptr = ffi.cast(uint32pt, bb.data)
                t.addr = tonumber(ffi.cast(uintptr_t, t.ptr))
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
    elseif t.cx == x and t.cy == y and t.cw == w and t.ch == h then
        return t
    end
    t.cx, t.cy, t.cw, t.ch = x, y, w, h
    set_clip(t, x or 0, y or 0, w or t.w, h or t.h)
    return t
end

-- Sets the clip rect (x, y, w, h), kept inside the buffer. Callers pass
-- whole pixels; fractional edges are snapped outward.
function Raster.clip(t, x, y, w, h)
    set_clip(t, x, y, w, h)
    t.cx = nil
end

-- Writes n pixels of the value v from pixel index q of a fast target on,
-- ax apart (one row of its logical pixels). Along a memory row that is one
-- C call, which beats a short store loop that runs once per row, compiled
-- (a loop of a few passes leaves its trace every time) or interpreted.
local function pixels(t, q, n, v)
    local ax = t.ax
    if ax == 1 and wmemset then
        if v == WHITE then
            memset(t.addr + 4 * q, 0xFF, 4 * n)
        else
            wmemset(t.addr + 4 * q, tobit(v), n)
        end
        return
    end
    local p = t.ptr
    -- Not "for i = q, q + (n - 1) * ax, ax": LuaJIT 2.1 miscompiled that
    -- loop in paint_runs once traces made for one rotation ran with
    -- another (test_raster's rotation case caught it).
    for i = 0, n - 1 do
        p[q + i * ax] = v
    end
end

-- Paints the pixels x0 <= x < x1 of row y, already clipped. `v` is the
-- packed colour, `c` the ColorRGB32 for buffers painted the slow way.
local function span(t, x0, x1, y, v, c)
    if not t.fast then
        t.bb:paintRectRGB32(x0, y, x1 - x0, 1, c)
        return
    end
    pixels(t, t.base + x0 * t.ax + y * t.ay, x1 - x0, v)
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
    if t.packed and x0 == 0 and x1 == t.w then
        -- Whole rows are one run of memory: one write for the rect.
        pixels(t, y0 * t.ay, (y1 - y0) * t.ay, v)
        return
    end
    local ax, ay = t.ax, t.ay
    local q = t.base + x0 * ax + y0 * ay
    if x1 - x0 <= NARROW then
        -- A narrow rect (a grid line across the screen, a paper dot) goes
        -- down its columns: a C call for a row of two pixels costs more
        -- than the stores.
        local p = t.ptr
        for __ = x0, x1 - 1 do
            local r = q
            for __ = y0, y1 - 1 do
                p[r] = v
                r = r + ay
            end
            q = q + ax
        end
        return
    end
    for __ = y0, y1 - 1 do
        pixels(t, q, x1 - x0, v)
        q = q + ay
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

-- Paints a diagonal of the rect (x, y, w, h) (whole pixels) `line`
-- pixels thick, inside the rect and the clip rect: from the rect's top
-- left corner to its bottom right one, or with `rising` from its bottom
-- left corner to its top right one. A pixel is painted when its centre
-- lies within line / 2 of the diagonal, so each row's pixels follow from
-- that row alone: a diagonal painted in strips equals one painted at once,
-- and only the rows inside the clip rect are visited, so a thin strip
-- costs a few rows however long the diagonal (a segment's squares would
-- all be walked).
function Raster.diagonal(t, x, y, w, h, line, rising, v, c)
    if w <= 0 or h <= 0 then
        return
    end
    local k = w / h
    -- Half the line's width along a row.
    local half = line / 2 * sqrt(w * w + h * h) / h
    local lo, hi = max(x, t.x0), min(x + w, t.x1)
    for py = max(y, t.y0), min(y + h, t.y1) - 1 do
        local d = (py + 0.5 - y) * k
        local cx = rising and x + w - d or x + d
        local x0, x1 = ceil(cx - half - 0.5), floor(cx + half - 0.5) + 1
        if x0 < lo then x0 = lo end
        if x1 > hi then x1 = hi end
        if x1 > x0 then
            span(t, x0, x1, py, v, c)
        end
    end
end

-- Paints every `period`th pixel of a line one pixel thick, clipped to the
-- clip rect. The line starts at (x, y) and runs `len` pixels to the right,
-- or down when `down` is true. The pixel at position i along the line's
-- axis (its screen x, or its screen y for a line going down) is painted
-- when (i + phase) % period is 0, so the dots do not depend on where the
-- clip rect cuts the line. A period of 1 paints the whole line.
function Raster.dots(t, x, y, len, down, period, phase, v, c)
    x, y = floor(x), floor(y)
    local lo, hi
    if down then
        if x < t.x0 or x >= t.x1 then
            return
        end
        lo, hi = y, y + len
        if lo < t.y0 then lo = t.y0 end
        if hi > t.y1 then hi = t.y1 end
    else
        if y < t.y0 or y >= t.y1 then
            return
        end
        lo, hi = x, x + len
        if lo < t.x0 then lo = t.x0 end
        if hi > t.x1 then hi = t.x1 end
    end
    local first = lo + (-(lo + phase)) % period
    if first >= hi then
        return
    end
    local count = floor((hi - 1 - first) / period) + 1
    if not t.fast then
        local bb = t.bb
        for i = 0, count - 1 do
            local at = first + i * period
            if down then
                bb:paintRectRGB32(x, at, 1, 1, c)
            else
                bb:paintRectRGB32(at, y, 1, 1, c)
            end
        end
        return
    end
    local p = t.ptr
    local q, step
    if down then
        q, step = t.base + x * t.ax + first * t.ay, t.ay * period
    else
        q, step = t.base + first * t.ax + y * t.ay, t.ax * period
    end
    for i = 0, count - 1 do
        p[q + i * step] = v
    end
end

-- Paints the part of the square of side w at (sx, sy) inside the clip
-- edges, for the square painters: few squares cross the edge of the clip,
-- so a plain loop over its pixels does.
local function clipped_square(p, base, ax, ay, sx, sy, w, v, cx0, cy0, cx1, cy1)
    local a, b = max(sx, cx0), min(sx + w, cx1)
    if a >= b then
        return
    end
    for r = max(sy, cy0), min(sy + w, cy1) - 1 do
        local q = base + r * ay
        for x = a, b - 1 do
            p[q + x * ax] = v
        end
    end
end

-- Source of the square painter for one width: $W is the width, $STEPS
-- sets up ax2 = 2 * ax and so on, $PAINT paints the square at px, py
-- with its stores written out. It walks the segments of the polyline with
-- the arithmetic of Geometry.segment_stamps, so every square lands where
-- the old painter put it, in one flat loop. A pass either sets up the next
-- segment and paints its first and its end square, which is the whole
-- segment when it is at most two steps long (most are), or paints one
-- more square of a longer one. A segment whose end squares are both past
-- the same side of the clip rect paints nothing, and so does one that
-- ends on the square it starts on.
local SQUARES_SOURCE = [[
local floor, ceil, sqrt, min = math.floor, math.ceil, math.sqrt, math.min
local clipped_square = ...
return function(t, flat, n, v, no_dot)
    local w = $W
    local p, base, ax, ay = t.ptr, t.base, t.ax, t.ay
    $STEPS
    local half = floor(w / 2)
    local step = w > 2 and w / 2 or 1
    local step2 = step * step
    local cx0, cy0, cx1, cy1 = t.x0, t.y0, t.x1, t.y1
    -- A square at (px, py) lies wholly inside the clip rect when
    -- cx0 <= px <= ix and cy0 <= py <= iy.
    local ix, iy = cx1 - w, cy1 - w
    -- The segment goes from lx, ly (square sx0, sy0) to nx, ny (square ex,
    -- ey) in `steps` steps, of which k .. steps - 1 are still to be
    -- painted. The temporaries live outside the loop and all hold numbers,
    -- so the loop's stack slots keep one type (LuaJIT gives up on a loop
    -- whose slots change type).
    local nx, ny = flat[1], flat[2]
    local ex, ey = floor(nx) - half, floor(ny) - half
    if not no_dot then
        clipped_square(p, base, ax, ay, ex, ey, w, v, cx0, cy0, cx1, cy1)
    end
    local lx, ly, sx0, sy0, dx, dy, d2, f, px, py, q, s = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    local i, k, steps = 2, 1, 0
    while true do
        if k < steps then
            f = k / steps
            px, py = floor(lx + dx * f) - half, floor(ly + dy * f) - half
            k = k + 1
            $PAINT
        else
            -- Set up the next segment that paints anything; the ones
            -- skipped on the way (most of a stroke that crosses a narrow
            -- clip) cost a few compares each.
            lx, ly, sx0, sy0 = nx, ny, ex, ey
            steps = 0
            while i <= n do
                nx, ny = flat[2 * i - 1], flat[2 * i]
                ex, ey = floor(nx) - half, floor(ny) - half
                i = i + 1
                if (ex ~= sx0 or ey ~= sy0)
                    and not ((sx0 >= cx1 and ex >= cx1) or (sx0 + w <= cx0 and ex + w <= cx0)
                        or (sy0 >= cy1 and ey >= cy1) or (sy0 + w <= cy0 and ey + w <= cy0)) then
                    dx, dy = nx - lx, ny - ly
                    d2 = dx * dx + dy * dy
                    -- ceil(sqrt(d2) / step) is 1 when d2 <= step2 (sqrt
                    -- rounds exactly at a perfect square), which saves a
                    -- square root and a division on short segments.
                    steps = 1
                    if d2 > step2 then
                        steps = ceil(sqrt(d2) / step)
                    end
                    break
                end
                lx, ly, sx0, sy0 = nx, ny, ex, ey
            end
            if steps == 0 then
                break
            end
            -- The square of step 1 and the end square. A one step segment
            -- has only its end square, which then is painted twice: s
            -- picks it without a branch.
            f = 1 / steps
            s = min(steps - 1, 1)
            px = ex + (floor(lx + dx * f) - half - ex) * s
            py = ey + (floor(ly + dy * f) - half - ey) * s
            k = 2
            $PAINT
            px, py = ex, ey
            $PAINT
        end
    end
end
]]

-- Square painters by width, made when first needed.
local square_painters = {}

local function square_painter(w)
    local f = square_painters[w]
    if f then
        return f
    end
    local steps, stores = {}, {}
    for m = 2, w - 1 do
        steps[#steps + 1] = string.format("local ax%d = %d * ax", m, m)
    end
    for j = 1, w do
        for m = 0, w - 1 do
            stores[#stores + 1] = m == 0 and "p[q] = v" or m == 1 and "p[q + ax] = v"
                or string.format("p[q + ax%d] = v", m)
        end
        if j < w then
            stores[#stores + 1] = "q = q + ay"
        end
    end
    local paint = "if px >= cx0 and px <= ix and py >= cy0 and py <= iy then\n"
        .. "                q = base + px * ax + py * ay\n"
        .. "                " .. table.concat(stores, "\n                ") .. "\n"
        .. "            else\n"
        .. "                clipped_square(p, base, ax, ay, px, py, w, v, cx0, cy0, cx1, cy1)\n"
        .. "            end"
    local source = SQUARES_SOURCE:gsub("%$(%u+)", {
        W = tostring(w),
        STEPS = table.concat(steps, "\n    "),
        PAINT = paint,
    })
    f = assert(loadstring(source, "=raster.lua squares " .. w))(clipped_square)
    square_painters[w] = f
    return f
end

-- Groups of the polyline being painted by runs: gy[j] is the y of group
-- j's squares, gx0[j] and gx1[j] their smallest and largest x. Run k holds
-- the groups starts[k] .. starts[k + 1] - 2 and goes down (ydir[k] >= 0)
-- or up (ydir[k] < 0). One slot is left free before each run and after
-- the last one, for the end marker paint_runs puts there.
local gy, gx0, gx1, groups_cap = nil, nil, nil, 0
local starts, ydir, runs_cap = nil, nil, 0

local function grow_groups(keep)
    local cap = max(1024, 2 * groups_cap)
    local ny, n0, n1 = ffi.new("int32_t[?]", cap + 2), ffi.new("int32_t[?]", cap + 2), ffi.new("int32_t[?]", cap + 2)
    if keep > 0 then
        ffi.copy(ny, gy, (keep + 1) * 4)
        ffi.copy(n0, gx0, (keep + 1) * 4)
        ffi.copy(n1, gx1, (keep + 1) * 4)
    end
    gy, gx0, gx1, groups_cap = ny, n0, n1, cap
end

local function grow_runs(keep)
    local cap = max(256, 2 * runs_cap)
    local ns, nd = ffi.new("int32_t[?]", cap + 2), ffi.new("int8_t[?]", cap + 2)
    if keep > 0 then
        ffi.copy(ns, starts, (keep + 1) * 4)
        ffi.copy(nd, ydir, keep + 1)
    end
    starts, ydir, runs_cap = ns, nd, cap
end

-- Paints the runs 1 .. runs of squares of side w, whose groups end at
-- slot `count`: walks each run's rows top down, counting along y, so a run
-- that goes up is read from its end. top and bottom are the first and the
-- last group over the row; the groups of a run have different y, so each
-- moves on by at most one group per row, by the sign bit of a difference.
local function paint_runs(t, runs, count, w, v, c)
    starts[runs + 1] = count + 2
    local x0, x1, ylo, yhi = t.x0, t.x1, t.y0, t.y1 - 1
    local fast, base, ax, ay = t.fast, t.base, t.ax, t.ay
    for k = 1, runs do
        local s, e = starts[k], starts[k + 1] - 2
        local m = e - s + 1
        local o, d = s - 1, 1
        if ydir[k] < 0 then
            o, d = e + 1, -1
        end
        -- Group j of the run, in reading order, is slot o + d * j; the one
        -- after the last lies past every row.
        gy[o + d * (m + 1)] = FAR
        local r, last = gy[o + d], gy[o + d * m] + w - 1
        if last > yhi then
            last = yhi
        end
        local top, bottom = 1, 0
        if r < ylo then
            if last >= ylo then
                -- Skip the rows above the clip: past the groups that start
                -- above it and those that end above it.
                while gy[o + d * (bottom + 1)] < ylo do
                    bottom = bottom + 1
                end
                while gy[o + d * top] + w < ylo do
                    top = top + 1
                end
            end
            r = ylo
        end
        for row = r, last do
            bottom = bottom + 1 + arshift(row - gy[o + d * (bottom + 1)], 31)
            top = top + 1 + arshift(row - w - gy[o + d * top], 31)
            -- The squares of a run touch, but rounding may leave a row
            -- between two groups empty.
            if top <= bottom then
                local jt, jb = o + d * top, o + d * bottom
                local a, b = min(gx0[jt], gx0[jb]), max(gx1[jt], gx1[jb]) + w
                if a < x0 then a = x0 end
                if b > x1 then b = x1 end
                if b > a then
                    if fast then
                        pixels(t, base + a * ax + row * ay, b - a, v)
                    else
                        t.bb:paintRectRGB32(a, row, b - a, 1, c)
                    end
                end
            end
        end
    end
end

-- Paints the polyline by runs (see the top of the file): collects its
-- squares, with the arithmetic of Geometry.segment_stamps, into groups
-- and runs, then paints the runs. One flat loop: each pass adds one square
-- or sets up the next segment. A segment wholly past one side of the clip
-- rect adds nothing and ends the run.
local function polyline_runs(t, flat, n, w, v, c, no_dot)
    if groups_cap == 0 then
        grow_groups(0)
        grow_runs(0)
    end
    local half = floor(w / 2)
    local step = w > 2 and w / 2 or 1
    local cx0, cy0, cx1, cy1 = t.x0, t.y0, t.x1, t.y1
    -- count: slots used; runs: runs so far, the last one open while open
    -- is 1; dirx, diry: its directions, 0 while unknown; lsx, lsy: its
    -- last square.
    local count, runs, open, dirx, diry, lsx, lsy = 0, 0, 0, 0, 0, 0, 0
    -- The segment and loop temporaries, as in the square painters.
    local lx, ly = flat[1], flat[2]
    local sx0, sy0 = floor(lx) - half, floor(ly) - half
    local nx, ny, ex, ey, dx, dy, f, sgx, sgy = 0, 0, 0, 0, 0, 0, 0, 0, 0
    local px, py = sx0, sy0
    local i, k, steps = 2, 1, 0
    local pending = 0
    if not no_dot and px < cx1 and px + w > cx0 and py < cy1 and py + w > cy0 then
        pending = 1
    end
    while true do
        if pending == 1 then
            pending = 0
            if open == 1 then
                sgx, sgy = px - lsx, py - lsy
                sgx = sgx > 0 and 1 or sgx < 0 and -1 or 0
                sgy = sgy > 0 and 1 or sgy < 0 and -1 or 0
                -- A square that turns back in x or y starts a new run.
                if (sgx ~= 0 and dirx ~= 0 and sgx ~= dirx) or (sgy ~= 0 and diry ~= 0 and sgy ~= diry) then
                    open = 0
                else
                    if sgx ~= 0 then dirx = sgx end
                    if sgy ~= 0 then
                        diry = sgy
                        ydir[runs] = sgy
                    end
                end
            end
            if open == 0 then
                -- A new run, after a free slot for an end marker.
                runs = runs + 1
                if runs >= runs_cap then
                    grow_runs(runs - 1)
                end
                count = count + 2
                if count >= groups_cap then
                    grow_groups(count - 2)
                end
                starts[runs] = count
                ydir[runs] = 0
                dirx, diry, open = 0, 0, 1
                gy[count], gx0[count], gx1[count] = py, px, px
            elseif py == gy[count] then
                -- The row of the group before (or its last square again,
                -- which adds nothing).
                if px < gx0[count] then gx0[count] = px end
                if px > gx1[count] then gx1[count] = px end
            else
                count = count + 1
                if count >= groups_cap then
                    grow_groups(count - 1)
                end
                gy[count], gx0[count], gx1[count] = py, px, px
            end
            lsx, lsy = px, py
        elseif k < steps then
            f = k / steps
            px, py = floor(lx + dx * f) - half, floor(ly + dy * f) - half
            pending = 1
            k = k + 1
        elseif k == steps then
            px, py = ex, ey
            pending = 1
            k = k + 1
            lx, ly, sx0, sy0 = nx, ny, ex, ey
        else
            if i > n then
                break
            end
            nx, ny = flat[2 * i - 1], flat[2 * i]
            i = i + 1
            ex, ey = floor(nx) - half, floor(ny) - half
            k, steps = 1, 0
            -- Squares lie between the two end squares, so when both ends
            -- are past the same side of the clip rect, all of them are.
            if (sx0 >= cx1 and ex >= cx1) or (sx0 + w <= cx0 and ex + w <= cx0)
                or (sy0 >= cy1 and ey >= cy1) or (sy0 + w <= cy0 and ey + w <= cy0) then
                -- The next square starts a new run.
                open = 0
                lx, ly, sx0, sy0 = nx, ny, ex, ey
            elseif ex ~= sx0 or ey ~= sy0 then
                dx, dy = nx - lx, ny - ly
                steps = ceil(sqrt(dx * dx + dy * dy) / step)
            else
                lx, ly = nx, ny
            end
        end
    end
    if runs > 0 then
        paint_runs(t, runs, count, w, v, c)
    end
end

-- The safe painter: the squares of Geometry.segment_stamps, each one
-- clipped and painted with paintRectRGB32.
local stamps = {}

local function polyline_stamps(t, flat, n, w, c, no_dot)
    local bb, cx0, cy0, cx1, cy1 = t.bb, t.x0, t.y0, t.x1, t.y1
    local x, y = flat[1], flat[2]
    for i = no_dot and 2 or 1, n do
        local nx, ny = flat[2 * i - 1], flat[2 * i]
        local count = Geometry.segment_stamps(x, y, nx, ny, w, stamps, i > 1)
        for j = 1, count do
            local sx, sy = stamps[2 * j - 1], stamps[2 * j]
            local ax, ay = max(sx, cx0), max(sy, cy0)
            local bx, by = min(sx + w, cx1), min(sy + w, cy1)
            if bx > ax and by > ay then
                bb:paintRectRGB32(ax, ay, bx - ax, by - ay, c)
            end
        end
        x, y = nx, ny
    end
end

-- Paints the polyline through the first `n` points of the flat list with
-- a square brush of side w: a square at the first point (unless `no_dot`)
-- and a continued segment to each next point, the same squares as
-- Geometry.segment_stamps with the same arithmetic, so every square lands
-- on the same pixels.
local function polyline(t, flat, n, w, v, c, no_dot)
    if t.safe then
        polyline_stamps(t, flat, n, w, c, no_dot)
    elseif t.fast and w <= Raster.STAMP_MAX then
        square_painter(w)(t, flat, n, v, no_dot)
    else
        polyline_runs(t, flat, n, w, v, c, no_dot)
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
