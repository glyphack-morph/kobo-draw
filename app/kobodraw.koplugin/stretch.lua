--[[
Stretches a picture held in one BlitBuffer into a rect of another with
nearest neighbour sampling, writing the buffer memory through the FFI.
The fast frames of a pinch or of a pan at a new zoom use it to show the
copy of a picture that is ready at another size (images.lua), where they
would otherwise draw an outline: those frames are black and white fast
updates, so the quality of nearest neighbour does not matter, and nothing
is decoded or scaled while the fingers move.

Both buffers must have the same type with whole bytes per pixel (8, 16,
24 or 32 bit: every buffer type KOReader gives a screen), rotation 0 (as
the canvas buffer and the copies are made) and the same inverse flag;
pixels are then copied as they are. Each destination row is one loop over
a table of source columns worked out once per call, and a row that takes
the same source row as the one above it (zooming in) is one memory copy
of that row.

Stretch.turned paints through any affine map instead, for a picture
turned on the computer (images.lua): each destination row works out the
run of pixels whose source lies inside the source buffer and copies that
run one pixel at a time, two additions and two shifts a pixel.

With Stretch.safe set (the "Safe painting" setting) nothing is written
through a pointer and Stretch.can says no, so the caller draws the outline
instead.

No KOReader requires, only the FFI and bit.
]]

local ffi = require("ffi")

local ceil, floor, max, min = math.ceil, math.floor, math.max, math.min
local rshift = require("bit").rshift

local Stretch = {}

-- Write nothing through pointers (the "Safe painting" setting).
Stretch.safe = false

local uint8pt = ffi.typeof("uint8_t *")
local uint16pt = ffi.typeof("uint16_t *")
local uint32pt = ffi.typeof("uint32_t *")

-- The source column of each destination column of one call, grown when a
-- wider rect comes; never shrunk, so a frame allocates nothing.
local cols, cols_n = nil, 0

local function columns(n)
    if n > cols_n then
        cols_n = math.max(n, 2 * cols_n)
        cols = ffi.new("int32_t[?]", cols_n)
    end
    return cols
end

-- Bytes per pixel of a buffer Stretch can write, or nil.
local function pixel_bytes(bb)
    local bpp = bb.getBpp and bb:getBpp()
    if bpp == 8 or bpp == 16 or bpp == 24 or bpp == 32 then
        return bpp / 8
    end
    return nil
end

-- True when Stretch.blit can copy src into dst.
function Stretch.can(dst, src)
    if Stretch.safe or not (dst.data and src.data and dst.stride and src.stride) then
        return false
    end
    if dst:getType() ~= src:getType() or dst:getRotation() ~= 0 or src:getRotation() ~= 0
        or dst:getInverse() ~= src:getInverse() then
        return false
    end
    local bytes = pixel_bytes(dst)
    if not bytes then
        return false
    end
    -- Typed pointers index whole pixels, so a stride must hold whole
    -- pixels of 16 and 32 bit.
    if bytes ~= 3 and (tonumber(dst.stride) % bytes ~= 0 or tonumber(src.stride) % bytes ~= 0) then
        return false
    end
    return true
end

-- Paints the rect x1 <= x < x2, y1 <= y < y2 of dst (whole pixels, inside
-- dst) from src: the destination pixel (x, y) takes the source pixel
-- (floor((x + 0.5 - fx) * kx), floor((y + 0.5 - fy) * ky)), held inside
-- src. So (fx, fy) is where the top left corner of src lands in dst, and
-- kx and ky are source pixels per destination pixel. Call Stretch.can
-- first. Returns the number of pixels written.
function Stretch.blit(dst, x1, y1, x2, y2, src, fx, fy, kx, ky)
    local n = x2 - x1
    if n <= 0 or y2 <= y1 then
        return 0
    end
    local sw, sh = src:getWidth(), src:getHeight()
    local col = columns(n)
    for i = 0, n - 1 do
        local c = floor((x1 + i + 0.5 - fx) * kx)
        if c < 0 then
            c = 0
        elseif c >= sw then
            c = sw - 1
        end
        col[i] = c
    end
    local bytes = pixel_bytes(dst)
    local dstride, sstride = tonumber(dst.stride), tonumber(src.stride)
    local dbytes = ffi.cast(uint8pt, dst.data)
    local sbytes = ffi.cast(uint8pt, src.data)
    local row_bytes = n * bytes
    local last_row, last_off = -1, 0
    for y = y1, y2 - 1 do
        local r = floor((y + 0.5 - fy) * ky)
        if r < 0 then
            r = 0
        elseif r >= sh then
            r = sh - 1
        end
        -- Byte offset of the row's first pixel in dst.
        local doff = y * dstride + x1 * bytes
        if r == last_row then
            ffi.copy(dbytes + doff, dbytes + last_off, row_bytes)
        else
            if bytes == 4 then
                local d, s = ffi.cast(uint32pt, dst.data), ffi.cast(uint32pt, src.data)
                local di, si = doff / 4, r * sstride / 4
                for i = 0, n - 1 do
                    d[di + i] = s[si + col[i]]
                end
            elseif bytes == 1 then
                local si = r * sstride
                for i = 0, n - 1 do
                    dbytes[doff + i] = sbytes[si + col[i]]
                end
            elseif bytes == 2 then
                local d, s = ffi.cast(uint16pt, dst.data), ffi.cast(uint16pt, src.data)
                local di, si = doff / 2, r * sstride / 2
                for i = 0, n - 1 do
                    d[di + i] = s[si + col[i]]
                end
            else
                local si = r * sstride
                for i = 0, n - 1 do
                    local s, d = si + 3 * col[i], doff + 3 * i
                    dbytes[d] = sbytes[s]
                    dbytes[d + 1] = sbytes[s + 1]
                    dbytes[d + 2] = sbytes[s + 2]
                end
            end
            last_row, last_off = r, doff
        end
    end
    return n * (y2 - y1)
end

-- Stretch.turned keeps source positions in fixed point, FIX (2 ^ SHIFT)
-- units a pixel, so a pixel's source column is a shift of a whole number:
-- math.floor is a function call in the JIT's code for 32 bit ARM (the
-- Kobo's), and a row of whole numbers is exact, so the ends of its run
-- are checked once and the pixels between them not at all.
local SHIFT = 16
local FIX = 2 ^ SHIFT

-- Narrows the run lo <= i <= hi of whole numbers to where a + d * i
-- (whole numbers) lies in 0 .. size - 1. The bounds are worked out in
-- floating point a pixel wide and then checked exactly at the ends; a +
-- d * i only grows or only shrinks, so every i between two ends inside
-- is inside too.
local function narrow(lo, hi, a, d, size)
    local last = size - 1
    if d > 0 then
        lo, hi = max(lo, ceil(-a / d) - 1), min(hi, floor((last - a) / d) + 1)
    elseif d < 0 then
        lo, hi = max(lo, ceil((last - a) / d) - 1), min(hi, floor(-a / d) + 1)
    elseif a < 0 or a > last then
        return 1, 0
    end
    while lo <= hi and (a + d * lo < 0 or a + d * lo > last) do
        lo = lo + 1
    end
    while hi >= lo and (a + d * hi < 0 or a + d * hi > last) do
        hi = hi - 1
    end
    return lo, hi
end

-- Paints the rect x1 <= x < x2, y1 <= y < y2 of dst (whole pixels, inside
-- dst) from src through an affine map: the destination pixel whose centre
-- is (X, Y) takes the source pixel (floor(u), floor(v)), where
-- u = u0 + ux * X + uy * Y and v = v0 + vx * X + vy * Y, when that lies
-- inside src; the other pixels stay as they are. Along a row u and v step
-- by ux and vx rounded to 1 / FIX of a pixel, so across a whole screen a
-- position strays less than a hundredth of a pixel. Sources of 32768
-- pixels or more a side are not painted (the copies images.lua makes are
-- the size of the screen at most). Call Stretch.can first. Returns the
-- number of pixels written.
function Stretch.turned(dst, x1, y1, x2, y2, src, u0, ux, uy, v0, vx, vy)
    local n = x2 - x1
    local sw, sh = src:getWidth(), src:getHeight()
    if n <= 0 or y2 <= y1 or sw >= 32768 or sh >= 32768 then
        return 0
    end
    local bytes = pixel_bytes(dst)
    local dstride, sstride = tonumber(dst.stride), tonumber(src.stride)
    local ptype = bytes == 4 and uint32pt or bytes == 2 and uint16pt or uint8pt
    local d, s = ffi.cast(ptype, dst.data), ffi.cast(ptype, src.data)
    -- Pixels a row of each buffer (for 3 bytes a pixel: bytes a row).
    local per = bytes == 3 and 1 or bytes
    local dpitch, spitch = dstride / per, sstride / per
    local du, dv = floor(ux * FIX + 0.5), floor(vx * FIX + 0.5)
    local uw, vh = sw * FIX, sh * FIX
    local X = x1 + 0.5
    local written = 0
    for y = y1, y2 - 1 do
        local Y = y + 0.5
        local ur, vr = floor((u0 + ux * X + uy * Y) * FIX), floor((v0 + vx * X + vy * Y) * FIX)
        local lo, hi = narrow(0, n - 1, ur, du, uw)
        lo, hi = narrow(lo, hi, vr, dv, vh)
        if lo <= hi then
            local u, v = ur + du * lo, vr + dv * lo
            if bytes == 3 then
                local di = y * dstride + 3 * (x1 + lo)
                for _ = lo, hi do
                    local si = rshift(v, SHIFT) * sstride + 3 * rshift(u, SHIFT)
                    d[di], d[di + 1], d[di + 2] = s[si], s[si + 1], s[si + 2]
                    di, u, v = di + 3, u + du, v + dv
                end
            else
                local drow = y * dpitch + x1
                for i = lo, hi do
                    d[drow + i] = s[rshift(v, SHIFT) * spitch + rshift(u, SHIFT)]
                    u, v = u + du, v + dv
                end
            end
            written = written + hi - lo + 1
        end
    end
    return written
end

return Stretch
