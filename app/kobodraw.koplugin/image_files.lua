--[[
Pure helpers for pictures: reading the type and pixel size of PNG and JPEG
bytes without decoding them, new file ids, the limits a picture must keep,
and finding the Mac screen picture of a note. No KOReader requires.

A picture is an Excalidraw image element plus its bytes. The element
carries the file id; the note's files map holds only the metadata, and the
bytes live in a file of their own next to the note (see store.lua), so
autosave never encodes them.
]]

local ImageFiles = {}

ImageFiles.PNG = "image/png"
ImageFiles.JPEG = "image/jpeg"
ImageFiles.EXT = { ["image/png"] = "png", ["image/jpeg"] = "jpg" }
-- The largest picture sent or accepted, in bytes: the hub's limit.
ImageFiles.MAX_BYTES = 16 * 1024 * 1024
-- The most pixels a picture may have: the hub's limit. Every picture is
-- decoded whole on the tablet, so this also bounds memory.
ImageFiles.MAX_PIXELS = 4096 * 4096
-- customData.kobodraw_role of the Mac screen picture.
ImageFiles.SCREEN = "screen"

local function u16be(s, i)
    local a, b = s:byte(i, i + 1)
    return a * 256 + b
end

local function u32be(s, i)
    local a, b, c, d = s:byte(i, i + 3)
    return ((a * 256 + b) * 256 + c) * 256 + d
end

-- PNG: the IHDR chunk follows the 8 byte signature.
local function png_size(data)
    if #data < 24 or data:sub(1, 8) ~= "\137PNG\r\n\26\n" or data:sub(13, 16) ~= "IHDR" then
        return nil
    end
    return u32be(data, 17), u32be(data, 21)
end

-- JPEG: walks the markers up to the first start of frame.
local function jpeg_size(data)
    if #data < 4 or data:byte(1) ~= 0xFF or data:byte(2) ~= 0xD8 then
        return nil
    end
    local i = 3
    while i + 3 <= #data do
        if data:byte(i) ~= 0xFF then
            return nil
        end
        local marker = data:byte(i + 1)
        if marker == 0xFF then
            i = i + 1
        elseif marker == 0xD8 or marker == 0x01 or (marker >= 0xD0 and marker <= 0xD7) then
            i = i + 2
        else
            local len = u16be(data, i + 2)
            local sof = marker >= 0xC0 and marker <= 0xCF and marker ~= 0xC4 and marker ~= 0xC8 and marker ~= 0xCC
            if sof then
                if i + 8 > #data then
                    return nil
                end
                return u16be(data, i + 7), u16be(data, i + 5)
            end
            if len < 2 then
                return nil
            end
            i = i + 2 + len
        end
    end
    return nil
end

-- The MIME type, file extension and pixel size of PNG or JPEG bytes, or
-- nil for anything else.
function ImageFiles.sniff(data)
    if type(data) ~= "string" then
        return nil
    end
    local w, h = png_size(data)
    if w then
        return ImageFiles.PNG, "png", w, h
    end
    w, h = jpeg_size(data)
    if w then
        return ImageFiles.JPEG, "jpg", w, h
    end
    return nil
end

-- Checks picture bytes against the limits. Returns the MIME type,
-- extension, width and height, or nil and why not.
function ImageFiles.check(data)
    if type(data) ~= "string" or #data == 0 then
        return nil, "no picture"
    end
    if #data > ImageFiles.MAX_BYTES then
        return nil, "picture is larger than 16 MB"
    end
    local mime, ext, w, h = ImageFiles.sniff(data)
    if not mime then
        return nil, "not a PNG or JPEG picture"
    end
    if w <= 0 or h <= 0 or w * h > ImageFiles.MAX_PIXELS then
        return nil, "picture has too many pixels"
    end
    return mime, ext, w, h
end

-- A new file id: 40 hex characters made of 20 random bytes, the shape of
-- the SHA-1 ids Excalidraw gives pictures. `random_bytes(n)` returns n
-- bytes or nil; without them math.random is used.
function ImageFiles.new_id(random_bytes)
    local raw = random_bytes and random_bytes(20)
    local out = {}
    for i = 1, 20 do
        local b = raw and #raw >= 20 and raw:byte(i) or math.random(0, 255)
        out[i] = string.format("%02x", b)
    end
    return table.concat(out)
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

-- Base64 of a string, as in a data URL.
function ImageFiles.base64(data)
    local chars = {}
    for i = 1, 64 do
        chars[i - 1] = B64:sub(i, i)
    end
    local out, n = {}, 0
    local len = #data
    for i = 1, len - 2, 3 do
        local a, b, c = data:byte(i, i + 2)
        local v = a * 65536 + b * 256 + c
        n = n + 1
        out[n] = chars[math.floor(v / 262144)] .. chars[math.floor(v / 4096) % 64]
            .. chars[math.floor(v / 64) % 64] .. chars[v % 64]
    end
    local rest = len % 3
    if rest == 1 then
        local v = data:byte(len) * 65536
        out[n + 1] = chars[math.floor(v / 262144)] .. chars[math.floor(v / 4096) % 64] .. "=="
    elseif rest == 2 then
        local a, b = data:byte(len - 1, len)
        local v = a * 65536 + b * 256
        out[n + 1] = chars[math.floor(v / 262144)] .. chars[math.floor(v / 4096) % 64]
            .. chars[math.floor(v / 64) % 64] .. "="
    end
    return table.concat(out)
end

-- The data URL of picture bytes of a MIME type.
function ImageFiles.data_url(mime, data)
    return "data:" .. mime .. ";base64," .. ImageFiles.base64(data)
end

-- The role a picture was placed for (customData.kobodraw_role), or nil.
function ImageFiles.role(el)
    local data = el.type == "image" and el.customData
    return type(data) == "table" and data.kobodraw_role or nil
end

-- The note's elements that are pictures of the role, in drawing order.
function ImageFiles.with_role(note, role)
    local out = {}
    for _, el in ipairs(note.elements) do
        if ImageFiles.role(el) == role then
            out[#out + 1] = el
        end
    end
    return out
end

-- True while any element of the note is a picture.
function ImageFiles.has_pictures(note)
    for _, el in ipairs(note.elements) do
        if el.type == "image" then
            return true
        end
    end
    return false
end

-- The files map entry of a new picture.
function ImageFiles.meta(file_id, mime, now_ms)
    return { mimeType = mime, id = file_id, created = now_ms, lastRetrieved = now_ms }
end

-- The canvas box of the screen area the view shows: x, y, width and
-- height of a screen of sw by sh pixels.
function ImageFiles.view_box(view, sw, sh)
    return view.x, view.y, sw / view.scale, sh / view.scale
end

return ImageFiles
