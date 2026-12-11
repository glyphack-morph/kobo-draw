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

Stored copies (stored_copy.lua, when opts.copy_path is given): a picture
larger than the screen can show is loaded from its screen-sized copy next
to the original instead of being decoded. Without a good copy the original
is decoded as before, and opts.want_copy asks for the copy to be made
later (copy_step, which the canvas runs a step at a time while the pen
is away): scaled from the decoded original, written, and kept in the
cache in its place.
The original stays the note's picture; the copy is only for drawing.

A scaled copy at least as large as its picture's pixels while the view is
zoomed in past 1x is made with opts.enlarge by flattening the part it
shows onto white at the picture's own size and stretching that with
nearest neighbour sampling (stretch.lua), instead of the scaler: about
ten times cheaper, and blockier. Smaller copies, and every copy at 1x,
keep the scaler's filter, so text in screenshots at normal zoom stays as
readable.

A thin outline stands in for the picture while its bytes are missing or
cannot be decoded.

While the page is panned (with a finger or the pen) and while a selected
picture is moved or resized, a box stands in for every picture
(renderer.boxes, see Images:box): white inside, with a black border and a
black cross from corner to corner, drawn at the picture's place in the
frame. Nothing is decoded, scaled, stretched or blitted for it, and the
fast black and white updates of those frames get only pure black and
white where the picture is. When the pan or the drag ends the picture is
drawn again: a moved picture keeps its id and size, so its copy is
ready; a resized one is scaled once then.

Fast frames of a pinch zoom (renderer.rough without renderer.boxes) keep
the pictures and never decode or scale either. When the picture has a
copy at another size (the zoom changed since it was made), they stretch
that copy over the picture's box with nearest neighbour sampling
(stretch.lua), only the part inside the clip rect, straight into the
canvas buffer; the frames are black and white fast updates, so quality
does not matter. Without a copy, with the Safe painting setting, or with
a buffer stretch.lua cannot write, the outline stands in. A copy of only
part of a large picture is stretched where it reaches and the outline
marks the whole picture.

Stretching must not make the frames late. The canvas gives each gesture a
budget (begin_gesture): seconds of stretching one frame may take. Every
stretch is timed; once the stretches of a frame took longer than the
budget, or the next one would by the time per pixel measured so far in
the gesture, the rest of that gesture draws outlines. Each gesture
measures afresh, so one slow moment (the JIT compiling the loop, another
process) costs at most that gesture's pictures. The canvas calls
begin_frame and end_frame around each fast frame that changed; until the
next begin_frame the gesture record (stretching) tells the picture speed
test what the frame did.

Everything that touches KOReader goes through `opts` so tests can fake it.
]]

local ImageFiles = require("kobodraw.image_files")
local StoredCopy = require("kobodraw.stored_copy")
local Stretch = require("kobodraw.stretch")

local floor, max, min = math.floor, math.max, math.min

local Images = {}
Images.__index = Images

-- A stretch of at least this many pixels measures the time per pixel the
-- next stretches of the gesture are predicted with.
Images.STRETCH_SAMPLE = 4096

-- Default bytes of decoded pictures kept at once.
Images.DECODED_BUDGET = 64 * 1024 * 1024
-- Default bytes of scaled copies kept at once.
Images.COPY_BUDGET = 48 * 1024 * 1024
-- Colour of the stand-in outline.
Images.OUTLINE = "#adb5bd"
-- Width in screen pixels of the lines of the box that stands in for a
-- picture during a pan or a drag (Images:box), at every zoom.
Images.BOX_LINE = 2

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
--   clock()             seconds, for timing stretches (default os.clock)
--   copy_path(file_id)  path of the picture's stored copy, or nil: no
--                       stored copies (the default)
--   want_copy(file_id)  called when a picture was decoded from its original
--                       and wants a stored copy: run copy_step later
--   write_file(path, data)  writes a file through a temporary file and a
--                       rename (Store.write_atomic); without it copy_step
--                       writes nothing
--   order               the decoder's pixel order, "rgb" (default) or "bgr"
--   read_copy, write_copy  see Images.read_copy and Images.write_copy
--   enlarge             true: scaled copies larger than the picture are
--                       stretched from it (see above)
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
        clock = opts.clock or os.clock,
        decoded_budget = opts.decoded_budget or Images.DECODED_BUDGET,
        copy_budget = opts.copy_budget or Images.COPY_BUDGET,
        copy_path = opts.copy_path,
        want_copy = opts.want_copy,
        write_file = opts.write_file,
        order = opts.order or "rgb",
        read_copy = opts.read_copy or Images.read_copy,
        write_copy = opts.write_copy or Images.write_copy,
        enlarge = opts.enlarge == true,
        -- file id -> { bb, bytes, used, wants_copy }: wants_copy is true
        -- while bb is the decoded original of a picture that should get a
        -- stored copy.
        decoded = {},
        decoded_bytes = 0,
        -- file id -> { bb, pw, ph }: a stored copy scaled and not yet
        -- written (copy_step).
        making = {},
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
        -- The gesture whose fast frames may stretch copies, or nil: budget
        -- (seconds per frame), off (true once stretching stopped for the
        -- rest of the gesture), frames, rate (seconds per pixel measured in
        -- this gesture, nil before) and the counts of the frame being
        -- painted: spent (seconds), n (pictures stretched), outlines.
        stretching = nil,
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

-- The stored copy at `path` for a screen of sw by sh in pixel order
-- `order`, as a buffer from new_bb, or nil when there is none or it does
-- not count (stored_copy.lua).
function Images.read_copy(path, sw, sh, order, new_bb)
    return StoredCopy.read(path, sw, sh, order, new_bb)
end

-- Writes `bb`, the copy of a pw by ph picture, to `path` with
-- write_file. Returns the bytes written, or nil and why not.
function Images.write_copy(path, bb, pw, ph, order, write_file)
    local data, err = StoredCopy.encode(bb, pw, ph, order)
    if not data then
        return nil, err
    end
    local ok, werr = write_file(path, data)
    if not ok then
        return nil, werr
    end
    return #data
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

-- Puts a decoded picture into the cache, freeing the least recently used
-- others to keep within the budget.
function Images:keep_decoded(file_id, entry)
    self.decoded[file_id] = entry
    local freed
    self.decoded_bytes, freed = evict(self.decoded, self.decoded_bytes + entry.bytes, self.decoded_budget, entry)
    self.evicted_decoded = self.evicted_decoded + freed
end

-- The decoded picture of a file id, or nil while it has no usable bytes:
-- its stored copy when it has a good one, else its original decoded. A
-- copy without its original counts as missing, like the original.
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
    local cpath = path and self.copy_path and self.copy_path(file_id)
    local bb = cpath and self.read_copy(cpath, self.screen_w, self.screen_h, self.order, self.new_bb)
    local wants = false
    if not bb then
        local data = path and self.read(path)
        local ok = false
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
        wants = cpath ~= nil and StoredCopy.size(bb:getWidth(), bb:getHeight(), self.screen_w, self.screen_h) ~= nil
    end
    self:keep_decoded(file_id, { bb = bb, bytes = bb_bytes(bb), used = self:tick(), wants_copy = wants or nil })
    if wants and self.want_copy then
        self.want_copy(file_id)
    end
    return bb
end

-- Makes the stored copy of a picture larger than the screen, one step a
-- call, so the caller can let the pen and the screen go first between
-- steps: (1) unless its decoded original is in the cache, the original is
-- read and decoded into it (a picture that arrived where nothing drew it),
-- (2) the original is scaled to the copy's size, (3) the copy is written
-- and stands in the cache for the original. Nothing happens for a picture
-- that is small enough, has its copy (in the cache or a good looking one
-- on disk), or has no bytes. Returns nil when there was nothing (more) to
-- do, false after a step with more to come, and true, the bytes written
-- (nil when nothing was written) and the copy's width and height after
-- the last step.
function Images:copy_step(file_id)
    local cpath = self.copy_path and self.copy_path(file_id)
    if not cpath then
        return nil
    end
    local making = self.making[file_id]
    if making then
        -- (3) Write, and swap the copy in for the original.
        self.making[file_id] = nil
        local small = making.bb
        local written
        if self.write_file then
            written = self.write_copy(cpath, small, making.pw, making.ph, self.order, self.write_file)
        end
        local entry = self.decoded[file_id]
        if entry and entry.wants_copy then
            entry.bb:free()
            self.decoded_bytes = self.decoded_bytes - entry.bytes
            entry.bb, entry.bytes, entry.wants_copy = small, bb_bytes(small), nil
            self.decoded_bytes = self.decoded_bytes + entry.bytes
        elseif entry then
            small:free()
        else
            self:keep_decoded(file_id, { bb = small, bytes = bb_bytes(small), used = self:tick() })
        end
        return true, written, small:getWidth(), small:getHeight()
    end
    local entry = self.decoded[file_id]
    if entry then
        -- (2) Scale.
        if not entry.wants_copy then
            return nil
        end
        local src = entry.bb
        local pw, ph = src:getWidth(), src:getHeight()
        local cw, ch = StoredCopy.size(pw, ph, self.screen_w, self.screen_h)
        local ok, small
        if cw then
            ok, small = pcall(self.scale, src, cw, ch)
        end
        if not (ok and small and small ~= src) then
            entry.wants_copy = nil
            return nil
        end
        self.making[file_id] = { bb = small, pw = pw, ph = ph }
        return false
    end
    -- (1) Decode the original into the cache.
    if self.failed[file_id] then
        return nil
    end
    local path = self.file_path(file_id)
    local data = path and self.read(path)
    local _, _, w, h = ImageFiles.sniff(data)
    if not (w and StoredCopy.size(w, h, self.screen_w, self.screen_h))
            or StoredCopy.looks_made(cpath, w, h, self.screen_w, self.screen_h, self.order) then
        return nil
    end
    local ok, bb = pcall(self.decode, data)
    if not (ok and bb) then
        return nil
    end
    self:keep_decoded(file_id, { bb = bb, bytes = bb_bytes(bb), used = self:tick(), wants_copy = true })
    return false
end

-- All the steps of copy_step at once. Returns the bytes written (nil when
-- nothing was written) and the copy's width and height, or nil when there
-- was nothing to do.
function Images:save_copy(file_id)
    local done, written, w, h
    repeat
        done, written, w, h = self:copy_step(file_id)
    until done ~= false
    if done then
        return written, w, h
    end
    return nil
end

-- Frees a copy being made between steps.
function Images:drop_making(file_id)
    local making = self.making[file_id]
    if making then
        making.bb:free()
        self.making[file_id] = nil
    end
end

function Images:drop_copy(id)
    local copy = self.copies[id]
    if copy then
        copy.bb:free()
        self.copy_bytes = self.copy_bytes - copy.bytes
        self.copies[id] = nil
    end
end

-- The copy of the part (ox, oy, w, h) of the picture at W by H when that
-- is at least the picture's own size: the source part (px, py, pw, ph)
-- flattened onto white in the canvas buffer type, then stretched with
-- nearest neighbour sampling, each copy pixel taking the source pixel the
-- whole picture puts there. nil when stretch.lua cannot write the buffers
-- (Safe painting), so the scaler makes it.
function Images:enlarged_copy(src, W, H, ox, oy, w, h, px, py, pw, ph, bb_type)
    if Stretch.safe then
        return nil
    end
    local flat = self.new_bb(pw, ph, bb_type)
    flat:paintRect(0, 0, pw, ph, self.white or require("ffi/blitbuffer").COLOR_WHITE)
    flat:alphablitFrom(src, 0, 0, px, py, pw, ph)
    if pw == w and ph == h and px == ox and py == oy then
        return flat
    end
    local copy = self.new_bb(w, h, bb_type)
    if not Stretch.can(copy, flat) then
        copy:free()
        flat:free()
        return nil
    end
    local kx, ky = src:getWidth() / W, src:getHeight() / H
    Stretch.blit(copy, 0, 0, w, h, flat, px / kx - ox, py / ky - oy, kx, ky)
    flat:free()
    return copy
end

-- Makes the copy of the part (ox, oy, w, h) of the picture scaled to W by
-- H, flattened onto white in the canvas buffer type. zoomed: the view is
-- zoomed in past 1x, so a copy larger than the picture may be enlarged
-- with nearest neighbour sampling (opts.enlarge); at 1x the scaler
-- always makes it, so the note at its normal zoom looks as before.
function Images:make_copy(el, src, W, H, ox, oy, w, h, bb_type, zoomed)
    local iw, ih = src:getWidth(), src:getHeight()
    local fx, fy = iw / W, ih / H
    local px, py = floor(ox * fx), floor(oy * fy)
    local pw = max(1, min(iw - px, math.ceil((ox + w) * fx) - px))
    local ph = max(1, min(ih - py, math.ceil((oy + h) * fy) - py))
    local copy
    local enlarged = self.enlarge and zoomed and W >= iw and H >= ih
    if enlarged then
        copy = self:enlarged_copy(src, W, H, ox, oy, w, h, px, py, pw, ph, bb_type)
        enlarged = copy ~= nil
    end
    if not copy then
        local part = src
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
        copy = self.new_bb(w, h, bb_type)
        copy:paintRect(0, 0, w, h, self.white or require("ffi/blitbuffer").COLOR_WHITE)
        copy:alphablitFrom(scaled, 0, 0, 0, 0, min(w, scaled:getWidth()), min(h, scaled:getHeight()))
        if scaled ~= src then
            scaled:free()
        end
    end
    local entry = { bb = copy, bytes = bb_bytes(copy), used = self:tick(), file = el.fileId,
        W = W, H = H, ox = ox, oy = oy, w = w, h = h, enlarged = enlarged or nil }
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

-- The box that stands in for a picture at screen (x, y), w by h pixels,
-- while the page is panned or the picture is dragged: the picture's place
-- filled with white, so nothing under it shows, a black border BOX_LINE
-- pixels wide inside its edge and its two diagonals in black of the same
-- width, a cross from corner to corner, all clipped to the renderer's
-- clip rect. Pure black and white, which the fast updates of those frames
-- show as they are (A2 only knows black and white, and grey comes out
-- either way). The cross reads as "a picture goes here", as in a
-- wireframe, and shows the box moving whichever way the page goes: the
-- sides that run along the move do not seem to move, and a large
-- picture's other sides may be off the screen. Thinner lines in a box too
-- small for them, no cross in one too small for it. Every pixel depends
-- only on the box, never on the clip rect, so a box drawn in strips
-- equals one drawn at once, and the strip a pan's frame renders costs
-- only its own rows (Renderer:diagonal).
function Images:box(bb, renderer, x, y, w, h)
    local line = min(Images.BOX_LINE, max(1, floor(min(w, h) / 4)))
    local black = renderer:color("#000000")
    renderer:fill(bb, x, y, w, h, renderer:color("#ffffff"))
    renderer:fill(bb, x, y, w, line, black)
    renderer:fill(bb, x, y + h - line, w, line, black)
    renderer:fill(bb, x, y, line, h, black)
    renderer:fill(bb, x + w - line, y, line, h, black)
    if w > 4 * line and h > 4 * line then
        renderer:diagonal(bb, x, y, w, h, line, false, black)
        renderer:diagonal(bb, x, y, w, h, line, true, black)
    end
end

-- Gestures and their fast frames.

-- A gesture starts: its fast frames may stretch copies, each frame for at
-- most `budget` seconds (none when budget is nil or 0).
function Images:begin_gesture(budget)
    self.stretching = { budget = budget or 0, off = not budget or budget <= 0, frames = 0, rate = nil,
        spent = 0, n = 0, outlines = 0 }
end

-- A fast frame is about to be painted.
function Images:begin_frame()
    local s = self.stretching
    if s then
        s.spent, s.n, s.outlines = 0, 0, 0
    end
end

-- The fast frame was painted: one that stretched longer than the budget
-- stops the stretching for the rest of the gesture.
function Images:end_frame()
    local s = self.stretching
    if not s then
        return
    end
    s.frames = s.frames + 1
    if s.spent > s.budget then
        s.off = true
    end
end

-- The gesture ended.
function Images:end_gesture()
    self.stretching = nil
end

-- Stretches the copy of the picture at screen (x, y), W by H pixels now,
-- over the part of the clip rect (cx1, cy1)-(cx2, cy2) it reaches. Returns
-- false, painting nothing, when the gesture's stretching is off, the
-- buffers do not allow it, or it would take longer than the frame has
-- left.
function Images:stretch(bb, copy, x, y, W, H, cx1, cy1, cx2, cy2)
    local s = self.stretching
    if not s or s.off or not Stretch.can(bb, copy.bb) then
        return false
    end
    -- Where the copy lands at the new size: its pixels are copy.W / W of
    -- a new pixel each way.
    local kx, ky = copy.W / W, copy.H / H
    local fx, fy = x + copy.ox / kx, y + copy.oy / ky
    local x1 = max(cx1, math.ceil(fx - 0.5))
    local y1 = max(cy1, math.ceil(fy - 0.5))
    local x2 = min(cx2, math.ceil(fx + copy.w / kx - 0.5))
    local y2 = min(cy2, math.ceil(fy + copy.h / ky - 0.5))
    if x2 <= x1 or y2 <= y1 then
        return true
    end
    local pixels = (x2 - x1) * (y2 - y1)
    local rate = s.rate
    if rate and s.spent + pixels * rate > s.budget then
        s.off = true
        return false
    end
    local t = self.clock()
    Stretch.blit(bb, x1, y1, x2, y2, copy.bb, fx, fy, kx, ky)
    local took = self.clock() - t
    s.spent = s.spent + took
    s.n = s.n + 1
    if pixels >= Images.STRETCH_SAMPLE then
        s.rate = took / pixels
    end
    return true
end

-- Paints the picture element `el` for `view`, inside the renderer's clip
-- rect: the box (Images:box) while renderer.boxes is set. Returns true
-- when the picture itself (not its outline or box) was painted inside the
-- clip rect.
function Images:draw(bb, el, view, renderer)
    local x, y = view:to_screen(el.x, el.y)
    x, y = round(x), round(y)
    local W, H = round(el.width * view.scale), round(el.height * view.scale)
    if W < 1 or H < 1 then
        return false
    end
    -- The part of the element inside the clip rect, in screen pixels.
    local cx1, cy1 = max(x, renderer.cx), max(y, renderer.cy)
    local cx2, cy2 = min(x + W, renderer.cx + renderer.cw), min(y + H, renderer.cy + renderer.ch)
    if cx2 <= cx1 or cy2 <= cy1 then
        return false
    end
    if renderer.boxes then
        self:box(bb, renderer, x, y, W, H)
        return false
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
    local rough = renderer.rough
    if not covers and not (fits and rough) then
        if rough then
            local stretched = copy and copy.file == el.fileId
                and self:stretch(bb, copy, x, y, W, H, cx1, cy1, cx2, cy2)
            if stretched then
                copy.used = self:tick()
                if copy.w < copy.W or copy.h < copy.H then
                    -- Only part of the picture is in the copy.
                    self:outline(bb, renderer, x, y, W, H)
                end
                return true
            end
            local s = self.stretching
            if s then
                s.outlines = s.outlines + 1
            end
            self:outline(bb, renderer, x, y, W, H)
            return false
        end
        local src = self:decoded_bb(el.fileId)
        copy = src and self:make_copy(el, src, W, H, ox, oy, w, h, bb:getType(), view.scale > 1)
        if not copy then
            self:outline(bb, renderer, x, y, W, H)
            return false
        end
    end
    copy.used = self:tick()
    -- Blit the part of the copy inside the clip rect.
    local bx1, by1 = max(cx1, x + copy.ox), max(cy1, y + copy.oy)
    local bx2, by2 = min(cx2, x + copy.ox + copy.w), min(cy2, y + copy.oy + copy.h)
    if bx2 > bx1 and by2 > by1 then
        bb:blitFrom(copy.bb, bx1, by1, bx1 - x - copy.ox, by1 - y - copy.oy, bx2 - bx1, by2 - by1)
        return true
    end
    return false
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
    self:drop_making(file_id)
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
    for _, making in pairs(self.making) do
        making.bb:free()
    end
    self.decoded, self.copies, self.failed, self.making = {}, {}, {}, {}
    self.decoded_bytes, self.copy_bytes = 0, 0
end

return Images
