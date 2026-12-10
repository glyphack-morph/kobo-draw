--[[
A small real PNG encoder and decoder for the tests, standing in for
KOReader's ffi/png (lodepng): stored (uncompressed) deflate blocks, filter
0 on every row. The files are valid PNG that any reader opens; decode()
reads back only what encode() writes.

  PngWriter.install(on_write)  makes require("ffi/png").encodeToFile write real PNGs
  PngWriter.decode(s)   -> { w, h, n, pixel = function(x, y) -> r, g, b, a }
]]

local ffi = require("ffi")
local bit = require("bit")

local PngWriter = {}

local CRC = {}
for i = 0, 255 do
    local c = i
    for _ = 1, 8 do
        if bit.band(c, 1) == 1 then
            c = bit.bxor(0xEDB88320, bit.rshift(c, 1))
        else
            c = bit.rshift(c, 1)
        end
    end
    CRC[i] = c
end

local function crc32(s)
    local c = 0xFFFFFFFF
    for i = 1, #s do
        c = bit.bxor(CRC[bit.band(bit.bxor(c, s:byte(i)), 0xFF)], bit.rshift(c, 8))
    end
    c = bit.bxor(c, 0xFFFFFFFF)
    if c < 0 then
        c = c + 4294967296
    end
    return c
end

local function u32(v)
    return string.char(math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256,
        math.floor(v / 256) % 256, v % 256)
end

local function chunk(kind, data)
    return u32(#data) .. kind .. data .. u32(crc32(kind .. data))
end

local function adler32(s)
    local a, b = 1, 0
    for i = 1, #s do
        a = (a + s:byte(i)) % 65521
        b = (b + a) % 65521
    end
    return b * 65536 + a
end

local COLOR_TYPE = { [1] = 0, [2] = 4, [3] = 2, [4] = 6 }

-- PNG bytes of w by h pixels of n bytes each at mem (a uint8_t pointer).
function PngWriter.encode(mem, w, h, n)
    local p = ffi.cast("const uint8_t *", mem)
    local rows = {}
    for y = 0, h - 1 do
        rows[#rows + 1] = "\0" .. ffi.string(p + y * w * n, w * n)
    end
    local raw = table.concat(rows)
    local blocks = {}
    local pos = 1
    repeat
        local part = raw:sub(pos, pos + 65534)
        pos = pos + #part
        local final = pos > #raw and 1 or 0
        local len = #part
        blocks[#blocks + 1] = string.char(final, len % 256, math.floor(len / 256),
            (65535 - len) % 256, math.floor((65535 - len) / 256)) .. part
    until pos > #raw
    local zdata = "\120\1" .. table.concat(blocks) .. u32(adler32(raw))
    local ihdr = u32(w) .. u32(h) .. string.char(8, COLOR_TYPE[n], 0, 0, 0)
    return "\137PNG\r\n\26\n" .. chunk("IHDR", ihdr) .. chunk("IDAT", zdata) .. chunk("IEND", "")
end

-- Makes ffi/png's encodeToFile write real PNGs. Returns the list every
-- encoded picture is added to, as { path, w, h, n, png }; on_write(entry),
-- when given, is called for each.
function PngWriter.install(on_write)
    local written = {}
    local png = package.loaded["ffi/png"] or {}
    png.encodeToFile = function(filename, mem, w, h, n)
        local data = PngWriter.encode(mem, w, h, n)
        local f = assert(io.open(filename, "wb"))
        f:write(data)
        f:close()
        local entry = { path = filename, w = w, h = h, n = n, png = data }
        written[#written + 1] = entry
        if on_write then
            on_write(entry)
        end
        return true
    end
    package.loaded["ffi/png"] = png
    return written
end

-- Reads back a PNG made by encode().
function PngWriter.decode(s)
    assert(s:sub(1, 8) == "\137PNG\r\n\26\n", "not a PNG")
    local function be32(i)
        local a, b, c, d = s:byte(i, i + 3)
        return ((a * 256 + b) * 256 + c) * 256 + d
    end
    local pos = 9
    local w, h, n
    local idat = {}
    while pos <= #s do
        local len = be32(pos)
        local kind = s:sub(pos + 4, pos + 7)
        local data = s:sub(pos + 8, pos + 7 + len)
        if kind == "IHDR" then
            w, h = be32(pos + 8), be32(pos + 12)
            local ct = data:byte(10)
            for k, v in pairs(COLOR_TYPE) do
                if v == ct then
                    n = k
                end
            end
        elseif kind == "IDAT" then
            idat[#idat + 1] = data
        end
        pos = pos + 12 + len
    end
    local z = table.concat(idat)
    local out = {}
    local i = 3
    while true do
        local final = z:byte(i)
        local len = z:byte(i + 1) + z:byte(i + 2) * 256
        out[#out + 1] = z:sub(i + 5, i + 4 + len)
        i = i + 5 + len
        if final % 2 == 1 then
            break
        end
    end
    local raw = table.concat(out)
    local row = w * n + 1
    return {
        w = w, h = h, n = n,
        pixel = function(x, y)
            local at = y * row + 2 + x * n
            if n == 4 then
                return raw:byte(at, at + 3)
            elseif n == 3 then
                local r, g, b = raw:byte(at, at + 2)
                return r, g, b, 255
            end
            local v = raw:byte(at)
            return v, v, v, 255
        end,
    }
end

return PngWriter
