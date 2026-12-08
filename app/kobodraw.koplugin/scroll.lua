--[[
Moves the picture in a BlitBuffer by whole pixels, in place, so a drag
frame only has to render the strips the move uncovered.

Scroll.shift works on buffers in rotation 0 with whole bytes per pixel (8,
16, 24 or 32 bit), which is how the canvas buffer is made: one memmove per
row, rows taken in the order that never overwrites a row still to be
read. Scroll.exposed lists the rects a move leaves without a picture.

No KOReader requires, only the FFI.
]]

local ffi = require("ffi")

local abs = math.abs

local Scroll = {}

-- Set by the "Safe painting" setting: no picture is moved in place, so a
-- drag frame renders the whole screen.
Scroll.safe = false

local uint8pt = ffi.typeof("uint8_t *")

-- True when Scroll.shift can move this buffer's picture.
function Scroll.can_shift(bb)
    if Scroll.safe or bb:getRotation() ~= 0 then
        return false
    end
    local bpp = bb:getBpp()
    return bpp % 8 == 0
end

-- Moves the picture in bb by (dx, dy) pixels: the pixel at (x, y) goes to
-- (x + dx, y + dy). What moves out is lost; the uncovered strips keep
-- stale pixels (see Scroll.exposed). With `top` and `height` only the band
-- of rows from top to top + height - 1 moves, within itself, and the rows
-- outside it stay as they are. Returns false, changing nothing, when the
-- buffer cannot be moved in place.
function Scroll.shift(bb, dx, dy, top, height)
    if not Scroll.can_shift(bb) then
        return false
    end
    top = top or 0
    local w, h = bb:getWidth(), height or (bb:getHeight() - top)
    if abs(dx) >= w or abs(dy) >= h then
        return true
    end
    if dx == 0 and dy == 0 then
        return true
    end
    local bytes = bb:getBpp() / 8
    local stride = tonumber(bb.stride)
    local data = ffi.cast(uint8pt, bb.data) + top * stride
    -- Bytes of a row that survive, where they are read and where written.
    local n = (w - abs(dx)) * bytes
    local src_x = (dx < 0 and -dx or 0) * bytes
    local dst_x = (dx > 0 and dx or 0) * bytes
    local rows = h - abs(dy)
    if dy > 0 then
        -- Down: start at the bottom so no row is overwritten before it is read.
        for i = rows - 1, 0, -1 do
            ffi.copy(data + (i + dy) * stride + dst_x, data + i * stride + src_x, n)
        end
    elseif dy < 0 then
        for i = 0, rows - 1 do
            ffi.copy(data + i * stride + dst_x, data + (i - dy) * stride + src_x, n)
        end
    else
        -- Same row: source and destination overlap, which needs memmove.
        for i = 0, rows - 1 do
            local row = data + i * stride
            ffi.C.memmove(row + dst_x, row + src_x, n)
        end
    end
    return true
end

-- Writes the rects of a w x h buffer that a move by (dx, dy) leaves
-- uncovered into out as x, y, w, h, ... and returns how many: none for no
-- move, the whole buffer when the move is as large as the buffer, else a
-- full width strip at the top or bottom and a strip at the left or right
-- of the rows between. With `top` the buffer is a band of rows that starts
-- there, as for Scroll.shift, and the rects are given in the whole
-- buffer.
function Scroll.exposed(w, h, dx, dy, out, top)
    top = top or 0
    if abs(dx) >= w or abs(dy) >= h then
        out[1], out[2], out[3], out[4] = 0, top, w, h
        return 1
    end
    local n = 0
    local y0, y1 = top, top + h
    if dy > 0 then
        out[1], out[2], out[3], out[4] = 0, top, w, dy
        n, y0 = 1, top + dy
    elseif dy < 0 then
        out[1], out[2], out[3], out[4] = 0, top + h + dy, w, -dy
        n, y1 = 1, top + h + dy
    end
    if dx ~= 0 then
        local k = 4 * n
        out[k + 1] = dx > 0 and 0 or w + dx
        out[k + 2], out[k + 3], out[k + 4] = y0, abs(dx), y1 - y0
        n = n + 1
    end
    return n
end

pcall(ffi.cdef, "void *memmove(void *dest, const void *src, size_t n);")

return Scroll
