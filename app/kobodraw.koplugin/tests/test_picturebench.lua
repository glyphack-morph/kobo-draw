local T = require("helper")
local PictureBench = require("kobodraw.picturebench")
local Geometry = require("kobodraw.geometry")

local SW, SH = 1264, 1680

-- Layout.

T.case("a picture keeps its size when it fits and shrinks to 80% of the screen otherwise", function()
    T.same({ PictureBench.fit_size(400, 300, SW, SH) }, { 400, 300 })
    local w, h = PictureBench.fit_size(1280, 326, SW, SH)
    T.eq(w, 1011)
    T.eq(h, 258)
    w, h = PictureBench.fit_size(2560, 1600, SW, SH)
    T.truthy(w <= SW * 0.8 and h <= SH * 0.8)
    T.near(w / h, 2560 / 1600, 0.01)
end)

T.case("the first half of the pictures is on the first screen, the rest just below it", function()
    local sizes = {}
    for i = 1, 10 do
        sizes[i] = { 1280, 326 }
    end
    local layout = PictureBench.layout(sizes, SW, SH)
    T.eq(#layout, 10)
    for i, l in ipairs(layout) do
        local b = l.box
        T.eq(l.on_screen, i <= 5, "picture " .. i)
        T.truthy(b[1] >= 0 and b[3] <= SW, "inside the width")
        if l.on_screen then
            T.truthy(b[2] >= PictureBench.TOP and b[4] <= SH, "on the first screen: " .. b[2] .. " " .. b[4])
        else
            T.truthy(b[2] > SH, "below the first screen")
        end
        if i > 1 then
            T.truthy(b[2] > layout[i - 1].box[4], "no overlap with the one before")
        end
    end
    -- Five do not fit at their size: those on screen shrink, the rest not.
    T.truthy(layout[1].box[3] - layout[1].box[1] < 1011)
    T.eq(layout[6].box[3] - layout[6].box[1], 1011)
    T.same(PictureBench.layout({}, SW, SH), {})
    local one = PictureBench.layout({ { 1280, 326 } }, SW, SH)
    T.truthy(one[1].on_screen)
    T.same(one[1].box, { 126, PictureBench.TOP, 126 + 1011, PictureBench.TOP + 258 })
end)

T.case("touch points are the inverse of the canvas's touch rotation", function()
    for mode = 0, 3 do
        for _, p in ipairs({ { 10, 20 }, { 600, 1000 }, { 1263, 1679 } }) do
            local w, h = mode % 2 == 1 and SH or SW, mode % 2 == 1 and SW or SH
            local rx, ry = PictureBench.touch_point(p[1], p[2], mode, w, h)
            local sx, sy = Geometry.rotate_touch(rx, ry, mode, w, h)
            T.eq(sx, p[1], "mode " .. mode)
            T.eq(sy, p[2], "mode " .. mode)
        end
    end
end)

-- Runs.

T.case("runs go from no pictures to ten, then mixed kinds, Mac screen captures and the owner's pictures", function()
    local text, mac, jpeg = { kind = "text" }, { kind = "mac" }, { kind = "jpeg" }
    local mine = { { kind = "folder", n = 1 }, { kind = "folder", n = 2 } }
    local runs = PictureBench.runs({ text = text, mac = mac, jpeg = jpeg, folder = mine })
    local labels = {}
    for i, r in ipairs(runs) do
        labels[i] = r.label
    end
    T.same(labels, { "no pictures (baseline)", "1 text screenshot", "3 text screenshots", "6 text screenshots",
        "10 text screenshots", "mixed kinds, 4 pictures", "8 Mac screen captures", "1 of your pictures",
        "10 of your pictures" })
    T.eq(#runs[5].pictures, 10)
    T.eq(runs[5].pictures[10], text)
    -- The mixed run takes the kinds that could be made, in its order.
    T.same(runs[6].pictures, { text, mac, jpeg, text })
    T.same(runs[7].pictures, { mac, mac, mac, mac, mac, mac, mac, mac })
    -- The owner's pictures in turn.
    T.same(runs[9].pictures, { mine[1], mine[2], mine[1], mine[2], mine[1], mine[2], mine[1], mine[2], mine[1], mine[2] })
    T.falsy(runs[2].missing)
    T.falsy(runs[7].missing)
end)

T.case("runs whose pictures could not be made say why", function()
    local runs = PictureBench.runs({})
    T.eq(#runs, 7)
    T.falsy(runs[1].missing)
    T.eq(runs[2].missing, "the text screenshot could not be made")
    T.eq(runs[6].missing, "no synthetic picture could be made")
    T.eq(runs[7].missing, "the Mac screen capture could not be made")
end)

T.case("the largest picture on the first screen is moved first, then the first picture", function()
    local text, mac, photo = { w = 1280, h = 326 }, { w = 2560, h = 1600 }, { w = 1600, h = 1200 }
    local mixed = { text, mac, photo, text, mac, photo }
    local sizes = {}
    for i, p in ipairs(mixed) do
        sizes[i] = { p.w, p.h }
    end
    T.same(PictureBench.move_targets(mixed, PictureBench.layout(sizes, SW, SH)), { 2, 1 })
    -- All alike, or the larger ones below the screen: the first only.
    local texts = { text, text, text }
    T.same(PictureBench.move_targets(texts, PictureBench.layout({ { 1280, 326 }, { 1280, 326 }, { 1280, 326 } }, SW,
        SH)), { 1 })
    T.same(PictureBench.move_targets({ text, mac }, PictureBench.layout({ { 1280, 326 }, { 2560, 1600 } }, SW, SH)),
        { 1 })
    T.same(PictureBench.move_targets({}, {}), {})
end)

-- Frames.

T.case("frame summary splits render, copy, wait and send, and counts late and outlined frames", function()
    local frames = {
        -- start, sent, send, copy, copied (us)
        { 0, 20000, 15000, 4000, 5000, outlines = 2, draws = 3, estimate = 0.13 },
        { 130000, 300000, 290000, 280000, 282000, outlines = 0, draws = 1, estimate = 0.13 },
        { 400000, 410000, false, false, false, draws = 0, estimate = 0.13 },
    }
    local f = PictureBench.frame_summary(frames)
    T.eq(f.n, 3)
    T.same(f.render, { 4, 150 })
    T.same(f.copy, { 1, 2 })
    T.same(f.wait, { 10, 8 })
    T.same(f.send, { 5, 10 })
    -- Work leaves out the wait; without the copy times it is all of it.
    T.same(f.work, { 10, 162, 10 })
    T.eq(f.late, 1)
    T.eq(f.outline_frames, 1)
    T.eq(f.outlines, 2)
    T.same(f.draws, { 3, 1, 0 })
    T.same(f.interval, { 280, 110 })
    T.near(f.fps, 1000 * 2 / 390, 1e-9)
    T.eq(f.estimate, 0.13)
    local empty = PictureBench.frame_summary({})
    T.eq(empty.n, 0)
    T.eq(empty.fps, nil)
end)

T.case("codec and screen texts", function()
    T.eq(PictureBench.codec_text({ decodes = 1, decode = 3, scales = 2, scale = 10 }),
        "decode 1 picture 3.00 ms, scale 2 copies 10.0 ms")
    T.eq(PictureBench.codec_text({ scales = 1, scale = 4 }), "no decode, scale 1 copy 4.00 ms")
    T.eq(PictureBench.shown_text({ shown = 12, last = 700, last_kind = "clean", panel = 1300 }),
        "first full screen update after 12.0 ms; last update (clean) after 700 ms; panel done after 1300 ms")
    T.eq(PictureBench.shown_text({}), "no full screen update; panel done: n/a")
end)

-- The whole test on fakes.

local function lift(ms, panel)
    return { redraw = 2, shown = ms, last = ms, last_kind = "clean", decodes = 0, decode = 0, scales = 0, scale = 0,
        panel = panel }
end

local function gesture(stretch)
    return {
        frames = {
            { 0, 20000, 15000, 4000, 5000, outlines = stretch and 0 or 1, draws = 2, estimate = 0.13,
                stretched = stretch and 2 or 0, stretch_ms = stretch and 4 or 0, stretch_budget = 0.026 },
            { 130000, 150000, 145000, 134000, 135000, outlines = stretch and 2 or 0, draws = 2, estimate = 0.13,
                stretched = 0, stretch_ms = 0, stretch_off = stretch, stretch_budget = 0.026 },
        },
        moves = 150, seconds = 1.5, first_frame = 11,
        during = { decodes = 0, decode = 0, scales = 0, scale = 0, evicted_decoded = 0, evicted_copies = 1 },
        lift = lift(90),
    }
end

local function fake_sys(opts)
    opts = opts or {}
    local log = { notes = 0, added = {}, opened = {}, deleted = {}, closed = 0, moved = {}, pans = 0 }
    local sys = { header = { "HEADER LINE" } }
    function sys.clock() return 0 end
    function sys.facts() return { { "device model", "fake tablet" } } end
    function sys.memory() return { rss_kb = 51200, hwm_kb = 61440, heap_kb = 2048 } end
    function sys.screen_size() return SW, SH end
    function sys.pictures(say)
        say("making")
        return {
            list = {
                { label = "text screenshot (synthetic)", kind = "text", w = 1280, h = 326, mime = "image/png",
                    bytes = string.rep("x", 2048), gen_ms = 10, encode_ms = 20 },
                { label = "Mac screen capture (synthetic)", kind = "mac", error = "error: not enough memory" },
                { label = "large Mac screen capture (synthetic)", kind = "mac_large", w = 3456, h = 2234,
                    mime = "image/png", bytes = string.rep("z", 3072), gen_ms = 10, encode_ms = 20, costs_only = true },
                { label = "your picture 1", kind = "folder", w = 800, h = 600, mime = "image/jpeg",
                    bytes = string.rep("y", 1024), read_ms = 3 },
            },
            notes = { "your pictures: 1 PNG or JPEG files in /folder" },
        }
    end
    function sys.costs(_, boxes)
        local copies = {}
        for i, b in ipairs(boxes) do
            copies[i] = { label = b[3], w = b[1], h = b[2], ms = 5, bytes = b[1] * b[2] * 4, part = i == 3 }
        end
        return { decode = { 3, 3, 4 }, decoded_type = "BBRGB24", decoded_bytes = 1280 * 326 * 3, copies = copies }
    end
    local function session(id)
        local s = { id = id }
        function s.add(_, picture, box)
            log.added[#log.added + 1] = { id = id, picture = picture, box = box }
            return { ms = 12, write = 1, decodes = 1, decode = 3, scales = 1, scale = 5, paint = 2, shown = 12,
                last = 12, last_kind = "clean", el_id = "img" .. #log.added }
        end
        function s.pan()
            log.pans = log.pans + 1
            if opts.pan_error then
                error("the pan broke", 0)
            end
            return gesture()
        end
        function s.pan_pair()
            local g = gesture()
            g.first_frame, g.gap, g.after = 560, 120, { kind = "flash_color", ago = 60 }
            return g
        end
        function s.pinch()
            local g = gesture(true)
            g.lift.evicted_decoded, g.lift.evicted_copies, g.lift.panel = 2, 1, 700
            return g
        end
        function s.ink_pair()
            if opts.no_spot then
                return nil, "no spot without pictures and coloured ink on the screen"
            end
            local g = gesture()
            g.first_frame, g.gap = 280, 400
            g.clean, g.after = { kind = "clean", at = 350 }, { kind = "clean", ago = 50 }
            return g
        end
        function s.zoom_button() return lift(20) end
        function s.move(_, el_id, box)
            log.moved[#log.moved + 1] = { el_id = el_id, box = box }
            return opts.move or { selected = false, others = 3 }
        end
        function s.memory()
            return { decoded_bytes = 1251840, copy_bytes = 1048576, decoded_n = 1, copy_n = 1, peak_decoded = 2097152,
                peak_copies = 4194304, evicted_decoded = 0, evicted_copies = 1, decoded_budget = 64 * 1048576,
                copy_budget = 48 * 1048576 }
        end
        function s.close() log.closed = log.closed + 1 end
        return s
    end
    function sys.new_note(elements)
        log.notes = log.notes + 1
        log.elements = #elements
        return session("note" .. log.notes)
    end
    function sys.open_note(id)
        log.opened[#log.opened + 1] = id
        return session(id), { load = 10, init = 14, painted = 30, shown = 30, last = 30, last_kind = "koreader",
            decodes = 1, decode = 3, scales = 1, scale = 5 }
    end
    function sys.delete_note(id)
        log.deleted[#log.deleted + 1] = id
    end
    return sys, log
end

local function fake_ui(cancel_at)
    local ui = { said = {}, shown = {}, cancel = false }
    function ui.say(text) ui.said[#ui.said + 1] = text end
    function ui.sleep() end
    function ui.progress(text)
        ui.shown[#ui.shown + 1] = text
        if cancel_at and text:find(cancel_at, 1, true) then
            ui.cancel = true
        end
    end
    function ui.cancelled() return ui.cancel end
    function ui.close_status() end
    return ui
end

local function with_small_ink(fn)
    local ink = PictureBench.INK
    PictureBench.INK = { strokes = 4, points = 5, shapes = 2, seed = 7 }
    local ok, err = pcall(fn)
    PictureBench.INK = ink
    if not ok then
        error(err, 0)
    end
end

local function has(text, line)
    T.truthy(text:find(line, 1, true), "missing line " .. line .. "\n" .. text)
end

T.case("the whole test adds, opens, pans, zooms, moves and reads memory per run, and always deletes", function()
    with_small_ink(function()
        local sys, log = fake_sys()
        local ui = fake_ui()
        local text = PictureBench.run(sys, ui):text()
        for _, line in ipairs({
            "kobo-draw picture speed test, version 3", "HEADER LINE", "device model: fake tablet",
            "text screenshot (synthetic): 1280x326 PNG, 2 KB; generated in 10.0 ms, encoded in 20.0 ms",
            "  decode: median 3.00 ms, p95 4.00, max 4.00, min 3.00, n 3  (into BBRGB24, 1.2 MB)",
            "  scaled copy at its size in a note, 1011x258: 5.00 ms, 1.0 MB",
            "  scaled copy zoom 2, 2022x516: 5.00 ms, 4.0 MB, the part on screen",
            "Mac screen capture (synthetic): skipped, error: not enough memory",
            "your picture 1: 800x600 JPEG, 1 KB; read in 3.00 ms",
            "your pictures: 1 PNG or JPEG files in /folder",
            "Run 1 of 9: no pictures (baseline)", "Run 5 of 9: 10 text screenshots",
            "Run 6 of 9: mixed kinds, 2 pictures", "Run 7 of 9: 8 Mac screen captures",
            "8 Mac screen captures: skipped, the Mac screen capture could not be made",
            "Run 8 of 9: 1 of your pictures", "Run 9 of 9: 10 of your pictures",
            "large Mac screen capture (synthetic): 3456x2234 PNG, 3 KB; generated in 10.0 ms, encoded in 20.0 ms; timed here only, in no run",
            "5 on the first screen, 5 just below it",
            "add 1 (text screenshot (synthetic), on screen): 12.0 ms = write 1.00 + decode 1 picture 3.00 ms, scale 1 copy 5.00 ms + paint 2.00; first full screen update after 12.0 ms",
            "add 10 (text screenshot (synthetic), below the screen): ",
            "open: first full paint after 30.0 ms: load 10.0, canvas set up with the first render 14.0 (decode 1 picture 3.00 ms, scale 1 copy 5.00 ms), painted by KOReader after 30.0",
            "pan down 1.5 screens, bringing in the pictures below: 2 frames in 1.50 s (7.69 per s), 150 finger moves",
            "== Run 1 of 9: no pictures (baseline) ==\n  ink: 4 pen strokes of 5 points and 2 shapes over three screens\nopen: ",
            "\npan down 1.5 screens: 2 frames in 1.50 s",
            "  first frame sent 11.0 ms after the fingers started",
            "  frames with outlines instead of pictures: 1 of 2 (1 outline drawn); pictures drawn per frame: median 2.00, max 2.00",
            "  late frames (work longer than the pacer's frame time): 0 of 2; pacer frame time 130 ms",
            "  during the gesture: no decode, no scale; cache evictions: 0 decoded, 1 copies",
            "  lift to the final screen: redraw: 2.00 ms (no decode, no scale); first full screen update after 90.0 ms",
            "pan back up to the start: ", "pinch zoom in to 2x: ", "pinch zoom out to 1x: ",
            "pan down 1.5 screens at 2x: ", "pan back up at 2x: ",
            "  frames with pictures stretched from a copy at another size: 0 of 2 (0 stretches); fallback to outlines: no",
            "pinch zoom in to 2x: 2 frames in 1.50 s (7.69 per s), 150 finger moves\n  first frame sent 11.0 ms after the fingers started",
            "  frames with pictures stretched from a copy at another size: 1 of 2 (2 stretches); fallback to outlines: yes, at frame 2 of 2 (budget 26.0 ms a frame)",
            "  stretch per frame: median 4.00 ms, p95 4.00, max 4.00, min 4.00, n 1  (budget 26.0 ms a frame)",
            "black ink away from the pictures and from coloured ink, then a pan 0.5 screens down as soon as its clean refresh went out: the clean refresh (clean) went out 350 ms after the pen lift, the touch came 50.0 ms after it",
            "pan right after the ink: 2 frames in 1.50 s (7.69 per s), 150 finger moves\n  first frame sent 280 ms after the fingers started",
            "  lift to the final screen: redraw: 2.00 ms (no decode, no scale; cache evictions: 2 decoded, 1 copies); first full",
            "back to back: pan down 1.5 screens again, then back up as soon as the screen after it went out: the second touch 120 ms after the lift, 60.0 ms after that update (flash_color)",
            "pan back up right after: 2 frames in 1.50 s (7.69 per s), 150 finger moves\n  first frame sent 560 ms after the fingers started",
            "zoom button in (1.25x): redraw: 2.00 ms", "zoom button out (back to 1x): redraw: 2.00 ms",
            "move a picture: skipped, no picture",
            "move a picture: skipped: this build cannot select pictures",
            "  the lasso around it selected 3 other elements and not the picture",
            "memory: VmRSS 50 MB (+0 MB since the start), Lua heap 2.0 MB",
            "  decoded pictures 1.2 MB of 64.0 MB (1), scaled copies 1.0 MB of 48.0 MB (1)",
            "  peak decoded 2.0 MB, peak copies 4.0 MB; evictions 0 decoded, 1 copies",
            "== Summary ==", "picture caches: peak decoded 2.0 MB, peak copies 4.0 MB", "parts skipped: 2",
            "8 Mac screen captures      0       -       -       -       -        -       -       -       -       -",
            "8 Mac screen captures      0       -           -       -      -      -        -        -        -      -",
        }) do
            has(text, line)
        end
        -- Every note is closed, opened again, closed and deleted.
        T.eq(log.notes, 8)
        T.same(log.deleted, { "note1", "note2", "note3", "note4", "note5", "note6", "note7", "note8" })
        T.same(log.opened, log.deleted)
        T.eq(log.closed, 16)
        -- 0 + 1 + 3 + 6 + 10 text screenshots, 2 mixed, 1 + 10 of the
        -- owner's one picture.
        T.eq(#log.added, 33)
        T.eq(log.elements, 4 + 2)
        -- The first picture of each run is the one moved, in its box.
        T.eq(#log.moved, 7)
        T.eq(log.moved[1].el_id, "img1")
        T.same(log.moved[1].box, log.added[1].box)
        T.falsy(text:find("\226\128\148", 1, true), "an em dash in the report")
    end)
end)

T.case("a picture that can be selected gets its lasso, move and resize reported", function()
    with_small_ink(function()
        local function drag(ms)
            return { previews = { ms, ms, ms * 2 }, decodes = 0, decode = 0, scales = 3, scale = 15, lift = lift(700),
                updates = { n = 3, kinds = { pen = 2, du = 1 }, interval = { 100, 140 }, seconds = 1 } }
        end
        local sys = fake_sys({ move = { selected = true, selected_n = 4, lasso = { samples = 120, lift = lift(800) },
            move = drag(1), resize = drag(6) } })
        local text = PictureBench.run(sys, fake_ui()):text()
        for _, line in ipairs({
            "move a picture: lasso around text screenshot (synthetic), 120 pen samples, 4 elements selected",
            "lasso: pen lift to the selection shown: 2.00 ms (no decode, no scale); first full screen update after 800 ms",
            "move: preview per pen move: median 1.00 ms, p95 2.00, max 2.00, min 1.00, n 3",
            "move: 3 display updates during the drag of 1.00 s (3.00 per s): du 1, pen 2",
            "move: time between display updates: median 120 ms, p95 140, max 140, min 100, n 2  (what the eye sees)",
            "move: during the drag no decode, scale 3 copies 15.0 ms",
            "move: pen lift to the final screen: drop: 2.00 ms",
            "resize by a corner: preview per pen move: median 6.00 ms",
            "run                        N     add    open  o.done     pan outlines    lift  l.done    zoom  z.done",
            "1 text screenshot          1    12.0    30.0     n/a    10.0      1/2    90.0     n/a    90.0     700",
            "run                        N     b2b         ink   i.b2b  pinch  z.pan     move   resize  evicted  VmRSS",
            "1 text screenshot          1     560       clean     280    1/2    0/2     1.00     6.00        0     50",
        }) do
            has(text, line)
        end
        T.falsy(text:find("cannot select pictures", 1, true))
    end)
end)

T.case("a step that fails is reported and the run goes on, and the note is still deleted", function()
    with_small_ink(function()
        local sys, log = fake_sys({ pan_error = true })
        local text = PictureBench.run(sys, fake_ui()):text()
        has(text, "pan down: skipped, error: the pan broke")
        has(text, "pan up: skipped, error: the pan broke")
        has(text, "zoomed pan down: skipped, error: the pan broke")
        has(text, "pinch zoom in to 2x: ")
        has(text, "== Summary ==")
        T.eq(#log.deleted, 8)
    end)
end)

T.case("cancel between runs ends with the summary of the runs done", function()
    with_small_ink(function()
        local sys, log = fake_sys()
        local ui = fake_ui("Run 3 of")
        local text = PictureBench.run(sys, ui):text()
        has(text, "== Cancelled ==")
        has(text, "cancelled by the owner before run 3 of 9")
        has(text, "Run 2 of 9: 1 text screenshot")
        T.falsy(text:find("Run 3 of 9: 3", 1, true))
        has(text, "== Summary ==")
        T.same(log.deleted, { "note1", "note2" })
    end)
end)

T.case("a failure inside a run closes and deletes its note", function()
    with_small_ink(function()
        local sys, log = fake_sys()
        local open_note = sys.open_note
        sys.open_note = function(id)
            local s, times = open_note(id)
            s.memory = function() error("no memory left", 0) end
            return s, times
        end
        local text = PictureBench.run(sys, fake_ui()):text()
        has(text, "no pictures (baseline): skipped, error: no memory left")
        T.eq(#log.deleted, 8)
        T.eq(log.closed, 16)
    end)
end)

T.case("black ink without a clear spot is skipped and the run goes on", function()
    with_small_ink(function()
        local sys = fake_sys({ no_spot = true })
        local text = PictureBench.run(sys, fake_ui()):text()
        has(text, "black ink away from the pictures, then a pan: skipped, no spot without pictures and coloured ink on the screen")
        has(text, "pan back up to the start: ")
    end)
end)

T.case("an optional footer goes before the end", function()
    with_small_ink(function()
        local sys = fake_sys()
        local counts, mixed = PictureBench.COUNTS, PictureBench.MIXED
        PictureBench.COUNTS, PictureBench.MIXED = { 0 }, {}
        sys.footer = function() return "Simulator", { "a line" } end
        local ok, text = pcall(function() return PictureBench.run(sys, fake_ui()):text() end)
        PictureBench.COUNTS, PictureBench.MIXED = counts, mixed
        T.truthy(ok, tostring(text))
        T.truthy(text:find("== Simulator ==\na line\n\n== End ==", 1, true), text)
    end)
end)
