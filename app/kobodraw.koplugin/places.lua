-- Pure helpers for named Excalidraw frames. A frame marks a place on the
-- canvas; it does not own, clip or move the ink inside it.

local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")
local codec = require("kobodraw.jsoncodec")

local Places = {}

local NAME_ERROR = "Use 1 to 60 letters, digits, spaces, underscores or hyphens."
local DUPLICATE_ERROR = "That place name is already in use."

local function utf8_at(s, i)
    local c = s:byte(i)
    if not c then return nil end
    local n, cp, min
    if c < 0x80 then return c, 1 end
    if c >= 0xC2 and c <= 0xDF then n, cp, min = 2, c - 0xC0, 0x80
    elseif c >= 0xE0 and c <= 0xEF then n, cp, min = 3, c - 0xE0, 0x800
    elseif c >= 0xF0 and c <= 0xF4 then n, cp, min = 4, c - 0xF0, 0x10000
    else return nil end
    for k = 1, n - 1 do
        local b = s:byte(i + k)
        if not b or b < 0x80 or b > 0xBF then return nil end
        cp = cp * 64 + b - 0x80
    end
    if cp < min or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then return nil end
    return cp, n
end

local function in_ranges(cp, ranges)
    for _, r in ipairs(ranges) do
        if cp >= r[1] and cp <= r[2] then return true end
    end
    return false
end

-- The letters, combining marks and digits of the common scripts, as code
-- point ranges; ASCII is checked on its own. The punctuation and symbols
-- inside these blocks are left out, so a name stays a plain name.
local UNICODE_WORD = {
    { 0x00C0, 0x00D6 }, { 0x00D8, 0x00F6 }, { 0x00F8, 0x02AF }, -- Latin
    { 0x0300, 0x036F }, -- combining marks
    { 0x0386, 0x0386 }, { 0x0388, 0x03FF }, -- Greek
    { 0x0400, 0x0481 }, { 0x0483, 0x052F }, -- Cyrillic
    { 0x0531, 0x0556 }, { 0x0561, 0x0587 }, -- Armenian
    { 0x0591, 0x05BD }, { 0x05D0, 0x05EA }, -- Hebrew
    { 0x0620, 0x0669 }, { 0x066E, 0x06D3 }, { 0x06F0, 0x06FF }, -- Arabic
    { 0x0900, 0x0963 }, { 0x0966, 0x096F }, { 0x0971, 0x0DFF }, -- Indic scripts
    { 0x0E01, 0x0E3A }, { 0x0E40, 0x0E4E }, { 0x0E50, 0x0E59 }, -- Thai
    { 0x10A0, 0x10FA }, { 0x10FC, 0x11FF }, -- Georgian, Hangul Jamo
    { 0x1E00, 0x1FBC }, { 0x1FC2, 0x1FCC }, { 0x1FD0, 0x1FDB }, { 0x1FE0, 0x1FEC }, { 0x1FF2, 0x1FFC }, -- Latin, Greek
    { 0x3041, 0x3096 }, { 0x30A1, 0x30FA }, { 0x30FC, 0x30FF }, -- Hiragana, Katakana
    { 0x3105, 0x312F }, { 0x3131, 0x318E }, -- Bopomofo, Hangul
    { 0x3400, 0x4DBF }, { 0x4E00, 0x9FFF }, { 0xAC00, 0xD7A3 }, { 0xF900, 0xFAFF }, -- CJK, Hangul
    { 0xFF10, 0xFF19 }, { 0xFF21, 0xFF3A }, { 0xFF41, 0xFF5A }, -- full width
    { 0x20000, 0x3134F }, -- CJK
}

local function allowed_codepoint(cp)
    if cp < 0x80 then
        return (cp >= 0x30 and cp <= 0x39) or (cp >= 0x41 and cp <= 0x5A)
            or (cp >= 0x61 and cp <= 0x7A) or cp == 0x20 or cp == 0x5F or cp == 0x2D
    end
    return in_ranges(cp, UNICODE_WORD)
end

local function trim(s)
    return (s:gsub("^%s*(.-)%s*$", "%1"))
end

local function name_length(name)
    local count, i = 0, 1
    while i <= #name do
        local cp, bytes = utf8_at(name, i)
        if not cp then return nil end
        if not allowed_codepoint(cp) then return nil end
        count, i = count + 1, i + bytes
    end
    return count
end

local function frame_name(el)
    return type(el.name) == "string" and trim(el.name) or ""
end

-- Frames in reading order. An unnamed computer frame is labelled the way
-- Excalidraw labels it in its own frame list.
function Places.list(note)
    local out = {}
    for _, el in ipairs(note and note.elements or {}) do
        if el.type == "frame" then
            local name = frame_name(el)
            out[#out + 1] = { id = el.id, name = name ~= "" and name or "Frame", x = el.x, y = el.y,
                w = el.width or 0, h = el.height or 0 }
        end
    end
    table.sort(out, function(a, b)
        if a.y ~= b.y then return a.y < b.y end
        if a.x ~= b.x then return a.x < b.x end
        return a.id < b.id
    end)
    return out
end

-- True and the trimmed name, or nil and the sentence to show.
function Places.valid_name(note, name, except_id)
    if type(name) ~= "string" then return nil, NAME_ERROR end
    local clean = trim(name)
    local count = name_length(clean)
    if not count or count < 1 or count > 60 then return nil, NAME_ERROR end
    for _, el in ipairs(note and note.elements or {}) do
        if el.type == "frame" and el.id ~= except_id and frame_name(el) == clean then
            return nil, DUPLICATE_ERROR
        end
    end
    return true, clean
end

-- `box` is {x1, y1, x2, y2}, like the other canvas geometry helpers.
function Places.frame(id, name, box, now, seed)
    return Excalidraw.frame(id, name, box[1], box[2], math.max(0, box[3] - box[1]),
        math.max(0, box[4] - box[2]), seed, now)
end

function Places.rename(el, name, now)
    local copy = Excalidraw.revised(el, now)
    copy.name = trim(name)
    return Ink.change({ el }, { copy }, true)
end

-- Removes a marker and unbinds its existing children in one undoable
-- change. Their original drawing order is kept.
function Places.remove(note, id)
    local frame = note and note.by_id and note.by_id[id]
    if not frame or frame.type ~= "frame" then return nil end
    local removed, added, at, removed_ids = {}, {}, {}, {}
    for i, el in ipairs(note.elements) do
        if el.id == id or el.frameId == id then
            removed[#removed + 1] = el
            removed_ids[i] = true
        end
    end
    local kept_before, added_before = 0, 0
    local now = note:now_ms()
    for i, el in ipairs(note.elements) do
        if el.frameId == id then
            local copy = Excalidraw.revised(el, now)
            copy.frameId = codec.null
            added[#added + 1] = copy
            at[#at + 1] = kept_before + added_before + 1
            added_before = added_before + 1
        elseif not removed_ids[i] then
            kept_before = kept_before + 1
        end
    end
    return Ink.change(removed, added, false, at)
end

return Places
