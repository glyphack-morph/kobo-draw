--[[
Pictures on the canvas: the painter the renderer calls for image elements,
adding a picture from PNG or JPEG bytes or from a BlitBuffer, the Mac
screen picture, and redrawing when the bytes of a picture arrive.

install(Canvas, helpers) adds the methods below to the canvas widget class.
helpers: toast(text, timeout), close_if_shown(widget), pen_wait (seconds
to wait while the pen is near).

The Mac screen picture is an ordinary locked image element with
customData.kobodraw_role = "screen", placed below everything over the
canvas area the screen showed when it was asked for. A new one replaces
the earlier one in the same undoable step. Hide screen shows on the side
bar while the note holds one; check_background lays the bar out again
when a delete, undo, redo, a held eraser or the hub adds or removes it.

The eraser held still on a picture for the hold time removes it
(erase_hold), unless that contact erased something already.

Stored copies (stored_copy.lua): a picture larger than the screen can show
gets a screen-sized copy next to its file, made once and drawn from then
on. It is asked for when the picture arrives (add_image, which the Mac
screen picture uses too, and the bytes of a picture fetched from the hub,
for any note) and when a picture without one is decoded. The copies wait
in a queue and are made one at a time, in steps of at most one decode,
one scaling or one write (Images:copy_step) with COPY_GAP between them,
after COPY_DELAY and only while the pen is away, no finger moves the
canvas and no frame or refresh waits to go out (copies_wait), as the
sync client sends pictures only while the pen is away; a copy still
queued when the note closes is dropped and made the next time.

A refresh needs the colour waveforms only where a picture shows: the
renderer reports a picture it painted as colour (render.lua), and
shows_pictures answers for an area refreshed without being drawn again,
such as the clean refresh after live ink, with one query of the note's
spatial index. A note whose pictures lie off screen refreshes like one
without pictures. Live ink and the lasso line go out with AUTO where they
cross a picture (canvas_widget.lua, send_fast_refresh): picture_rects
lists where the pictures are on the screen once at the pen down. The
document page under a page note (page_backdrop.lua) is grey or colour
too, so all three count it as a picture.
]]

local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")

local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local ImageFiles = require("kobodraw.image_files")
local Images = require("kobodraw.images")
local Ink = require("kobodraw.ink")
local Messages = require("kobodraw.messages")
local Pairing = require("kobodraw.pairing")
local Protocol = require("kobodraw.protocol")
local Store = require("kobodraw.store")
local StoredCopy = require("kobodraw.stored_copy")

local CanvasPictures = {}

-- How much of the view a picture added without a box may fill.
CanvasPictures.FIT = 0.8
-- Seconds from a picture asking for its stored copy to the copy being
-- made, and between two steps or copies, so the screen updates and any
-- input of the moment come first.
CanvasPictures.COPY_DELAY = 1
CanvasPictures.COPY_GAP = 0.2

-- The pixel order KOReader decodes pictures into on this tablet: MuPDF
-- gives blue, green, red where the framebuffer takes them so
-- (CanvasContext). A stored copy records it.
function CanvasPictures.pixel_order()
    local ok, Device = pcall(require, "device")
    return ok and type(Device) == "table" and Device.hasBGRFrameBuffer and Device:hasBGRFrameBuffer() and "bgr"
        or "rgb"
end

-- The painter options that make and use stored copies of the pictures
-- of note `note_id` in `store`, for a screen of sw by sh.
function CanvasPictures.copy_options(store, note_id, sw, sh)
    return {
        file_path = function(file_id) return store:file_path(note_id, file_id) end,
        copy_path = store.copy_path and function(file_id) return store:copy_path(note_id, file_id) end or nil,
        write_file = Store.write_atomic,
        order = CanvasPictures.pixel_order(),
        screen_w = sw,
        screen_h = sh,
    }
end

-- The canvas box a picture of w by h pixels gets without one asked for:
-- centred in the view, at its pixel size unless that is larger than FIT
-- of the view.
function CanvasPictures.default_box(view, sw, sh, w, h)
    local vx, vy, vw, vh = ImageFiles.view_box(view, sw, sh)
    local f = math.min(1, CanvasPictures.FIT * vw / w, CanvasPictures.FIT * vh / h)
    local bw, bh = w * f, h * f
    local x, y = vx + (vw - bw) / 2, vy + (vh - bh) / 2
    return { x, y, x + bw, y + bh }
end

-- The largest box of a picture of w by h pixels that fits in box (x1, y1,
-- x2, y2) from its top left corner, keeping its proportions.
function CanvasPictures.fit_box(box, w, h)
    local f = math.min((box[3] - box[1]) / w, (box[4] - box[2]) / h)
    return { box[1], box[2], box[1] + w * f, box[2] + h * f }
end

function CanvasPictures.install(Canvas, helpers)
    local toast, close_if_shown = helpers.toast, helpers.close_if_shown
    local PEN_WAIT = helpers.pen_wait or 1

    -- Sets up the painter and drops stored pictures the note no longer
    -- shows. Called once the note is open and before any change to it.
    function Canvas:setup_pictures()
        if self.store and self.store.list_dir then
            self.store:prune_files(self.note)
        end
        self.images = self:new_images(self.note)
        self.renderer.images = self.images
        -- Stored copies to make, in order: { note, file }, and their keys.
        self.copy_queue = { list = {}, keys = {} }
        self.copies_fn = self.copies_fn or function() self:make_copies() end
    end

    -- The painter of a note's pictures, with its stored copies.
    function Canvas:new_images(note)
        local id = note.id
        local copies = self.store and self.store.copy_path
        return Images.new{
            file_path = function(file_id)
                return self.store and self.store:file_path(id, file_id)
            end,
            copy_path = copies and function(file_id) return self.store:copy_path(id, file_id) end or nil,
            want_copy = function(file_id) self:want_copy(id, file_id) end,
            write_file = Store.write_atomic,
            order = CanvasPictures.pixel_order(),
            enlarge = true,
            screen_w = self.sw,
            screen_h = self.sh,
            on_missing = function(file_id)
                if self.sync then
                    self.sync.files:download(id, file_id)
                end
            end,
        }
    end

    -- The screen size changed.
    function Canvas:pictures_resized()
        if self.images then
            self.images.screen_w, self.images.screen_h = self.sw, self.sh
            self.images:free()
        end
    end

    function Canvas:free_pictures()
        if self.copies_fn then
            UIManager:unschedule(self.copies_fn)
        end
        for _, job in ipairs(self.copy_queue and self.copy_queue.list or {}) do
            if job.images then
                job.images:free()
            end
        end
        self.copy_queue = { list = {}, keys = {} }
        if self.images then
            self.images:free()
        end
    end

    -- Stored copies.

    -- Queues making the stored copy of a picture of a note (this one or
    -- another whose picture just arrived).
    function Canvas:want_copy(note_id, file_id)
        local q = self.copy_queue
        if not (q and self.store and self.store.copy_path) then
            return
        end
        local key = note_id .. "/" .. file_id
        if q.keys[key] then
            return
        end
        q.keys[key] = true
        q.list[#q.list + 1] = { note = note_id, file = file_id }
        if #q.list == 1 then
            UIManager:unschedule(self.copies_fn)
            UIManager:scheduleIn(CanvasPictures.COPY_DELAY, self.copies_fn)
        end
    end

    -- Stored copies still to make.
    function Canvas:copies_pending()
        return self.copy_queue and #self.copy_queue.list or 0
    end

    -- True while a stored copy must wait: the pen is near, fingers move
    -- the canvas, or a frame or a refresh waits to go out.
    function Canvas:copies_wait()
        local g, r = self.gesture, self.refresh
        return self:pen_near() or g.pan_start ~= nil or g.zoom_start ~= nil or g.frame_due or g.rough
            or r.show or (r.cw or 0) > 0 or (r.waiting ~= nil and r.waiting.count > 0)
    end

    -- Takes the next step of the first queued stored copy (decode, scale
    -- or write, see Images:copy_step) when nothing has to wait for it, and
    -- comes back for the next step or copy, so the pen and the screen can
    -- go first between steps.
    function Canvas:make_copies()
        local q = self.copy_queue
        if not (q and #q.list > 0) then
            return
        end
        if not self.active or self:copies_wait() then
            UIManager:scheduleIn(PEN_WAIT, self.copies_fn)
            return
        end
        local job = q.list[1]
        local images = job.images
        if job.note == self.note.id and self.images then
            images = self.images
        elseif not images then
            -- A picture of another note: a painter of its own, freed when
            -- its copy is done.
            local opts = CanvasPictures.copy_options(self.store, job.note, self.sw, self.sh)
            opts.decoded_budget, opts.copy_budget = 0, 0
            images = Images.new(opts)
            job.images = images
        end
        local ok, more = pcall(images.copy_step, images, job.file)
        if not (ok and more == false) then
            table.remove(q.list, 1)
            q.keys[job.note .. "/" .. job.file] = nil
            if job.images then
                job.images:free()
                job.images = nil
            end
            if not ok then
                logger.warn("kobodraw: the stored copy of picture", job.file, "could not be made:", more)
            end
        end
        if #q.list > 0 then
            UIManager:scheduleIn(CanvasPictures.COPY_GAP, self.copies_fn)
        end
    end

    -- Elements a query found, reused: the next query trims what this one
    -- left.
    local found = {}

    -- The screen rect of the canvas's document page at `view` clipped to
    -- the screen rect (x, y, w, h), or nil when it has none there.
    local function page_in(c, view, x, y, w, h)
        local b = c.backdrop
        if not b then
            return nil
        end
        local px, py, pw, ph = b:screen_rect(view)
        return Geometry.rect_clip(px, py, pw, ph, x, y, w, h)
    end

    -- True when a picture or the document page lies in the screen rect
    -- (x, y, w, h) of `view`.
    local function pictures_in(c, view, x, y, w, h)
        if page_in(c, view, x, y, w, h) then
            return true
        end
        local list = c.note:elements_in_box(view:screen_rect_to_box(x, y, w, h), found)
        for i = 1, #list do
            if list[i].type == "image" then
                return true
            end
        end
        return false
    end

    -- True when a picture lies in the screen rect (x, y, w, h) as the
    -- screen shows it: its clean refresh then needs the colour waveforms.
    -- On the card screen the header rows show the note with their own
    -- view. One query of the note's spatial index, never a walk over the
    -- whole note.
    function Canvas:shows_pictures(x, y, w, h)
        if not (w and h and w > 0 and h > 0) then
            return false
        end
        local c = self.card
        if not c then
            return pictures_in(self, self:shown_view(), x, y, w, h)
        end
        local top = c.layout.pane[2]
        local hx, hy, hw, hh = Geometry.rect_clip(x, y, w, h, 0, 0, self.sw, top)
        if hx and pictures_in(self, c.hview, hx, hy, hw, hh) then
            return true
        end
        local px, py, pw, ph = Geometry.rect_clip(x, y, w, h, 0, top, self.sw, self.sh - top)
        return px ~= nil and pictures_in(self, self:shown_view(), px, py, pw, ph)
    end

    -- Adds the screen rects of the pictures `view` shows in the screen rect
    -- (x, y, w, h), each clipped to it, to the flat list `out` after its
    -- first n numbers, and returns the new count of numbers. A picture's
    -- rect is its box in the note's index (Note:bbox), which holds what
    -- the painter draws: for a turned picture the box round it turned
    -- (Images:draw). The document page counts as a picture.
    local function add_picture_rects(c, view, x, y, w, h, out, n)
        local px, py, pw, ph = page_in(c, view, x, y, w, h)
        if px then
            out[n + 1], out[n + 2], out[n + 3], out[n + 4] = px, py, pw, ph
            n = n + 4
        end
        local note = c.note
        local list = note:elements_in_box(view:screen_rect_to_box(x, y, w, h), found)
        for i = 1, #list do
            local el = list[i]
            if el.type == "image" then
                local b = note:bbox(el)
                local sx1, sy1 = view:to_screen(b[1], b[2])
                local sx2, sy2 = view:to_screen(b[3], b[4])
                local px, py, pw, ph = Geometry.rect_clip(sx1, sy1, sx2 - sx1, sy2 - sy1, x, y, w, h)
                if px then
                    out[n + 1], out[n + 2], out[n + 3], out[n + 4] = px, py, pw, ph
                    n = n + 4
                end
            end
        end
        return n
    end

    -- Writes the screen rects of the pictures the screen shows into the
    -- flat list `out`, as x, y, w, h for each (what follows them is
    -- cleared), and returns how many there are: every picture, a Mac
    -- screen picture, a selected one and a book card's included. On the
    -- card screen the header rows show the note with their own view. One
    -- query of the note's spatial index per view; the pen down takes the
    -- list, so live ink tests its rects against it (Canvas:over_pictures).
    function Canvas:picture_rects(out)
        local n
        local c = self.card
        if not c then
            n = add_picture_rects(self, self:shown_view(), 0, 0, self.sw, self.sh, out, 0)
        else
            local top = c.layout.pane[2]
            n = add_picture_rects(self, c.hview, 0, 0, self.sw, top, out, 0)
            n = add_picture_rects(self, self:shown_view(), 0, top, self.sw, self.sh - top, out, n)
        end
        for i = n + 1, #out do
            out[i] = nil
        end
        return n / 4
    end

    function Canvas:has_screen_picture()
        return #ImageFiles.with_role(self.note, ImageFiles.SCREEN) > 0
    end

    -- Repaints the open bars when the note gained or lost its Mac screen
    -- picture since they were painted, so Hide screen comes or goes and
    -- the side bar is laid out again. While the pen is down that waits
    -- until it lifts. Called after a change that may have added or
    -- removed one other than through remove_pictures and add_image, which
    -- repaint everything: Delete, undo and redo, a held eraser, a change
    -- from the hub.
    function Canvas:check_background()
        if not self.state.side_open or self:has_screen_picture() == (self.state.has_background == true) then
            return
        end
        if self.pen.down then
            self.toolbar_dirty = true
            return
        end
        self:repaint_toolbar()
    end

    -- The eraser rested for the hold time on a picture: removes the
    -- topmost picture under where it touched down as one undo step of its
    -- own and tells the hub, unless this contact erased something
    -- already. Only the picture's area is drawn again. The eraser goes on
    -- erasing ink if it moves on afterwards, in a step after this one.
    function Canvas:erase_hold()
        local pen, note = self.pen, self.note
        if pen.erased then
            return
        end
        local cx, cy = self.view:to_canvas(pen.start_sx, pen.start_sy)
        local pic = self:picture_at(cx, cy)
        if not pic then
            return
        end
        local box = note:bbox(pic)
        note:end_group()
        self:sync_effects({ note:apply(Ink.change({ pic }, {})) })
        note:begin_group()
        pen.erased = true
        self:dbgf("kobodraw: held eraser removed picture %s", pic.id)
        self:after_change()
        self:show_rect(self:box_rect(box))
        self:check_background()
    end

    -- Adds a picture from PNG or JPEG bytes as one undoable change that
    -- syncs. opts (all optional):
    --   box           canvas box { x1, y1, x2, y2 } it is stretched over;
    --                 default: its pixel size, centred in the view
    --   fit_in        canvas box it is fitted into from the top left,
    --                 keeping its proportions (in place of box)
    --   at            "bottom" (below everything) or "top" (the default)
    --   role          customData.kobodraw_role of the new element
    --   replace_role  pictures of this role are removed in the same change
    --   file_id       the file id to use, such as the hub's for bytes it
    --                 holds already; default a new random one
    --   custom        more customData fields
    -- Returns the new element, or nil and why not.
    function Canvas:add_image(data, opts)
        opts = opts or {}
        local mime, ext_or_err, w, h = ImageFiles.check(data)
        if not mime then
            return nil, ext_or_err
        end
        local note = self.note
        local file_id = opts.file_id
        if not Ink.valid_file_id(file_id) then
            file_id = ImageFiles.new_id(Pairing.random_bytes)
        end
        local ok, err = self.store:write_file(note.id, file_id, data)
        if not ok then
            return nil, err
        end
        if StoredCopy.size(w, h, self.sw, self.sh) then
            self:want_copy(note.id, file_id)
        end
        local box = opts.box or (opts.fit_in and CanvasPictures.fit_box(opts.fit_in, w, h))
            or CanvasPictures.default_box(self.view, self.sw, self.sh, w, h)
        local now_ms = note.clock()
        local custom = {}
        for k, v in pairs(opts.custom or {}) do
            custom[k] = v
        end
        custom.kobodraw_role = opts.role
        local el = Excalidraw.image(note:next_id("image"), file_id, box[1], box[2],
            box[3] - box[1], box[4] - box[2], note:next_seed(), now_ms, custom)
        local removed = opts.replace_role and ImageFiles.with_role(note, opts.replace_role) or {}
        note.files[file_id] = note.files[file_id] or ImageFiles.meta(file_id, mime, now_ms)
        self:end_pictures_change({ note:apply(Ink.change(removed, { el }, false,
            opts.at == "bottom" and 1 or nil)) })
        return el
    end

    -- Adds a picture from a BlitBuffer, written as PNG. opts as for
    -- add_image. Returns the new element, or nil and why not.
    function Canvas:add_image_bb(bb, opts)
        local path = self.store.dir .. "/.picture-" .. tostring(os.time()) .. ".png"
        local ok, err = pcall(bb.writePNG, bb, path)
        local f = ok and io.open(path, "rb")
        local data = f and f:read("*a")
        if f then
            f:close()
        end
        os.remove(path)
        if not data then
            return nil, tostring(err or "could not write the picture")
        end
        return self:add_image(data, opts)
    end

    -- Removes the pictures of a role as one undoable change. Returns true
    -- when there was any.
    function Canvas:remove_pictures(role)
        local found = ImageFiles.with_role(self.note, role)
        if #found == 0 then
            return false
        end
        self:end_pictures_change({ self.note:apply(Ink.change(found, {})) })
        return true
    end

    -- Syncs, saves and shows a change to the note's pictures.
    function Canvas:end_pictures_change(effects)
        self:sync_effects(effects)
        self:after_change()
        self:check_selection()
        self:show_canvas(false, self:redraw_all(), "full")
    end

    -- The hub adds new elements on top; a snapshot tells it a picture went
    -- below the others. Called for every change sent.
    function Canvas:sync_picture_order(effects)
        if not (self.sync and self.sync:is_ready()) then
            return
        end
        for _, effect in ipairs(effects) do
            for _, el in ipairs(effect.added or {}) do
                if el.type == "image" and self.note.elements[#self.note.elements] ~= el then
                    self.sync:send_snapshot(self.note)
                    return
                end
            end
        end
    end

    -- The bytes of a picture arrived: its stored copy is asked for, and
    -- the canvas redraws when this note shows it.
    function Canvas:on_picture_file(note_id, file_id)
        if not (self.active and self.images) then
            return
        end
        if note_id ~= self.note.id then
            self:want_copy(note_id, file_id)
            return
        end
        self.images:forget(file_id)
        local note = self.note
        local shown = false
        for _, el in ipairs(note.elements) do
            if el.type == "image" and el.fileId == file_id then
                shown = true
                break
            end
        end
        if not shown then
            return
        end
        self:want_copy(note_id, file_id)
        if not note.files[file_id] then
            local path, ext = self.store:file_path(note.id, file_id)
            if path then
                note.files[file_id] = ImageFiles.meta(file_id,
                    ext == "png" and ImageFiles.PNG or ImageFiles.JPEG, note.clock())
                self.autosaver:mark_dirty()
            end
        end
        if self:pen_near() then
            UIManager:scheduleIn(PEN_WAIT, function() self:on_picture_file(note_id, file_id) end)
            return
        end
        self:show_canvas(false, self:redraw_all(), "ui")
    end

    -- Mac screen picture.

    -- Asks the hub for a picture of the Mac screen under the overlay. The
    -- canvas area shown now is where the picture goes.
    function Canvas:request_screenshot()
        local reason = self.sync and self.sync:blocked_reason()
        if reason then
            self:toast_block(reason)
            return
        end
        if not (self.sync and self.sync:is_ready()) then
            toast(_("Connect to the hub first."), 3)
            return
        end
        local x, y, w, h = ImageFiles.view_box(self.view, self.sw, self.sh)
        self.screen_request = { note = self.note.id, box = { x, y, x + w, y + h } }
        self.sync:send({ t = "screenshot", note = self.note.id })
        self.asking_toast = toast(_("Asking the Mac for its screen..."), 2)
    end

    -- Handles a background line from the hub: an error, or a new screen
    -- picture ({ note, rev, file, w, h }) to fetch and place, or the screen
    -- picture cleared on the Mac. rev is compared as a whole number and may
    -- be large, such as Unix milliseconds.
    function Canvas:on_background(msg)
        if not self.active or msg.note ~= self.note.id then
            return
        end
        close_if_shown(self.asking_toast)
        self.asking_toast = nil
        if type(msg.error) == "string" and msg.error ~= "" then
            toast(msg.error, 3)
            return
        end
        if msg.cleared == true then
            -- A hub with pictures deleted the elements already; this is
            -- for one from before pictures.
            self:remove_pictures(ImageFiles.SCREEN)
            return
        end
        local rev = tonumber(msg.rev)
        if not rev then
            return
        end
        -- Placed already: the hub tells it again when the note opens, and
        -- a hub from before pictures does so until the background is hidden.
        local placed = Protocol.whole_number(rev)
        for _, el in ipairs(ImageFiles.with_role(self.note, ImageFiles.SCREEN)) do
            local data = el.customData
            -- A hub with pictures names the file; an older one only the rev.
            local same
            if msg.file ~= nil then
                same = el.fileId == msg.file
            else
                same = placed ~= nil and type(data) == "table" and data.kobodraw_rev == placed
            end
            if same then
                self:send_taken(rev)
                return
            end
        end
        self:load_screen(rev, msg.file)
    end

    -- Tells the hub the screen picture of rev is in the note, so it does
    -- not offer it again.
    function Canvas:send_taken(rev)
        local line = Protocol.background_taken_line(self.note.id, rev)
        if line and self.sync then
            self.sync:send_raw(line)
        end
    end

    -- Downloads the screen picture of rev once the pen is away, since the
    -- download holds the screen until it ends, and places it.
    function Canvas:load_screen(rev, file_id)
        if not self.active then
            return
        end
        if self.screen_loading == rev then
            return
        end
        if self:pen_near() then
            UIManager:scheduleIn(PEN_WAIT, function() self:load_screen(rev, file_id) end)
            return
        end
        self.screen_loading = rev
        local loading = InfoMessage:new{ text = _("Loading the Mac screen...") }
        UIManager:show(loading)
        UIManager:scheduleIn(0.05, function()
            self.screen_loading = nil
            if not self.active then
                close_if_shown(loading)
                return
            end
            if self:pen_near() then
                close_if_shown(loading)
                UIManager:scheduleIn(PEN_WAIT, function() self:load_screen(rev, file_id) end)
                return
            end
            UIManager:forceRePaint()
            local image, err = self:fetch_screen(rev)
            if image then
                image.rev = image.rev or rev
            end
            close_if_shown(loading)
            if not image then
                if err then
                    toast(err, 3)
                end
                return
            end
            if not (self.active and self.canvas_bb) then
                return
            end
            self:place_screen(image, file_id)
        end)
    end

    -- Downloads the note's screen picture from the hub on a TLS connection
    -- of its own. Blocks the UI thread until the download ends or times
    -- out. Returns { data, rev, w, h }, or nil and an error text. The text
    -- is nil when the sync client stopped connecting, since that is told
    -- on its own.
    function Canvas:fetch_screen(rev)
        local sync = self.sync
        local ok, image, failure = pcall(sync.fetch_background, sync, self.note.id, rev)
        if not ok then
            logger.warn("kobodraw: fetching the screen picture failed:", image)
            return nil, _("Could not load the Mac screen.")
        end
        if not image then
            logger.warn("kobodraw: fetching the screen picture failed:", failure.kind, failure.error)
            if Messages.is_block(failure.kind) then
                return nil, nil
            end
            return nil, Messages.background_failure(failure)
        end
        return image
    end

    -- Places a downloaded screen picture below everything, in place of the
    -- earlier one, fitted from the top left into the canvas area shown when
    -- it was asked for (or shown now). The Mac sends its whole screen at the
    -- size of the tablet on its side: sideways it fills the width and lines
    -- up with the Mac screen; upright the whole screen shows across the top.
    function Canvas:place_screen(image, file_id)
        local req = self.screen_request
        local box
        if req and req.note == self.note.id then
            box = req.box
        else
            local x, y, w, h = ImageFiles.view_box(self.view, self.sw, self.sh)
            box = { x, y, x + w, y + h }
        end
        self.screen_request = nil
        local el, err = self:add_image(image.data, { fit_in = box, at = "bottom", role = ImageFiles.SCREEN,
            replace_role = ImageFiles.SCREEN, file_id = file_id,
            custom = { kobodraw_rev = Protocol.whole_number(image.rev) } })
        if not el then
            logger.warn("kobodraw: the screen picture was not placed:", err)
            toast(_("The Mac screen image could not be read."), 3)
            return
        end
        if image.rev then
            self:send_taken(image.rev)
        end
    end

    -- Removes the screen picture (undoable) and tells the hub, so an old
    -- hub does not offer it again.
    function Canvas:hide_background()
        if self.sync and self.sync:is_ready() then
            self.sync:send({ t = "background", note = self.note.id, cleared = true })
        end
        self:remove_pictures(ImageFiles.SCREEN)
    end
end

return CanvasPictures
