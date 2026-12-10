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

With Stretch.safe set (the "Safe painting" setting) nothing is written
through a pointer and Stretch.can says no, so the caller draws the outline
instead.

No KOReader requires, only the FFI.
]]

local ffi = require("ffi")

local floor = math.floor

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

return Stretch
