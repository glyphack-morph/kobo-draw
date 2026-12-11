local T = require("helper")
local ffi = require("ffi")
local StoredCopy = require("kobodraw.stored_copy")
local Images = require("kobodraw.images")
local Store = require("kobodraw.store")

-- The Kobo Libra Colour, held either way.
local SW, SH = 1264, 1680

-- A buffer with memory, as KOReader's: bpp 24 or 32, rows of `stride`
-- bytes (w * bpp / 8 plus pad).
local function buffer(w, h, bpp, pad)
    bpp = bpp or 24
    local row = w * bpp / 8
    local stride = row + (pad or 0)
    local bb = { w = w, h = h, bpp = bpp, stride = stride, data = ffi.new("uint8_t[?]", stride * h),
        bb_type = bpp == 24 and 4 or 5, freed = false }
    function bb:getWidth() return self.w end
    function bb:getHeight() return self.h end
    function bb:getBpp() return self.bpp end
    function bb:getType() return self.bb_type end
    function bb:getRotation() return 0 end
    function bb:getInverse() return 0 end
    function bb:free() self.freed = true end
    return bb
end

local function new_bb(w, h, bb_type)
    if bb_type ~= 4 and bb_type ~= 5 then
        error("unknown type")
    end
    return buffer(w, h, bb_type == 4 and 24 or 32)
end

-- Fills the pixel bytes (not the padding) with a pattern that compresses
-- but is not flat.
local function fill(bb)
    local row = bb.w * bb.bpp / 8
    for y = 0, bb.h - 1 do
        for i = 0, row - 1 do
            bb.data[y * bb.stride + i] = (i * 7 + y * 13 + math.floor(i / 50)) % 251
        end
    end
    return bb
end

local function same_pixels(a, b)
    local row = a.w * a.bpp / 8
    if a.w ~= b.w or a.h ~= b.h or a.bpp ~= b.bpp then
        return false
    end
    for y = 0, a.h - 1 do
        if ffi.C.memcmp(a.data + y * a.stride, b.data + y * b.stride, row) ~= 0 then
            return false
        end
    end
    return true
end

pcall(ffi.cdef, "int memcmp(const void *, const void *, size_t);")

local has_zstd = StoredCopy.ZSTD.pack(ffi.new("uint8_t[4]"), 4) ~= nil

-- Runs fn with each codec this machine has.
local function each_codec(fn)
    local codecs = { StoredCopy.RAW }
    if has_zstd then
        codecs[2] = StoredCopy.ZSTD
    end
    local old = StoredCopy.packer
    for _, codec in ipairs(codecs) do
        StoredCopy.packer = codec
        local ok, err = pcall(fn, codec)
        StoredCopy.packer = old
        if not ok then
            error(codec.name .. ": " .. tostring(err), 0)
        end
    end
end

local function tmp_dir()
    local dir = os.tmpname()
    os.remove(dir)
    os.execute('mkdir -p "' .. dir .. '"')
    return dir
end

local function exists(path)
    local f = io.open(path, "rb")
    if f then
        f:close()
    end
    return f ~= nil
end

local function read_all(path)
    local f = assert(io.open(path, "rb"))
    local data = f:read("*a")
    f:close()
    return data
end

T.case("the copy size comes from the screen, either way round, and only shrinks", function()
    -- The pictures of the picture speed test and the shapes around them.
    for _, c in ipairs({
        { 2560, 1600, 1680, 1050 }, -- Mac screen capture: the long side fills the long side
        { 3456, 2234, 1680, 1086 }, -- 16 inch Mac capture
        { 1600, 2560, 1050, 1680 }, -- the same turned
        { 4096, 4096, 1264, 1264 }, -- square: the short side limits
        { 800, 5000, 269, 1680 }, -- a tall strip
        { 1681, 1000, 1680, 999 }, -- just larger than the screen
    }) do
        local w, h = StoredCopy.size(c[1], c[2], SW, SH)
        T.eq(w, c[3], c[1] .. "x" .. c[2])
        T.eq(h, c[4], c[1] .. "x" .. c[2])
        -- The screen turned gives the same copy.
        local w2, h2 = StoredCopy.size(c[1], c[2], SH, SW)
        T.eq(w2, w)
        T.eq(h2, h)
    end
    -- Pictures the screen shows whole at their own size: no copy.
    for _, c in ipairs({ { 1280, 800 }, { 1600, 1200 }, { 1600, 1100 }, { 1264, 1680 }, { 1680, 1264 },
        { 1280, 326 }, { 800, 600 }, { 1, 1 } }) do
        T.eq(StoredCopy.size(c[1], c[2], SW, SH), nil, c[1] .. "x" .. c[2])
    end
    T.eq(StoredCopy.size(nil, 10, SW, SH), nil)
    T.eq(StoredCopy.size(0, 10, SW, SH), nil)
    T.eq(StoredCopy.size(3000, 2000, 0, SH), nil)
end)

T.case("a copy reads back pixel for pixel, padded rows included, with each codec", function()
    each_codec(function(codec)
        for _, b in ipairs({ { 100, 40, 24, 0 }, { 37, 11, 24, 5 }, { 30, 20, 32, 0 }, { 30, 20, 32, 8 } }) do
            local bb = fill(buffer(b[1], b[2], b[3], b[4]))
            local pw, ph = b[1] * 20, b[2] * 20
            -- A screen on which pw by ph shrinks to exactly the buffer.
            local data = assert(StoredCopy.encode(bb, pw, ph, "bgr"))
            local hd = StoredCopy.header(data)
            T.eq(hd.codec, codec.name)
            T.eq(hd.order, "bgr")
            T.eq(hd.bytes, b[1] * b[2] * b[3] / 8)
            T.eq(hd.offset + hd.stored, #data)
            local sw, sh = b[1], b[2]
            local back = assert(StoredCopy.decode(data, sw, sh, "bgr", new_bb))
            T.truthy(same_pixels(bb, back), "pixels differ")
            T.eq(back:getType(), bb:getType())
            -- Rows without padding on disk.
            T.eq(back.stride, b[1] * b[3] / 8)
        end
    end)
end)

T.case("zstd packs a screen capture's copy to a fraction of its pixels", function()
    if not has_zstd then
        return
    end
    T.eq(StoredCopy.codec_name(), "zstd")
    local bb = fill(buffer(400, 250, 24))
    local data = assert(StoredCopy.encode(bb, 4000, 2500, "rgb"))
    T.truthy(#data < 400 * 250 * 3 / 4, "zstd should pack a patterned picture")
end)

T.case("a broken or foreign copy does not count", function()
    each_codec(function(codec)
        local bb = fill(buffer(60, 30, 24))
        -- On a 60 x 60 screen a 120 x 60 picture shrinks to 60 x 30.
        local good = assert(StoredCopy.encode(bb, 120, 60, "rgb"))
        T.truthy(StoredCopy.decode(good, 60, 60, "rgb", new_bb))
        local cases = {
            { "cut short", good:sub(1, -2) },
            { "half written", good:sub(1, math.floor(#good / 2)) },
            { "header only", good:sub(1, StoredCopy.header(good).offset) },
            { "a byte too many", good .. "x" },
            { "empty", "" },
            { "not a copy", "\137PNG\r\n\26\n" .. good:sub(9) },
            { "another version", (good:gsub("^KDPC 1 ", "KDPC 2 ")) },
            { "another codec", (good:gsub("^KDPC 1 %a+ ", "KDPC 1 lzma ")) },
            -- 120 x 80 shrinks to 60 x 40 here, not 60 x 30.
            { "a picture whose copy is another size", (good:gsub("^(KDPC 1 %a+ %a+ %d+) 120 60 ", "%1 120 80 ")) },
            { "a size the rule does not give", (good:gsub("^(KDPC 1 %a+ %a+ %d+ 120 60) 60 30 ", "%1 60 31 ")) },
            { "pixel bytes for another type", (good:gsub("^(KDPC 1 %a+ %a+) 4 ", "%1 5 ")) },
            { "an unknown type", (good:gsub("^(KDPC 1 %a+ %a+) 4 ", "%1 9 ")) },
        }
        for _, c in ipairs(cases) do
            T.falsy(StoredCopy.decode(c[2], 60, 60, "rgb", new_bb), c[1])
        end
        -- Made for another screen or pixel order.
        T.falsy(StoredCopy.decode(good, 50, 50, "rgb", new_bb), "another screen")
        T.falsy(StoredCopy.decode(good, 60, 60, "bgr", new_bb), "another order")
        -- zstd checks its pixels: a flipped byte in the middle is caught.
        if codec == StoredCopy.ZSTD then
            local at = StoredCopy.header(good).offset + math.floor((#good - StoredCopy.header(good).offset) / 2)
            local bad = good:sub(1, at - 1) .. string.char((good:byte(at) + 1) % 256) .. good:sub(at + 1)
            T.falsy(StoredCopy.decode(bad, 60, 60, "rgb", new_bb), "a flipped byte")
        end
    end)
end)

T.case("a copy is written through a temporary file, and a failed write leaves the old one", function()
    local dir = tmp_dir()
    local path = dir .. "/abcd." .. Store.COPY_EXT
    local bb = fill(buffer(60, 30, 24))
    local n = assert(Images.write_copy(path, bb, 120, 60, "rgb", Store.write_atomic))
    T.eq(n, #read_all(path))
    T.falsy(exists(path .. ".tmp"), "no temporary file left")
    T.truthy(StoredCopy.looks_made(path, 120, 60, 60, 60, "rgb"))
    T.falsy(StoredCopy.looks_made(path, 120, 61, 60, 60, "rgb"), "another picture")
    T.falsy(StoredCopy.looks_made(path, 120, 60, 60, 60, "bgr"), "another order")
    T.falsy(StoredCopy.looks_made(dir .. "/none.copy", 120, 60, 60, 60, "rgb"))
    local back = assert(Images.read_copy(path, 60, 60, "rgb", new_bb))
    T.truthy(same_pixels(bb, back))
    local before = read_all(path)
    -- A write that fails, as on a full disk: the old copy stays whole.
    local other = fill(buffer(60, 30, 24))
    other.data[0] = 99
    local ok = Images.write_copy(path, other, 120, 60, "rgb", function() return false, "disk full" end)
    T.eq(ok, nil)
    T.eq(read_all(path), before)
    -- A writer that died half way: only the temporary file holds the
    -- half, and it is not the copy.
    local f = assert(io.open(path .. ".tmp", "wb"))
    f:write(before:sub(1, 100))
    f:close()
    T.truthy(Images.read_copy(path, 60, 60, "rgb", new_bb))
    -- A copy cut short on disk (written in place by something else) is
    -- caught by the cheap check and by the read.
    f = assert(io.open(path, "wb"))
    f:write(before:sub(1, #before - 10))
    f:close()
    T.falsy(StoredCopy.looks_made(path, 120, 60, 60, 60, "rgb"))
    T.falsy(Images.read_copy(path, 60, 60, "rgb", new_bb))
    -- Into a folder that is not there: nothing written, nothing left.
    T.eq(Images.write_copy(dir .. "/gone/abcd.copy", bb, 120, 60, "rgb", Store.write_atomic), nil)
    T.falsy(exists(dir .. "/gone/abcd.copy.tmp"))
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("buffers a copy cannot hold are refused", function()
    local bb = fill(buffer(20, 10, 24))
    bb.getRotation = function() return 1 end
    T.eq(StoredCopy.encode(bb, 40, 20, "rgb"), nil)
    local grey = buffer(20, 10, 24)
    grey.getBpp = function() return 4 end
    T.eq(StoredCopy.encode(grey, 40, 20, "rgb"), nil)
end)
