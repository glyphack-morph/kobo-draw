--[[
A small stand-in for KOReader's RGB32 BlitBuffer, enough for the raster
painter and the renderer under plain LuaJIT: the fields w, h,
pixel_stride, stride, data and the methods the plugin calls on a canvas
buffer. paintRectRGB32 is a plain loop over logical pixels that honours the
rotation, so it is a slow but trustworthy reference.

FakeBB.new(w, h, rotation, inverse) makes a buffer whose logical size is
w x h; with rotation 1 or 3 its memory is h pixels wide, as in KOReader.
]]

local ffi = require("ffi")

if not pcall(ffi.typeof, "ColorRGB32") then
    ffi.cdef[[
typedef struct ColorRGB32 {
    uint8_t r;
    uint8_t g;
    uint8_t b;
    uint8_t alpha;
} ColorRGB32;
]]
end

local FakeBB = {}
FakeBB.__index = FakeBB

FakeBB.TYPE_BBRGB32 = 5
FakeBB.TYPE_BB8 = 1

function FakeBB.color(r, g, b)
    return ffi.new("ColorRGB32", r, g, b, 0xFF)
end

function FakeBB.new(w, h, rotation, inverse, bb_type)
    rotation = rotation or 0
    local pw, ph = w, h
    if rotation % 2 == 1 then
        pw, ph = h, w
    end
    local data = ffi.new("uint32_t[?]", pw * ph)
    ffi.fill(data, pw * ph * 4, 0xFF)
    return setmetatable({
        w = pw, h = ph, pixel_stride = pw, stride = pw * 4,
        data = data, rotation = rotation, inverse = inverse or 0,
        bb_type = bb_type or FakeBB.TYPE_BBRGB32,
        rects = 0,
    }, FakeBB)
end

function FakeBB:getType() return self.bb_type end
function FakeBB:getRotation() return self.rotation end
function FakeBB:getInverse() return self.inverse end
function FakeBB:getBpp() return 32 end

function FakeBB:getWidth()
    return self.rotation % 2 == 1 and self.h or self.w
end

function FakeBB:getHeight()
    return self.rotation % 2 == 1 and self.w or self.h
end

-- Physical index of a logical pixel, as in KOReader's getPhysicalCoordinates.
function FakeBB:index(x, y)
    local r, w, h = self.rotation, self.w, self.h
    local px, py = x, y
    if r == 1 then
        px, py = w - y - 1, x
    elseif r == 2 then
        px, py = w - x - 1, h - y - 1
    elseif r == 3 then
        px, py = y, h - x - 1
    end
    return py * self.pixel_stride + px
end

local function pack(c, inverse)
    local r, g, b = c.r, c.g, c.b
    if inverse == 1 then
        r, g, b = 255 - r, 255 - g, 255 - b
    end
    return r + g * 0x100 + b * 0x10000 + c.alpha * 0x1000000
end

function FakeBB:paintRectRGB32(x, y, w, h, c)
    self.rects = self.rects + 1
    local W, H = self:getWidth(), self:getHeight()
    local x1, y1 = math.max(x, 0), math.max(y, 0)
    local x2, y2 = math.min(x + w, W), math.min(y + h, H)
    local v = pack(c, self.inverse)
    for yy = y1, y2 - 1 do
        for xx = x1, x2 - 1 do
            self.data[self:index(xx, yy)] = v
        end
    end
end

function FakeBB:paintRect(x, y, w, h)
    self:paintRectRGB32(x, y, w, h, FakeBB.color(0xFF, 0xFF, 0xFF))
end

-- The packed value of a logical pixel.
function FakeBB:pixel(x, y)
    return self.data[self:index(x, y)]
end

-- Copies a logical rect from another buffer of the same size.
function FakeBB:blitFrom(src, dx, dy, sx, sy, w, h)
    for j = 0, h - 1 do
        for i = 0, w - 1 do
            self.data[self:index(dx + i, dy + j)] = src.data[src:index(sx + i, sy + j)]
        end
    end
end

function FakeBB:fill(v)
    for i = 0, self.w * self.h - 1 do
        self.data[i] = v
    end
end

-- Logical position of the first pixel that differs from `other`, or nil.
function FakeBB:diff(other)
    local W, H = self:getWidth(), self:getHeight()
    for y = 0, H - 1 do
        for x = 0, W - 1 do
            if self:pixel(x, y) ~= other:pixel(x, y) then
                return x, y
            end
        end
    end
    return nil
end

function FakeBB:free() end

return FakeBB
