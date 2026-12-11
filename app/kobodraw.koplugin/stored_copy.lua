--[[
Stored copies of large pictures. A picture larger than the screen can show
gets a copy at screen size, made once on the tablet and kept next to the
picture as <notes folder>/<note id>.files/<file id>.copy (Store:copy_path).
The note keeps the original, which sync, export and share use; only the
picture painter (images.lua) reads the copy, so a large picture loads
without decoding its PNG or JPEG and is scaled from far fewer pixels. A
file id never changes its bytes, so a copy never goes stale; it is made
again only when it is broken or was made for another screen size or pixel
order.

The size: the largest the whole picture can be on this screen, turned
either way. A w by h picture on a screen whose sides are long and short is
scaled by the larger of min(long / w, short / h) and min(short / w,
long / h); a picture that factor would not shrink gets no copy. On the
Kobo Libra Colour (1264 x 1680) a 2560 x 1600 Mac screen capture becomes
1680 x 1050 (5.0 MB decoded instead of 11.7 MB) and a 3456 x 2234 one
1680 x 1086, while 1280 x 800 and 1600 x 1200 pictures get none. Zoomed in
further than that a picture looks softer; where it is placed in the note
does not matter, since that changes with every resize.

The file: one header line, then the pixels exactly as the decoder gave
them (KOReader's buffer type, rows without padding), packed with zstd
(KOReader's libzstd, level 3, with zstd's checksum of the pixels) or,
where that library cannot be loaded, stored as they are:

  KDPC 1 <codec> <order> <type> <picture w> <picture h> <w> <h> <bytes> <stored>

codec is zstd or raw, order rgb or bgr (the pixel order the decoder gives
on this tablet), type KOReader's BlitBuffer type number, picture w and h
the original's size, w and h the copy's, bytes the size of its pixels and
stored the number of bytes that follow the header line. A copy counts only
when its header is whole, its size is the one this screen asks of the
picture, the order matches, all stored bytes are there and they unpack to
exactly the pixels (zstd checks its checksum); anything else counts as no
copy, and the original is decoded instead. The caller writes the file
through a temporary file and a rename (Store.write_atomic), so a crash
leaves no half copy.

No KOReader requires: the zstd library is loaded through the FFI.
]]

local ffi = require("ffi")

local floor, max, min = math.floor, math.max, math.min

local StoredCopy = {}

StoredCopy.MAGIC = "KDPC"
StoredCopy.VERSION = 1
-- zstd's compression level: its default, which KOReader uses as well.
StoredCopy.LEVEL = 3
-- Bytes enough for any header line.
StoredCopy.HEADER_MAX = 160

pcall(ffi.cdef, "void *malloc(size_t); void free(void *);")

-- The size of the stored copy of a w by h picture on a screen of sw by sh
-- pixels, or nil when the picture is not larger than the screen can show.
function StoredCopy.size(w, h, sw, sh)
    if not (w and h and sw and sh) or w <= 0 or h <= 0 or sw <= 0 or sh <= 0 then
        return nil
    end
    local long, short = max(sw, sh), min(sw, sh)
    local f = max(min(long / w, short / h), min(short / w, long / h))
    if f >= 1 then
        return nil
    end
    return max(1, floor(w * f + 0.5)), max(1, floor(h * f + 0.5))
end

-- Codecs: pack(ptr, n) returns a string of the n bytes at ptr packed, or
-- nil and why; unpack(data, offset, length, dst, n) unpacks the length
-- bytes of data from offset into the n bytes at dst and returns true only
-- when they are exactly those n bytes.

local uint8pt = ffi.typeof("const uint8_t *")

local Raw = { name = "raw" }

function Raw.pack(ptr, n)
    return ffi.string(ptr, n)
end

function Raw.unpack(data, offset, length, dst, n)
    if length ~= n then
        return false
    end
    ffi.copy(dst, ffi.cast(uint8pt, data) + offset, n)
    return true
end

StoredCopy.RAW = Raw

-- zstd through the FFI: KOReader's declarations (ffi/zstd_h) and library
-- (ffi.loadlib) on the tablet, the system's libzstd elsewhere. The
-- advanced API gives the checksum.
local ZSTD_C_COMPRESSION_LEVEL, ZSTD_C_CHECKSUM_FLAG = 100, 201

local function load_zstd()
    pcall(require, "ffi/zstd_h")
    pcall(ffi.cdef, [[
size_t ZSTD_compressBound(size_t);
unsigned ZSTD_isError(size_t);
size_t ZSTD_decompress(void *, size_t, const void *, size_t);
]])
    pcall(ffi.cdef, [[
typedef struct ZSTD_CCtx_s ZSTD_CCtx;
ZSTD_CCtx *ZSTD_createCCtx(void);
size_t ZSTD_freeCCtx(ZSTD_CCtx *);
size_t ZSTD_CCtx_setParameter(ZSTD_CCtx *, int, int);
size_t ZSTD_compress2(ZSTD_CCtx *, void *, size_t, const void *, size_t);
]])
    local tries = {
        function() return ffi.loadlib("zstd", "1") end,
        function() return ffi.load("zstd") end,
        function() return ffi.load("libzstd.so.1") end,
    }
    for _, try in ipairs(tries) do
        local ok, lib = pcall(try)
        if ok and lib and pcall(function() return lib.ZSTD_compress2 and lib.ZSTD_decompress end) then
            return lib
        end
    end
    return nil
end

local zstd_lib, zstd_tried, cctx = nil, false, nil

local function zstd()
    if not zstd_tried then
        zstd_tried = true
        zstd_lib = load_zstd()
    end
    return zstd_lib
end

local Zstd = { name = "zstd" }

function Zstd.pack(ptr, n)
    local lib = zstd()
    if not lib then
        return nil, "no zstd"
    end
    if not cctx then
        cctx = lib.ZSTD_createCCtx()
        if cctx == nil then
            cctx = nil
            return nil, "no zstd context"
        end
        ffi.gc(cctx, lib.ZSTD_freeCCtx)
        lib.ZSTD_CCtx_setParameter(cctx, ZSTD_C_COMPRESSION_LEVEL, StoredCopy.LEVEL)
        lib.ZSTD_CCtx_setParameter(cctx, ZSTD_C_CHECKSUM_FLAG, 1)
    end
    local cap = lib.ZSTD_compressBound(n)
    local buf = ffi.C.malloc(cap)
    if buf == nil then
        return nil, "no memory"
    end
    local len = lib.ZSTD_compress2(cctx, buf, cap, ptr, n)
    local out
    if lib.ZSTD_isError(len) == 0 then
        out = ffi.string(buf, len)
    end
    ffi.C.free(buf)
    if not out then
        return nil, "zstd failed"
    end
    return out
end

function Zstd.unpack(data, offset, length, dst, n)
    local lib = zstd()
    if not lib then
        return false
    end
    local got = lib.ZSTD_decompress(dst, n, ffi.cast(uint8pt, data) + offset, length)
    return lib.ZSTD_isError(got) == 0 and tonumber(got) == n
end

StoredCopy.ZSTD = Zstd

-- The codec new copies are written with: zstd when its library loads,
-- else raw. A test may set it.
StoredCopy.packer = nil

local function packer()
    if StoredCopy.packer then
        return StoredCopy.packer
    end
    return zstd() and Zstd or Raw
end

-- The name of the codec new copies are written with, "zstd" or "raw".
function StoredCopy.codec_name()
    return packer().name
end

local CODECS = { zstd = Zstd, raw = Raw }

-- The header line's fields, the offset of the bytes after it, or nil.
local PATTERN = "^KDPC (%d+) (%a+) (%a+) (%d+) (%d+) (%d+) (%d+) (%d+) (%d+) (%d+)\n()"

function StoredCopy.header(data)
    if type(data) ~= "string" then
        return nil
    end
    local version, codec, order, bb_type, pw, ph, w, h, bytes, stored, after =
        data:sub(1, StoredCopy.HEADER_MAX):match(PATTERN)
    if not version or tonumber(version) ~= StoredCopy.VERSION then
        return nil
    end
    return { codec = codec, order = order, bb_type = tonumber(bb_type), pw = tonumber(pw), ph = tonumber(ph),
        w = tonumber(w), h = tonumber(h), bytes = tonumber(bytes), stored = tonumber(stored), offset = after - 1 }
end

-- True when a header describes the copy this screen wants of the picture
-- (pw by ph, or the size the header gives when pw is nil) in this pixel
-- order, with a codec this tablet reads.
local function fits(hd, sw, sh, order, pw, ph)
    if hd.order ~= order or not CODECS[hd.codec] or (hd.codec == "zstd" and not zstd()) then
        return false
    end
    if pw and (hd.pw ~= pw or hd.ph ~= ph) then
        return false
    end
    local w, h = StoredCopy.size(hd.pw, hd.ph, sw, sh)
    return w == hd.w and h == hd.h
end

-- The file of a copy of `bb`, a picture of pw by ph pixels decoded and
-- scaled to the copy's size, in pixel order `order`. Returns the bytes, or
-- nil and why not.
function StoredCopy.encode(bb, pw, ph, order)
    local w, h = bb:getWidth(), bb:getHeight()
    local bpp = bb.getBpp and bb:getBpp()
    if not (bb.data and bb.stride and bpp and bpp % 8 == 0) then
        return nil, "buffer type without whole bytes per pixel"
    end
    if (bb.getRotation and bb:getRotation() ~= 0) or (bb.getInverse and bb:getInverse() ~= 0) then
        return nil, "turned or inverted buffer"
    end
    local row = w * bpp / 8
    local stride = tonumber(bb.stride)
    local n = row * h
    local ptr = ffi.cast(uint8pt, bb.data)
    local rows
    if stride ~= row then
        -- Rows with padding: packed into one block first.
        rows = ffi.C.malloc(n)
        if rows == nil then
            return nil, "no memory"
        end
        for y = 0, h - 1 do
            ffi.copy(ffi.cast("uint8_t *", rows) + y * row, ptr + y * stride, row)
        end
        ptr = ffi.cast(uint8pt, rows)
    end
    local codec = packer()
    local packed, err = codec.pack(ptr, n)
    if rows then
        ffi.C.free(rows)
    end
    if not packed then
        return nil, err
    end
    local head = string.format("%s %d %s %s %d %d %d %d %d %d %d\n", StoredCopy.MAGIC, StoredCopy.VERSION, codec.name,
        order or "rgb", tonumber(bb:getType()), pw, ph, w, h, n, #packed)
    return head .. packed
end

-- The copy in `data` as a new buffer from new_bb(w, h, type), when it is
-- the copy a screen of sw by sh wants in pixel order `order`. Returns the
-- buffer, or nil and why not.
function StoredCopy.decode(data, sw, sh, order, new_bb)
    local hd = StoredCopy.header(data)
    if not hd then
        return nil, "no header"
    end
    if not fits(hd, sw, sh, order or "rgb") then
        return nil, "made for another screen, pixel order or codec"
    end
    if #data ~= hd.offset + hd.stored then
        return nil, "cut short or too long"
    end
    local ok, bb = pcall(new_bb, hd.w, hd.h, hd.bb_type)
    if not (ok and bb) then
        return nil, "unknown buffer type"
    end
    if tonumber(bb.stride) * hd.h ~= hd.bytes or bb:getWidth() ~= hd.w then
        bb:free()
        return nil, "pixel bytes do not match the size"
    end
    if not CODECS[hd.codec].unpack(data, hd.offset, hd.stored, bb.data, hd.bytes) then
        bb:free()
        return nil, "broken pixels"
    end
    return bb
end

local function read_all(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local data = f:read("*a")
    f:close()
    return data
end

-- The copy at `path` (see decode), or nil and why not.
function StoredCopy.read(path, sw, sh, order, new_bb)
    local data = read_all(path)
    if not data then
        return nil, "no copy"
    end
    return StoredCopy.decode(data, sw, sh, order, new_bb)
end

-- True when the file at `path` looks like the copy of a pw by ph picture
-- this screen wants: its header only is read, so this is cheap and does
-- not check the pixels.
function StoredCopy.looks_made(path, pw, ph, sw, sh, order)
    local f = io.open(path, "rb")
    if not f then
        return false
    end
    local head = f:read(StoredCopy.HEADER_MAX)
    local size = f:seek("end")
    f:close()
    local hd = StoredCopy.header(head)
    return hd ~= nil and fits(hd, sw, sh, order or "rgb", pw, ph) and size == hd.offset + hd.stored
end

return StoredCopy
