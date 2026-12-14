local T = require("helper")
local Fakes = require("fakes")

-- Stand-ins for the KOReader modules canvas_pictures.lua loads.
local scheduled = {}
package.preload["ui/widget/infomessage"] = function()
    return { new = function(_, o) return o end }
end
package.loaded["ui/uimanager"] = (function()
    return {
        show = function() end,
        close = function() end,
        forceRePaint = function() end,
        scheduleIn = function(_, sec, fn) scheduled[#scheduled + 1] = fn end,
        unschedule = function(_, fn)
            for i = #scheduled, 1, -1 do
                if scheduled[i] == fn then table.remove(scheduled, i) end
            end
        end,
    }
end)()
package.preload["logger"] = package.preload["logger"] or function()
    return { warn = function() end, info = function() end, dbg = function() end }
end
package.loaded["gettext"] = package.loaded["gettext"] or function(text) return text end
package.loaded["ffi/util"] = package.loaded["ffi/util"] or {
    template = function(text, ...)
        local args = { ... }
        return (text:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)]) end))
    end,
}

local CanvasPictures = require("kobodraw.canvas_pictures")
local Geometry = require("kobodraw.geometry")
local ImageFiles = require("kobodraw.image_files")
local Ink = require("kobodraw.ink")
local X = require("kobodraw.excalidraw")

local Canvas = {}
Canvas.__index = Canvas
local toasts = {}
CanvasPictures.install(Canvas, {
    toast = function(text) toasts[#toasts + 1] = text return {} end,
    close_if_shown = function() end,
})

-- A canvas with what the picture code uses, on an in memory store and a
-- fake sync client.
local function new_canvas()
    local files = {}
    local store = {
        dir = "/tmp",
        write_file = function(_, note_id, file_id, data)
            local mime = ImageFiles.check(data)
            if not mime then return nil, "bad" end
            files[note_id .. "/" .. file_id] = data
            return mime
        end,
        file_path = function(_, note_id, file_id)
            if files[note_id .. "/" .. file_id] then return "/p", "png" end
        end,
    }
    local sent, raw, snapshots = {}, {}, 0
    local sync = {
        is_ready = function() return true end,
        blocked_reason = function() return nil end,
        send = function(_, msg) sent[#sent + 1] = msg return true end,
        send_raw = function(_, line) raw[#raw + 1] = line return true end,
        send_snapshot = function() snapshots = snapshots + 1 end,
        send_all = function(_, msgs) for _, m in ipairs(msgs) do sent[#sent + 1] = m end end,
        files = { download = function() end },
        fetch_background = function() return nil, { kind = "missing" } end,
    }
    local note = Ink.new_note{ id = "n1", name = "n", created = 1, updated = 1, clock = function() return 1000 end }
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1) }))
    local c = setmetatable({
        note = note, view = Geometry.Viewport.new(100, 50, 2), sw = 1000, sh = 600,
        store = store, sync = sync, active = true, canvas_bb = {},
        renderer = {}, redraws = 0,
        autosaver = { mark_dirty = function() end },
    }, Canvas)
    function c:sync_effects(effects)
        for _, e in ipairs(effects) do
            self.sync:send_all(Ink.change_messages(self.note.id, e))
        end
        self:sync_picture_order(effects)
    end
    function c:after_change() end
    function c:check_selection() end
    function c:redraw_all() self.redraws = self.redraws + 1 end
    function c:show_canvas() end
    function c:pen_near() return false end
    c.files, c.sent, c.raw = files, sent, raw
    c.snapshots = function() return snapshots end
    return c
end

T.case("a picture from bytes goes on top, centred and fitted, and can be undone", function()
    local c = new_canvas()
    local el = assert(c:add_image(Fakes.png(2000, 100)))
    T.eq(c.note.elements[#c.note.elements], el)
    T.eq(el.type, "image")
    T.eq(el.locked, true)
    -- The view shows 500 by 300 canvas units from (100, 50).
    T.near(el.width, 400, 1e-9)
    T.near(el.x, 150, 1e-9)
    T.near(el.y + el.height / 2, 200, 1e-9)
    T.truthy(c.files["n1/" .. el.fileId])
    T.eq(c.note.files[el.fileId].mimeType, "image/png")
    T.eq(c.sent[#c.sent].t, "add")
    T.eq(c.snapshots(), 0)
    c.note:undo()
    T.eq(#c.note.elements, 1)
    T.eq(c:add_image("not a picture"), nil)
end)

T.case("shows_pictures answers for a screen area, through the view that shows it", function()
    local c = new_canvas()
    function c:shown_view() return self.view end
    -- The view puts canvas (100, 50) at the top left, twice the size: the
    -- picture covers the screen from (100, 100) to (300, 200).
    assert(c:add_image(Fakes.png(200, 100), { box = { 150, 100, 250, 150 } }))
    T.truthy(c:shows_pictures(0, 0, 1000, 600), "the whole screen")
    T.truthy(c:shows_pictures(250, 180, 16, 16), "inside it")
    T.falsy(c:shows_pictures(400, 100, 100, 100), "right of it")
    T.falsy(c:shows_pictures(100, 300, 200, 100), "below it")
    T.falsy(c:shows_pictures(100, 100, 0, 50), "an empty area")
    -- On the card screen the header rows above the pane show the note
    -- through their own view: here the picture at the top left.
    c.card = { layout = { pane = { 0, 250 } }, hview = Geometry.Viewport.new(150, 100, 1) }
    T.truthy(c:shows_pictures(0, 0, 50, 30), "in the header")
    T.falsy(c:shows_pictures(400, 0, 100, 100), "in the header, away from it")
    T.falsy(c:shows_pictures(100, 250, 200, 100), "in the pane, below it")
    T.falsy(c:shows_pictures(100, 100, 200, 100), "where the pane's view would have it, under the header")
    -- The pane's view puts the picture at rows 400 to 500.
    c.view = Geometry.Viewport.new(100, -100, 2)
    T.truthy(c:shows_pictures(0, 200, 400, 250), "an area across header and pane")
    T.falsy(c:shows_pictures(0, 200, 400, 150), "the same area ending above it")
end)

T.case("picture_rects lists the screen rects of the pictures on the screen, through the view that shows them", function()
    local c = new_canvas()
    function c:shown_view() return self.view end
    local out = { 9, 9, 9, 9, 9 }
    T.eq(c:picture_rects(out), 0, "no picture")
    T.eq(#out, 0, "the list is cleared")
    -- The picture covers the screen from (100, 100) to (300, 200), with
    -- its box half its stroke width (2) larger; another lies off screen.
    assert(c:add_image(Fakes.png(200, 100), { box = { 150, 100, 250, 150 } }))
    assert(c:add_image(Fakes.png(200, 100), { box = { 3000, 100, 3100, 150 } }))
    T.eq(c:picture_rects(out), 1)
    T.eq(#out, 4)
    T.near(out[1], 98, 1e-9)
    T.near(out[2], 98, 1e-9)
    T.near(out[3], 204, 1e-9)
    T.near(out[4], 104, 1e-9)
    -- A turned picture counts with the box around it as it shows, turned
    -- a quarter around its middle (200, 200).
    local turned = X.image("t1", "f1", 150, 175, 100, 50, 1, 1)
    turned.angle = math.pi / 2
    c.note:apply(Ink.change({}, { turned }))
    T.eq(c:picture_rects(out), 2)
    local want = { 98, 98, 204, 104, 148, 198, 104, 204 }
    for i = 1, 8 do
        T.near(out[i], want[i], 1e-9)
    end
    -- Clipped to the screen.
    c.view = Geometry.Viewport.new(200, 50, 2)
    T.eq(c:picture_rects(out), 2)
    T.near(out[1], 0, 1e-9)
    T.near(out[3], 102, 1e-9)
    -- On the card screen the header rows show the note through their own
    -- view, both pictures near the top left; the pane's view puts the
    -- turned one just below the header.
    c.view = Geometry.Viewport.new(100, 50, 2)
    c.card = { layout = { pane = { 0, 250 } }, hview = Geometry.Viewport.new(150, 100, 1) }
    T.eq(c:picture_rects(out), 3)
    T.eq(#out, 12)
    want = { 0, 0, 101, 51, 24, 49, 52, 102, 148, 250, 104, 152 }
    for i = 1, 12 do
        T.near(out[i], want[i], 1e-9)
    end
end)

T.case("the screen picture goes below everything and replaces the earlier one", function()
    local c = new_canvas()
    c:request_screenshot()
    T.eq(c.sent[#c.sent].t, "screenshot")
    local hub_file = string.rep("5a", 20)
    c:place_screen({ data = Fakes.png(1000, 600), rev = 1794390000123 }, hub_file)
    local pic = c.note.elements[1]
    T.eq(pic.fileId, hub_file)
    T.eq(ImageFiles.role(pic), "screen")
    T.eq(pic.x, 100)
    T.eq(pic.y, 50)
    T.eq(pic.width, 500)
    T.eq(pic.height, 300)
    T.eq(c.snapshots(), 1)
    T.truthy(c.raw[1]:find('"rev":1794390000123}\n', 1, true), c.raw[1])
    local taken = require("kobodraw.jsoncodec").decode(c.raw[1])
    T.eq(taken.t, "background")
    T.eq(taken.taken, true)
    T.truthy(c:has_screen_picture())

    -- The hub offers the same picture again: nothing changes, it is taken.
    c:on_background({ t = "background", note = "n1", rev = 1794390000123, file = hub_file })
    T.eq(#c.raw, 2)
    T.eq(#scheduled, 0)

    c:place_screen({ data = Fakes.png(1000, 600), rev = 1794390000999 }, nil)
    local screens = ImageFiles.with_role(c.note, "screen")
    T.eq(#screens, 1)
    T.truthy(screens[1].fileId ~= hub_file)
    T.eq(c.note.elements[1], screens[1])
    T.eq(#c.note.elements, 2)
    c.note:undo()
    T.eq(ImageFiles.with_role(c.note, "screen")[1].fileId, hub_file)

    c:hide_background()
    T.falsy(c:has_screen_picture())
    T.eq(#c.note.elements, 1)
    local cleared
    for _, m in ipairs(c.sent) do
        if m.t == "background" and m.cleared then cleared = true end
    end
    T.truthy(cleared)
end)

T.case("the Mac's whole screen fits the view from its top left, keeping its proportions", function()
    local c = new_canvas()
    c:request_screenshot()
    -- Wider than the view (the tablet upright): the whole width, at the top.
    c:place_screen({ data = Fakes.png(2000, 800), rev = 1 }, nil)
    local pic = ImageFiles.with_role(c.note, "screen")[1]
    T.eq(pic.x, 100)
    T.eq(pic.y, 50)
    T.near(pic.width, 500, 1e-9)
    T.near(pic.height, 200, 1e-9)
    -- Taller than the view: the whole height, at the left.
    c:request_screenshot()
    c:place_screen({ data = Fakes.png(600, 600), rev = 2 }, nil)
    pic = ImageFiles.with_role(c.note, "screen")[1]
    T.eq(pic.x, 100)
    T.eq(pic.y, 50)
    T.near(pic.width, 300, 1e-9)
    T.near(pic.height, 300, 1e-9)
end)

T.case("a new offered screen picture is fetched once the pen is away", function()
    local c = new_canvas()
    c:on_background({ t = "background", note = "n1", rev = 7, file = string.rep("1a", 20) })
    T.eq(#scheduled, 1)
    table.remove(scheduled, 1)()
    T.eq(toasts[#toasts], "The Mac has no screen picture for this note.")
    c:on_background({ t = "background", note = "other", rev = 8 })
    T.eq(#scheduled, 0)
end)

-- Stored copies: asked for when a large picture arrives, made one at a
-- time while nothing waits.

local function copy_canvas()
    local c = new_canvas()
    c.store.copy_path = function(_, note_id, file_id) return "/c/" .. note_id .. "/" .. file_id end
    c.copy_queue = { list = {}, keys = {} }
    c.copies_fn = function() c:make_copies() end
    c.gesture, c.refresh = {}, {}
    c.made = {}
    c.steps = {}
    c.images = {
        -- Two steps a copy: the first returns false (more to come).
        copy_step = function(_, file_id)
            c.steps[file_id] = (c.steps[file_id] or 0) + 1
            if c.steps[file_id] < 2 then
                return false
            end
            c.made[#c.made + 1] = file_id
            return true, 1, 10, 10
        end,
        forget = function() end,
    }
    return c
end

local function queued(c)
    local out = {}
    for _, job in ipairs(c.copy_queue.list) do
        out[#out + 1] = job.note .. "/" .. job.file
    end
    return out
end

T.case("only a picture larger than the screen asks for a stored copy when it is added", function()
    local c = copy_canvas()
    for i = #scheduled, 1, -1 do scheduled[i] = nil end
    -- The 1000 x 600 screen shows 1000 x 500 of a 2000 x 1000 picture.
    local big = assert(c:add_image(Fakes.png(2000, 1000)))
    assert(c:add_image(Fakes.png(900, 500)))
    T.same(queued(c), { "n1/" .. big.fileId })
    T.eq(#scheduled, 1)
    T.eq(scheduled[1], c.copies_fn)
    -- Asked again while queued: once.
    c:want_copy("n1", big.fileId)
    T.eq(c:copies_pending(), 1)
    T.eq(#scheduled, 1)
    -- Without stored copies in the store nothing is queued.
    local plain = new_canvas()
    plain.copy_queue = { list = {}, keys = {} }
    plain:add_image(Fakes.png(2000, 1000))
    T.eq(plain:copies_pending(), 0)
end)

T.case("a stored copy waits for the pen, a moving canvas and the screen, then is made", function()
    local c = copy_canvas()
    for i = #scheduled, 1, -1 do scheduled[i] = nil end
    c:want_copy("n1", "f1")
    c:want_copy("n1", "f2")
    local near = true
    function c:pen_near() return near end
    c:make_copies()
    T.eq(#c.made, 0)
    T.eq(scheduled[#scheduled], c.copies_fn, "tried again later")
    near = false
    for _, busy in ipairs({
        function() c.gesture.pan_start = { 0, 0 } end,
        function() c.gesture.zoom_start = 1 end,
        function() c.gesture.frame_due = true end,
        function() c.gesture.rough = true end,
        function() c.refresh.show = true end,
        function() c.refresh.cw = 10 end,
        function() c.refresh.waiting = { count = 1 } end,
    }) do
        c.gesture, c.refresh = {}, {}
        busy()
        c:make_copies()
        T.eq(#c.made, 0)
    end
    c.gesture, c.refresh = {}, {}
    c.active = false
    c:make_copies()
    T.eq(#c.made, 0, "not while the canvas is away")
    c.active = true
    c:make_copies()
    T.eq(c.steps.f1, 1, "one step")
    T.eq(#c.made, 0)
    T.eq(c:copies_pending(), 2)
    T.eq(scheduled[#scheduled], c.copies_fn, "the next step comes later")
    -- Between steps the pen comes back: the copy waits.
    near = true
    c:make_copies()
    T.eq(c.steps.f1, 1)
    near = false
    c:make_copies()
    T.same(c.made, { "f1" }, "one at a time")
    T.eq(c:copies_pending(), 1)
    c:make_copies()
    c:make_copies()
    T.same(c.made, { "f1", "f2" })
    T.eq(c:copies_pending(), 0)
    -- Made: the same picture may be asked for again later.
    c:want_copy("n1", "f1")
    T.eq(c:copies_pending(), 1)
    -- A copy that fails is logged and the queue goes on.
    c.images.copy_step = function() error("broken") end
    c:want_copy("n1", "f3")
    c:make_copies()
    T.eq(c:copies_pending(), 1)
end)

T.case("a picture of another note that arrives gets its copy from a painter of its own", function()
    local c = copy_canvas()
    local Images = require("kobodraw.images")
    local new = Images.new
    local made
    local painters = 0
    Images.new = function(opts)
        local images = new(opts)
        painters = painters + 1
        local steps = 0
        function images.copy_step(_, file_id)
            steps = steps + 1
            made = { file_id = file_id, path = opts.copy_path(file_id), budget = opts.decoded_budget,
                write = opts.write_file ~= nil, steps = steps }
            if steps < 3 then
                return false
            end
            return true, 1, 10, 10
        end
        local free = images.free
        function images.free(this)
            made.freed = true
            return free(this)
        end
        return images
    end
    local ok, err = pcall(function()
        c:on_picture_file("n2", "f9")
        T.same(queued(c), { "n2/f9" })
        c:make_copies()
        c:make_copies()
        T.falsy(made.freed, "kept between steps")
        c:make_copies()
    end)
    Images.new = new
    assert(ok, err)
    T.eq(painters, 1, "one painter for all the steps")
    T.eq(made.steps, 3)
    T.eq(made.file_id, "f9")
    T.eq(made.path, "/c/n2/f9")
    T.eq(made.budget, 0)
    T.truthy(made.write)
    T.truthy(made.freed)
    T.eq(c:copies_pending(), 0)
    T.eq(#c.made, 0, "not the open note's painter")
    -- A picture the open note shows asks too; one it does not show is not
    -- drawn and waits for its first decode.
    local el = assert(c:add_image(Fakes.png(300, 200)))
    c:on_picture_file("n1", el.fileId)
    T.same(queued(c), { "n1/" .. el.fileId })
    c:on_picture_file("n1", "unshown")
    T.eq(c:copies_pending(), 1)
end)
