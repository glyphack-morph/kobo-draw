--[[
Paints picture (Excalidraw image) elements for the renderer: render.lua
calls images:draw(bb, el, view, renderer) for each one, clipped to the
renderer's clip rect.

Each picture file is decoded once and kept in a cache bounded by a byte
budget; the least recently used decoded pictures are freed first. From the
decoded picture one scaled copy per element is made for the current zoom,
flattened onto white in the canvas buffer type, and only blitted after
that. When the element at this zoom would be larger than the copy limit,
only the part on screen is scaled. Rotation and crop are ignored: the
picture is stretched over the element's box.

A thin outline stands in for the picture while its bytes are missing or
cannot be decoded, and during fast drag frames (renderer.rough) and while
a selected picture is moved or resized (renderer.dragging) when no copy of
the right size is ready, so panning and dragging never wait on scaling. A
moved picture keeps its id and size, so its copy follows the pen; a
resized one shows the outline until the pen lifts and is scaled once then.

Everything that touches KOReader goes through `opts` so tests can fake it.
]]

local floor, max, min = math.floor, math.max, math.min

local Images = {}
Images.__index = Images

-- Default bytes of decoded pictures kept at once.
Images.DECODED_BUDGET = 64 * 1024 * 1024
-- Default bytes of scaled copies kept at once.
Images.COPY_BUDGET = 48 * 1024 * 1024
-- Colour of the stand-in outline.
Images.OUTLINE = "#adb5bd"

local function round(v)
    return floor(v + 0.5)
end

local function bb_bytes(bb)
    local bpp = bb.getBpp and bb:getBpp() or 32
    return bb:getWidth() * bb:getHeight() * max(1, bpp / 8)
end

-- opts:
--   file_path(file_id)  path of the picture's bytes, or nil while missing
--   read(path)          the bytes of a file, or nil
--   decode(data)        a BlitBuffer of the decoded bytes, or nil
--   scale(bb, w, h)     a new BlitBuffer of bb scaled to w by h
--   new_bb(w, h, type)  a new BlitBuffer
--   white               the colour copies are flattened onto
--   screen_w, screen_h  the canvas size in pixels: the largest copy made
--                       when a picture is larger on screen than this is the
--                       part of it on screen
--   on_missing(file_id) called once per file id whose bytes are missing
--   decoded_budget, copy_budget  bytes, see above
function Images.new(opts)
    opts = opts or {}
    local self = setmetatable({
        file_path = opts.file_path or function() return nil end,
        read = opts.read or Images.read_file,
        decode = opts.decode or Images.decode,
        scale = opts.scale or Images.scale_bb,
        new_bb = opts.new_bb or Images.new_buffer,
        white = opts.white,
        screen_w = opts.screen_w or 1072,
        screen_h = opts.screen_h or 1448,
        on_missing = opts.on_missing,
        decoded_budget = opts.decoded_budget or Images.DECODED_BUDGET,
        copy_budget = opts.copy_budget or Images.COPY_BUDGET,
        -- file id -> { bb, bytes, used }
        decoded = {},
        decoded_bytes = 0,
        -- element id -> { bb, bytes, used, file, W, H, ox, oy, w, h }
        copies = {},
        copy_bytes = 0,
        -- file id -> true when its bytes were missing or did not decode,
        -- so the file is not read again on every frame.
        failed = {},
        ticks = 0,
        -- Entries freed to keep within the budgets, counted for the
        -- picture speed test.
        evicted_decoded = 0,
        evicted_copies = 0,
    }, Images)
    return self
end

function Images.read_file(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local data = f:read("*a")
    f:close()
    return data
end

function Images.decode(data)
    local RenderImage = require("ui/renderimage")
    return RenderImage:renderImageData(data, #data, false)
end

function Images.scale_bb(bb, w, h)
    local RenderImage = require("ui/renderimage")
    return RenderImage:scaleBlitBuffer(bb, w, h, false)
end

function Images.new_buffer(w, h, bb_type)
    local Blitbuffer = require("ffi/blitbuffer")
    return Blitbuffer.new(w, h, bb_type or Blitbuffer.TYPE_BBRGB32)
end

function Images:tick()
    self.ticks = self.ticks + 1
    return self.ticks
end

-- Frees the least recently used entries of `cache` until `total` fits the
-- budget, keeping `keep`. Returns the new total and how many entries were
-- freed.
local function evict(cache, total, budget, keep)
    local freed = 0
    while total > budget do
        local oldest_key, oldest
        for key, entry in pairs(cache) do
            if entry ~= keep and (not oldest or entry.used < oldest.used) then
                oldest_key, oldest = key, entry
            end
        end
        if not oldest then
            break
        end
        oldest.bb:free()
        cache[oldest_key] = nil
        total = total - oldest.bytes
        freed = freed + 1
    end
    return total, freed
end

-- The decoded picture of a file id, or nil while it has no usable bytes.
function Images:decoded_bb(file_id)
    local entry = self.decoded[file_id]
    if entry then
        entry.used = self:tick()
        return entry.bb
    end
    if self.failed[file_id] then
        return nil
    end
    local path = self.file_path(file_id)
    local data = path and self.read(path)
    local ok, bb = false, nil
    if data then
        ok, bb = pcall(self.decode, data)
    end
    if not (ok and bb) then
        self.failed[file_id] = true
        if not data and self.on_missing then
            self.on_missing(file_id)
        end
        return nil
    end
    entry = { bb = bb, bytes = bb_bytes(bb), used = self:tick() }
    self.decoded[file_id] = entry
    local freed
    self.decoded_bytes, freed = evict(self.decoded, self.decoded_bytes + entry.bytes, self.decoded_budget, entry)
    self.evicted_decoded = self.evicted_decoded + freed
    return bb
end

function Images:drop_copy(id)
    local copy = self.copies[id]
    if copy then
        copy.bb:free()
        self.copy_bytes = self.copy_bytes - copy.bytes
        self.copies[id] = nil
    end
end

-- Makes the copy of the part (ox, oy, w, h) of the picture scaled to W by
-- H, flattened onto white in the canvas buffer type.
function Images:make_copy(el, src, W, H, ox, oy, w, h, bb_type)
    local iw, ih = src:getWidth(), src:getHeight()
    local part = src
    local fx, fy = iw / W, ih / H
    local px, py = floor(ox * fx), floor(oy * fy)
    local pw = max(1, min(iw - px, math.ceil((ox + w) * fx) - px))
    local ph = max(1, min(ih - py, math.ceil((oy + h) * fy) - py))
    if px ~= 0 or py ~= 0 or pw ~= iw or ph ~= ih then
        part = self.new_bb(pw, ph, src:getType())
        part:blitFrom(src, 0, 0, px, py, pw, ph)
    end
    local ok, scaled = pcall(self.scale, part, w, h)
    if part ~= src and scaled ~= part then
        part:free()
    end
    if not (ok and scaled) then
        return nil
    end
    local copy = self.new_bb(w, h, bb_type)
    copy:paintRect(0, 0, w, h, self.white or require("ffi/blitbuffer").COLOR_WHITE)
    copy:alphablitFrom(scaled, 0, 0, 0, 0, min(w, scaled:getWidth()), min(h, scaled:getHeight()))
    if scaled ~= src then
        scaled:free()
    end
    local entry = { bb = copy, bytes = bb_bytes(copy), used = self:tick(), file = el.fileId,
        W = W, H = H, ox = ox, oy = oy, w = w, h = h }
    self:drop_copy(el.id)
    self.copies[el.id] = entry
    local freed
    self.copy_bytes, freed = evict(self.copies, self.copy_bytes + entry.bytes, self.copy_budget, entry)
    self.evicted_copies = self.evicted_copies + freed
    return entry
end

-- The thin outline that stands in for a picture.
function Images:outline(bb, renderer, x, y, w, h)
    local color = renderer:color(Images.OUTLINE)
    renderer:fill(bb, x, y, w, 1, color)
    renderer:fill(bb, x, y + h - 1, w, 1, color)
    renderer:fill(bb, x, y, 1, h, color)
    renderer:fill(bb, x + w - 1, y, 1, h, color)
end

-- Paints the picture element `el` for `view`, inside the renderer's clip
-- rect.
function Images:draw(bb, el, view, renderer)
    local x, y = view:to_screen(el.x, el.y)
    x, y = round(x), round(y)
    local W, H = round(el.width * view.scale), round(el.height * view.scale)
    if W < 1 or H < 1 then
        return
    end
    -- The part of the element inside the clip rect, in screen pixels.
    local cx1, cy1 = max(x, renderer.cx), max(y, renderer.cy)
    local cx2, cy2 = min(x + W, renderer.cx + renderer.cw), min(y + H, renderer.cy + renderer.ch)
    if cx2 <= cx1 or cy2 <= cy1 then
        return
    end
    -- The part of the element a copy must hold: all of it when it is small
    -- enough, else the part on screen. In element pixels.
    local ox, oy, w, h = 0, 0, W, H
    if W * H > self.screen_w * self.screen_h then
        ox, oy = max(0, -x), max(0, -y)
        w = min(W, self.screen_w - x) - ox
        h = min(H, self.screen_h - y) - oy
        if w < 1 or h < 1 then
            ox, oy, w, h = cx1 - x, cy1 - y, cx2 - cx1, cy2 - cy1
        end
    end
    local copy = self.copies[el.id]
    local fits = copy and copy.file == el.fileId and copy.W == W and copy.H == H
    local covers = fits and copy.ox <= cx1 - x and copy.oy <= cy1 - y
        and copy.ox + copy.w >= cx2 - x and copy.oy + copy.h >= cy2 - y
    local quick = renderer.rough or renderer.dragging
    if not covers and not (fits and quick) then
        if quick then
            self:outline(bb, renderer, x, y, W, H)
            return
        end
        local src = self:decoded_bb(el.fileId)
        copy = src and self:make_copy(el, src, W, H, ox, oy, w, h, bb:getType())
        if not copy then
            self:outline(bb, renderer, x, y, W, H)
            return
        end
    end
    copy.used = self:tick()
    -- Blit the part of the copy inside the clip rect.
    local bx1, by1 = max(cx1, x + copy.ox), max(cy1, y + copy.oy)
    local bx2, by2 = min(cx2, x + copy.ox + copy.w), min(cy2, y + copy.oy + copy.h)
    if bx2 > bx1 and by2 > by1 then
        bb:blitFrom(copy.bb, bx1, by1, bx1 - x - copy.ox, by1 - y - copy.oy, bx2 - bx1, by2 - by1)
    end
end

-- True while a picture's bytes could not be read, so it is drawn as an
-- outline.
function Images:is_missing(file_id)
    return self.failed[file_id] == true
end

-- Forgets what is known of a file id, so it is read again: call when its
-- bytes arrive.
function Images:forget(file_id)
    self.failed[file_id] = nil
    local entry = self.decoded[file_id]
    if entry then
        entry.bb:free()
        self.decoded_bytes = self.decoded_bytes - entry.bytes
        self.decoded[file_id] = nil
    end
    for id, copy in pairs(self.copies) do
        if copy.file == file_id then
            self:drop_copy(id)
        end
    end
end

-- Frees every decoded picture and copy, and forgets missing files.
function Images:free()
    for _, entry in pairs(self.decoded) do
        entry.bb:free()
    end
    for _, copy in pairs(self.copies) do
        copy.bb:free()
    end
    self.decoded, self.copies, self.failed = {}, {}, {}
    self.decoded_bytes, self.copy_bytes = 0, 0
end

return Images
