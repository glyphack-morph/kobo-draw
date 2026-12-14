--[[
The picture speed test: how fast the canvas handles notes with pictures
(Excalidraw image elements) while nobody touches the tablet, and how much
memory the pictures take. It writes a plain text report like the speed
test (speedtest.lua), whose statistics and report builder it uses.

The pictures are the plugin's own (PictureBench.PICTURES, in its
benchmark-pictures folder, made by app/tools/bench-pictures): the same
files on every tablet and in the simulator. For each run (no pictures, 1,
3, 6 and 10 text editor screenshots, a mix of kinds, 8 Mac screen captures,
more than the cache of decoded pictures holds) a throwaway note
with ink and shapes gets its pictures one by one (1. add), is closed and
opened again (2. open), is dragged down and back up with a finger, each
drag from a still screen, then once more with the drag back up started as
soon as the screen after the drag down went out (3. pan), zoomed with two fingers and with the zoom buttons (4. zoom), and the
first picture (and in the mixed run first the Mac screen capture) is
selected with the lasso, moved and resized with the pen, in the run
without pictures a few lines of ink instead, moved only (5. move); the
memory is read after each run (6. memory). A picture larger than the
screen gets its stored copy (stored_copy.lua) after it is added, as in
real use, and the note opens again from those copies.

This file holds what needs no KOReader: the plan, the layout of the
pictures, the analysis of what was recorded and the report. It talks to
the tablet only through `sys`, which picturebench_ui.lua builds from
KOReader and the tests from fakes:

  sys.clock()           seconds, monotonic
  sys.facts()           list of { label, value }
  sys.memory()          { rss_kb, hwm_kb, heap_kb } of the process
  sys.screen_size()     sw, sh
  sys.pictures(say)     { list = { picture, ... }, notes = { text, ... } }:
                        the built-in pictures in the order of PICTURES; a
                        picture is { file, kind, name, w, h, mime, bytes,
                        read_ms } or { file, kind, name, error }
  sys.costs(picture, boxes)  the picture decoded and scaled outside any
                        note: { decode = { ms, ... }, decoded_type,
                        decoded_bytes, stored, copies = { { w, h, ms,
                        bytes, enlarged } } } for boxes { { w, h, label },
                        ... }; stored is nil for a picture that fits the
                        screen, else its stored copy { w, h, scale, write
                        (ms), bytes (on disk), load = { ms, ... }, type,
                        decoded_bytes }, and the copies are made from it
  sys.new_note(elements)     a session: a throwaway note with these
                        elements, open on the screen
  sys.open_note(id)     a session and how the note opened: { load, init,
                        decode, decodes, scale, scales, painted, shown,
                        panel } (ms; shown is when the first full screen
                        update's refresh call returned, which on the
                        tablet KOReader makes wait for the panel)
  sys.delete_note(id)   deletes the note and its picture files
  sys.header            optional lines put at the top of the report
  sys.footer()          optional: a heading and lines put at the end

A session (one open canvas) has session.id and:

  session:add(picture, box)  { ms, write, decode, decodes, scale, scales,
                        paint, shown, last, last_kind, panel, el_id, copy },
                        copy = { n, ms, decode, scale, write, bytes, w, h,
                        steps, longest (ms of the longest step) } when the
                        canvas made a stored copy after the add
  session:pan(dy, seconds)   a one finger drag by dy screen pixels (up is
                        negative): { frames, moves, first_frame, during,
                        lift }, see PictureBench.frame_summary
  session:pinch(ratio, seconds)  a two finger zoom about the screen centre:
                        as pan
  session:pan_pair(dy, seconds)  a pan by dy and, as soon as the screen
                        after its lift went out, one back: the second's
                        record as pan, with gap (ms from the first lift to
                        the second touch) and after = { kind, ago } (the
                        update after the lift, ms before the touch) or nil
  session:ink_pair(dy, seconds)  black ink where no picture and no
                        coloured ink lies, a pan by dy as soon as the
                        ink's clean refresh went out, and a pan back: the
                        first pan's record as pan_pair's, with clean =
                        { kind, at (ms from the pen lift) } or nil; or nil
                        and why when the screen has no such spot
  session:zoom_button(id)    "zoom_in" or "zoom_out": a lift record
  session:move(el_id, box)   lasso around the picture, move, resize:
                        { selected = false, others (elements the lasso
                        took instead) } or { selected = true,
                        selected_n, lasso, move, resize }; lasso is
                        { samples, lift }, move and resize are
                        { previews = { ms, ... }, decodes, decode, scales,
                        scale, boxes (pictures painted as the box that
                        stands in for them while they are dragged),
                        lift, updates = { n, kinds = { kind = n },
                        interval = { ms, ... }, seconds } (the display
                        updates sent while the pen moved), estimates =
                        { down, lift } (the canvas's estimates of the
                        update times by kind in seconds, inflight.lua),
                        waits = { kind = { n, blocked = { ms, ... } } }
                        (its waits for the panel during the drag by the
                        kind waited for, nil when it cannot ask the
                        driver), broken (why it stopped asking, or nil) }
  session:move_ink()    lasso around a few lines of ink in a note
                        without pictures and a move: as move, without
                        resize
  session:memory()      { decoded_bytes, copy_bytes, decoded_n, copy_n,
                        peak_decoded, peak_copies, evicted_decoded,
                        evicted_copies, decoded_budget, copy_budget }
  session:close()       closes the canvas (the note is saved)

A lift record says what followed the end of a gesture or a change: { redraw
(ms of the call that ended it), decodes, decode, loads, load (stored
copies), scales, scale, ups, up (the scaled copies enlarged by nearest
neighbour, part of scales and scale) (counts and ms inside it), shown (ms
to the first full screen update), last (ms to the last update before the
screen stayed still), last_kind, panel (ms until the panel finished that
update, nil without the display driver) }.

`ui`: ui.say(text), ui.sleep(sec), ui.progress(text, sec) (a window with
Cancel), ui.cancelled(), ui.close_status().

Every step is guarded: a failure, also running out of memory, is
reported as a skipped line and the test goes on with the next step.
]]

local SpeedTest = require("kobodraw.speedtest")

local Stats, Report, num = SpeedTest.Stats, SpeedTest.Report, SpeedTest.num
local floor, max, min = math.floor, math.max, math.min

local PictureBench = {}

-- 5: the frames of a pan and the previews of a selection drag show a box
-- where each picture goes; the reports count the boxes.
PictureBench.VERSION = 5

-- Pictures per run of text screenshots.
PictureBench.COUNTS = { 0, 1, 3, 6, 10 }
-- The built-in pictures, in the plugin's benchmark-pictures folder (made by
-- app/tools/bench-pictures, see its README): the file, the kind the runs
-- ask for and the name the report gives it, with its size and format
-- ("text editor 1280x326 PNG"). The text editor screenshot is the typical
-- picture; the larger Mac screen capture is only timed in the Pictures
-- part, as no run uses its kind.
PictureBench.PICTURES = {
    { file = "text-editor.png", kind = "text", name = "text editor" },
    { file = "code-editor.png", kind = "code", name = "code editor" },
    { file = "terminal.png", kind = "terminal", name = "terminal" },
    { file = "docs-page.png", kind = "docs", name = "docs page" },
    { file = "mac-screen.png", kind = "mac", name = "Mac screen" },
    { file = "mac-screen-16in.png", kind = "mac_large", name = "Mac screen 16 inch" },
    { file = "window-shadow.png", kind = "alpha", name = "window with shadow" },
    { file = "photo.jpg", kind = "photo", name = "photo" },
    { file = "web-page.jpg", kind = "web_jpeg", name = "web page" },
}
-- The folder of the built-in pictures, inside the plugin's folder.
function PictureBench.pictures_dir()
    return require("kobodraw.plugin_dir") .. "/benchmark-pictures"
end

-- The bytes of the built-in pictures by file name once keep_pictures read
-- them, else nil.
PictureBench.kept = nil

-- Reads the built-in pictures into memory (about 3.6 MB), so the picture
-- test uses this version's pictures after an update replaced the plugin
-- folder, until KOReader restarts (update_ui.lua).
function PictureBench.keep_pictures()
    local dir, kept = PictureBench.pictures_dir(), {}
    for _, entry in ipairs(PictureBench.PICTURES) do
        local f = io.open(dir .. "/" .. entry.file, "rb")
        if f then
            kept[entry.file] = f:read("*a")
            f:close()
        end
    end
    PictureBench.kept = kept
end

-- The most bytes the built-in pictures may take together: the plugin
-- ships them.
PictureBench.PICTURES_MAX_BYTES = 4 * 1024 * 1024
-- The mixed run: four kinds on the first screen (with the window that has
-- a see-through shadow and the JPEG photo) and four below it.
PictureBench.MIXED = { "text", "mac", "alpha", "photo", "code", "terminal", "docs", "web_jpeg" }
-- Mac screen captures in the run of large pictures: half of them on the
-- first screen, the pan brings three more into view. Decoded whole, six
-- would take more than the cache's 64 MB; their stored copies all fit.
-- Each is added as a file of its own with a new file id, so the cache
-- keeps them apart.
PictureBench.MAC_RUN = 8
-- The ink and shapes of every note, over three screens.
PictureBench.INK = { strokes = 300, points = 40, shapes = 30, seed = 7 }
-- A picture gets at most this share of the screen's width and height, as
-- canvas:add_image gives it without a box.
PictureBench.FIT = 0.8
-- Screen pixels above the first picture (clear of the toolbar toggles, so
-- the lasso can go round it) and between pictures.
PictureBench.TOP = 200
PictureBench.GAP = 40
-- The pan: screens down, then back up, in seconds.
PictureBench.PAN_SCREENS = 1.5
PictureBench.PAN_SECONDS = 1.5
-- The pinch zoom: in seconds.
PictureBench.PINCH_SECONDS = 0.8
-- The pan right after black ink: screens and seconds.
PictureBench.INK_PAN_SCREENS = 0.5
PictureBench.INK_PAN_SECONDS = 0.75
-- Seconds the window with Cancel shows between steps.
PictureBench.PROGRESS = 1.5
-- Decodes per picture in the picture costs.
PictureBench.DECODES = 3

-- Pictures.

-- "text editor 1280x326 PNG"; the name alone while its size is unknown.
function PictureBench.label(p)
    if not (p.w and p.h) then
        return p.name
    end
    return string.format("%s %dx%d %s", p.name, p.w, p.h, p.mime == "image/jpeg" and "JPEG" or "PNG")
end

local PNG_COLOUR = { [0] = "grey", [2] = "RGB", [3] = "palette", [4] = "grey with alpha", [6] = "RGBA" }

-- The colour type of PNG or JPEG bytes as the file stores it: "RGB",
-- "RGBA", "palette" (with " 16 bit" and so on when not 8 bits a sample),
-- "YCbCr 4:2:0" (the chroma sampling) or "grey" for a JPEG; nil when the
-- bytes say nothing.
function PictureBench.colour_type(data)
    if not data then
        return nil
    end
    if data:sub(1, 8) == "\137PNG\r\n\26\n" and data:sub(13, 16) == "IHDR" and #data >= 26 then
        local depth, ct = data:byte(25), data:byte(26)
        local name = PNG_COLOUR[ct]
        if not name then
            return nil
        end
        return depth == 8 and name or string.format("%s %d bit", name, depth)
    end
    if data:byte(1) ~= 0xFF or data:byte(2) ~= 0xD8 then
        return nil
    end
    local i = 3
    while i + 9 <= #data do
        if data:byte(i) ~= 0xFF then
            return nil
        end
        local marker = data:byte(i + 1)
        if marker == 0xFF then
            i = i + 1
        elseif marker == 0x01 or (marker >= 0xD0 and marker <= 0xD8) then
            i = i + 2
        else
            if marker >= 0xC0 and marker <= 0xCF and marker ~= 0xC4 and marker ~= 0xC8 and marker ~= 0xCC then
                local n = data:byte(i + 9)
                local progressive = (marker == 0xC2 or marker == 0xC6) and ", progressive" or ""
                if n == 1 then
                    return "grey" .. progressive
                elseif n == 4 then
                    return "CMYK" .. progressive
                elseif n ~= 3 or i + 11 > #data then
                    return nil
                end
                local f = data:byte(i + 11)
                local h, v = floor(f / 16), f % 16
                local sampling = (h == 2 and v == 2) and "4:2:0" or (h == 2 and v == 1) and "4:2:2"
                    or (h == 1 and v == 1) and "4:4:4" or string.format("%dx%d", h, v)
                return "YCbCr " .. sampling .. progressive
            end
            i = i + 2 + data:byte(i + 2) * 256 + data:byte(i + 3)
        end
    end
    return nil
end

-- The kinds of picture the runs use: the others are only timed in the
-- Pictures part.
function PictureBench.run_kinds()
    local kinds = {}
    for _, n in ipairs(PictureBench.COUNTS) do
        if n > 0 then
            kinds.text = true
        end
    end
    for _, kind in ipairs(PictureBench.MIXED) do
        kinds[kind] = true
    end
    if PictureBench.MAC_RUN > 0 then
        kinds.mac = true
    end
    return kinds
end

-- Layout.

-- The raw touch position of a screen point on a screen of w by h: the
-- inverse of the rotation the canvas applies to touch positions
-- (Geometry.rotate_touch) in touch rotation `mode`.
function PictureBench.touch_point(sx, sy, mode, w, h)
    if mode == 1 then
        return sy, w - sx
    elseif mode == 2 then
        return w - sx, h - sy
    elseif mode == 3 then
        return h - sy, sx
    end
    return sx, sy
end

-- The size a picture of w by h pixels gets on a screen of sw by sh: its
-- own, or smaller to fit FIT of the screen both ways.
function PictureBench.fit_size(w, h, sw, sh)
    local f = min(1, PictureBench.FIT * sw / w, PictureBench.FIT * sh / h)
    return floor(w * f + 0.5), floor(h * f + 0.5)
end

-- Canvas boxes (at zoom 1 from the origin) for pictures of the given
-- sizes, { { w, h }, ... }: the first half, rounded up, stacked on the
-- first screen below TOP, smaller when they would not fit; the rest
-- stacked just below the first screen at their own size, so a pan down
-- brings them into view. Returns a list of { box = { x1, y1, x2, y2 },
-- on_screen = bool }.
function PictureBench.layout(sizes, sw, sh)
    local out = {}
    local n = #sizes
    local first = math.ceil(n / 2)
    local gap, top = PictureBench.GAP, PictureBench.TOP
    local fitted = {}
    local stack = 0
    for i = 1, n do
        local w, h = PictureBench.fit_size(sizes[i][1], sizes[i][2], sw, sh)
        fitted[i] = { w, h }
        if i <= first then
            stack = stack + h + (i > 1 and gap or 0)
        end
    end
    local room = sh - top - gap
    local shrink = stack > room and room / stack or 1
    local y = top
    for i = 1, first do
        local w, h = floor(fitted[i][1] * shrink), floor(fitted[i][2] * shrink)
        local x = floor((sw - w) / 2)
        out[i] = { box = { x, y, x + w, y + h }, on_screen = true }
        y = y + h + floor(gap * shrink)
    end
    y = sh + gap
    for i = first + 1, n do
        local w, h = fitted[i][1], fitted[i][2]
        local x = floor((sw - w) / 2)
        out[i] = { box = { x, y, x + w, y + h }, on_screen = false }
        y = y + h + gap
    end
    return out
end

-- The pictures a run moves and resizes, by index: the largest on the first
-- screen first when it has more pixels than the first picture (the Mac
-- screen capture of the mixed run), then the first picture.
function PictureBench.move_targets(pictures, layout)
    local first = pictures[1]
    if not first then
        return {}
    end
    local big, most = nil, first.w * first.h
    for k, p in ipairs(pictures) do
        if layout[k] and layout[k].on_screen and p.w * p.h > most then
            big, most = k, p.w * p.h
        end
    end
    return big and { big, 1 } or { 1 }
end

-- The runs: lists of pictures by kind. `pics` maps a kind to its picture.
-- A run whose pictures are missing carries `missing`.
function PictureBench.runs(pics)
    local runs = {}
    local function add(label, list, missing)
        runs[#runs + 1] = { label = label, pictures = list, missing = missing }
    end
    for _, n in ipairs(PictureBench.COUNTS) do
        local list = {}
        for i = 1, n do
            list[i] = pics.text
        end
        local label = n == 0 and "no pictures (baseline)" or string.format("%d text screenshot%s", n, n == 1 and "" or "s")
        add(label, list, n > 0 and not pics.text and "the text editor screenshot could not be read" or nil)
    end
    local mixed = {}
    for _, kind in ipairs(PictureBench.MIXED) do
        if pics[kind] then
            mixed[#mixed + 1] = pics[kind]
        end
    end
    if #PictureBench.MIXED > 0 then
        add(string.format("mixed kinds, %d pictures", #mixed), mixed,
            #mixed == 0 and "no built-in picture could be read" or nil)
    end
    local n = PictureBench.MAC_RUN
    if n > 0 then
        local macs = {}
        for i = 1, pics.mac and n or 0 do
            macs[i] = pics.mac
        end
        add(string.format("%d Mac screen captures", n), macs,
            not pics.mac and "the Mac screen capture could not be read" or nil)
    end
    return runs
end

-- Analysis.

local function ms(us)
    return us / 1000
end

-- Summary of the frames of a gesture. Each frame is { start, sent, send,
-- copy, copied } in microseconds (perf.lua; send, copy and copied may be
-- false) plus the counts the session added: boxed (true when the frame
-- showed a picture as the box that stands in for it in the frames of a
-- pan: drawn in that frame or moved with the page from the frame before),
-- boxes (pictures drawn as that box), outlines (pictures
-- drawn as an outline), draws (pictures the frame's renders went through:
-- painted from a copy, as a box or as an outline, or found just outside
-- the rect rendered), estimate (the pacer's frame time in seconds when it
-- was sent), stretched (pictures stretched from a copy at another size),
-- stretch_ms, stretch_off (stretching had stopped for the rest of the
-- gesture) and stretch_budget (seconds). Returns lists in ms (render,
-- copy, wait, send, work, interval, stretch) and counts: n, box_frames,
-- boxes, outline_frames, outlines, draws (a list), late, fps, estimate,
-- stretch_frames, stretches, fallback_at (the first frame painted after
-- stretching stopped, or nil) and budget.
function PictureBench.frame_summary(frames)
    local out = { n = #frames, render = {}, copy = {}, wait = {}, send = {}, work = {}, interval = {},
        draws = {}, box_frames = 0, boxes = 0, outline_frames = 0, outlines = 0, late = 0, stretch = {},
        stretch_frames = 0, stretches = 0 }
    local sum = 0
    for i, f in ipairs(frames) do
        local start, sent, send, copy, copied = f[1], f[2], f[3], f[4], f[5]
        local work
        if copy and copied and send then
            out.render[#out.render + 1] = ms(copy - start)
            out.copy[#out.copy + 1] = ms(copied - copy)
            out.wait[#out.wait + 1] = ms(send - copied)
            out.send[#out.send + 1] = ms(sent - send)
            work = ms(copied - start) + ms(sent - send)
        else
            work = ms(sent - start)
        end
        out.work[#out.work + 1] = work
        if f.estimate and work > f.estimate * 1000 then
            out.late = out.late + 1
        end
        if f.boxed or (f.boxed == nil and (f.boxes or 0) > 0) then
            out.box_frames = out.box_frames + 1
        end
        out.boxes = out.boxes + (f.boxes or 0)
        if (f.outlines or 0) > 0 then
            out.outline_frames = out.outline_frames + 1
            out.outlines = out.outlines + f.outlines
        end
        out.draws[#out.draws + 1] = f.draws or 0
        if (f.stretched or 0) > 0 then
            out.stretch_frames = out.stretch_frames + 1
            out.stretches = out.stretches + f.stretched
            out.stretch[#out.stretch + 1] = f.stretch_ms or 0
        end
        if f.stretch_off and not out.fallback_at then
            out.fallback_at = i
        end
        out.budget = f.stretch_budget or out.budget
        if i > 1 then
            local g = ms(sent - frames[i - 1][2])
            out.interval[#out.interval + 1] = g
            sum = sum + g
        end
        out.estimate = f.estimate or out.estimate
    end
    if sum > 0 then
        out.fps = 1000 * #out.interval / sum
    end
    return out
end

-- Report.

local function mb(bytes)
    return bytes and string.format("%.1f MB", bytes / 1048576) or "n/a"
end

local function kb(bytes)
    return bytes and string.format("%.0f KB", bytes / 1024) or "n/a"
end

local function plural(n, word, words)
    return string.format("%d %s", n, n == 1 and word or (words or word .. "s"))
end

local guarded = SpeedTest.guarded

-- "decode 1 picture 40 ms, load 2 stored copies 9 ms, scale 2 copies 30
-- ms (1 enlarged by nearest neighbour, 2 ms)", or "no decode, no scale".
local function codec_text(r)
    local parts = {}
    if (r.decodes or 0) > 0 then
        parts[#parts + 1] = string.format("decode %s %s ms", plural(r.decodes, "picture"), num(r.decode))
    else
        parts[#parts + 1] = "no decode"
    end
    if (r.loads or 0) > 0 then
        parts[#parts + 1] = string.format("load %s %s ms", plural(r.loads, "stored copy", "stored copies"), num(r.load))
    end
    if (r.scales or 0) > 0 then
        parts[#parts + 1] = string.format("scale %s %s ms%s", plural(r.scales, "copy", "copies"), num(r.scale),
            (r.ups or 0) > 0 and string.format(" (%d enlarged by nearest neighbour, %s ms)", r.ups, num(r.up)) or "")
    else
        parts[#parts + 1] = "no scale"
    end
    return table.concat(parts, ", ")
end
PictureBench.codec_text = codec_text

-- "first full screen update after 120 ms; last update (clean) after 130
-- ms; panel done after 700 ms"
local function shown_text(r)
    local parts = {}
    parts[#parts + 1] = r.shown and ("first full screen update after " .. num(r.shown) .. " ms")
        or "no full screen update"
    if r.last then
        parts[#parts + 1] = string.format("last update (%s) after %s ms", tostring(r.last_kind or "?"), num(r.last))
    end
    parts[#parts + 1] = r.panel and ("panel done after " .. num(r.panel) .. " ms") or "panel done: n/a"
    return table.concat(parts, "; ")
end
PictureBench.shown_text = shown_text

local function lift_line(report, what, r)
    local evicted = ""
    if (r.evicted_decoded or 0) + (r.evicted_copies or 0) > 0 then
        evicted = string.format("; cache evictions: %d decoded, %d copies", r.evicted_decoded or 0,
            r.evicted_copies or 0)
    end
    report:add(string.format("%s: %s ms (%s%s); %s", what, num(r.redraw), codec_text(r), evicted, shown_text(r)))
end

-- The lines of one gesture: frames and what the lift brought.
function PictureBench.report_gesture(report, what, g)
    local f = PictureBench.frame_summary(g.frames or {})
    report:add(string.format("%s: %s in %s s%s, %s", what, plural(f.n, "frame"),
        num(g.seconds), f.fps and string.format(" (%s per s)", num(f.fps)) or "", plural(g.moves or 0, "finger move")))
    if g.first_frame then
        report:add(string.format("  first frame sent %s ms after the fingers started", num(g.first_frame)))
    end
    if #f.render > 0 then
        report:stats("  render per frame", f.render, "ms", "shift and draw the uncovered strips, or a full render")
        report:stats("  copy to the framebuffer", f.copy, "ms")
        report:stats("  wait for the panel before the send", f.wait, "ms")
        report:stats("  send call", f.send, "ms")
    end
    report:stats("  frame work", f.work, "ms", "render, copy and send call, without the wait")
    report:stats("  time between frames", f.interval, "ms")
    local draws = Stats.summary(f.draws)
    report:add(string.format("  frames showing boxes instead of pictures: %d of %d (%s drawn, the others moved with the page); with outlines: %d of %d (%s drawn); pictures drawn per frame (as pictures, boxes or outlines): %s",
        f.box_frames, f.n, plural(f.boxes, "box", "boxes"), f.outline_frames, f.n, plural(f.outlines, "outline"),
        draws and string.format("median %s, max %s", num(draws.median), num(draws.max)) or "none"))
    report:add(string.format("  late frames (work longer than the pacer's frame time): %d of %d; pacer frame time %s ms",
        f.late, f.n, num(f.estimate and f.estimate * 1000)))
    report:add(string.format("  frames with pictures stretched from a copy at another size: %d of %d (%s); fallback to outlines: %s",
        f.stretch_frames, f.n, plural(f.stretches, "stretch", "stretches"),
        f.fallback_at and string.format("yes, at frame %d of %d (budget %s ms a frame)", f.fallback_at, f.n,
            num(f.budget and f.budget * 1000)) or "no"))
    if #f.stretch > 0 then
        report:stats("  stretch per frame", f.stretch, "ms", string.format("budget %s ms a frame",
            num(f.budget and f.budget * 1000)))
    end
    local d = g.during or {}
    report:add(string.format("  during the gesture: %s; cache evictions: %d decoded, %d copies",
        codec_text(d), d.evicted_decoded or 0, d.evicted_copies or 0))
    lift_line(report, "  lift to the final screen: redraw", g.lift or {})
    return f
end

local function sorted_keys(t)
    local names = {}
    for k in pairs(t or {}) do
        names[#names + 1] = k
    end
    table.sort(names)
    return names
end

-- "du 20, pen 5"
local function kinds_text(kinds)
    local names = sorted_keys(kinds)
    for i, k in ipairs(names) do
        names[i] = string.format("%s %d", k, kinds[k])
    end
    return table.concat(names, ", ")
end

-- At most this many lengths of blocked waits per kind in the report.
local BLOCKED_SHOWN = 8

-- The canvas's estimates of the update times at the pen down and at the
-- lift, for du and frame_du (the kinds a selection drag can be paced by)
-- and the kinds sent or waited for during the drag, and its waits for the
-- panel during the drag.
local function report_waits(report, what, p)
    local e = p.estimates
    if e and e.down then
        local kinds = { du = true, frame_du = true }
        for k in pairs(p.updates and p.updates.kinds or {}) do
            kinds[k] = true
        end
        for k in pairs(p.waits or {}) do
            kinds[k] = true
        end
        local names = {}
        for _, k in ipairs(sorted_keys(kinds)) do
            if e.down[k] then
                names[#names + 1] = k
            end
        end
        local function text(est)
            local parts = {}
            for i, k in ipairs(names) do
                parts[i] = string.format("%s %s", k, num(est[k] and est[k] * 1000))
            end
            return table.concat(parts, ", ")
        end
        report:add(string.format("%s: estimated update times (ms) at the pen down: %s; at the lift: %s", what,
            text(e.down), e.lift and text(e.lift) or "n/a"))
    end
    if not p.waits then
        report:add(what .. ": waits for the panel during the drag: n/a, the canvas cannot ask the display driver")
        return
    end
    local parts = {}
    for _, k in ipairs(sorted_keys(p.waits)) do
        local w = p.waits[k]
        local blocked = w.blocked or {}
        local part = string.format("%s %d, %s", k, w.n, #blocked == 0 and "none blocked"
            or string.format("%d blocked", #blocked))
        if #blocked > 0 then
            local lengths = {}
            for i = 1, min(#blocked, BLOCKED_SHOWN) do
                lengths[i] = num(blocked[i])
            end
            part = part .. ": " .. table.concat(lengths, ", ") .. " ms"
                .. (#blocked > BLOCKED_SHOWN and string.format(" and %d more", #blocked - BLOCKED_SHOWN) or "")
        end
        parts[#parts + 1] = part
    end
    report:add(string.format("%s: waits for the panel during the drag: %s%s", what,
        #parts > 0 and table.concat(parts, "; ") or "none",
        p.broken and ("; the canvas stopped asking the driver: " .. tostring(p.broken)) or ""))
end

local function report_previews(report, what, p)
    report:stats(what .. ": preview per pen move", p.previews or {}, "ms", "render and copy of the dragged area")
    local u = p.updates
    if u then
        local rate = u.seconds and u.seconds > 0 and string.format(" (%s per s)", num(u.n / u.seconds)) or ""
        report:add(string.format("%s: %s during the drag of %s s%s%s", what, plural(u.n, "display update"),
            num(u.seconds), rate, u.n > 0 and (": " .. kinds_text(u.kinds)) or ""))
        report:stats(what .. ": time between display updates", u.interval or {}, "ms", "what the eye sees")
    end
    report_waits(report, what, p)
    report:add(string.format("%s: during the drag %s; %s drawn in the previews", what, codec_text(p),
        plural(p.boxes or 0, "picture box", "picture boxes")))
    lift_line(report, what .. ": pen lift to the final screen: drop", p.lift or {})
end

-- Medians for the summary: ms per preview and between display updates.
local function drag_medians(p)
    local s = Stats.summary(p and p.previews or {})
    local g = Stats.summary(p and p.updates and p.updates.interval or {})
    return s and num(s.median) or "n/a", g and num(g.median) or "n/a"
end

-- Memory line of a run.
local function report_memory(report, base, sys_mem, m)
    local parts = {}
    if sys_mem and sys_mem.rss_kb then
        parts[#parts + 1] = string.format("VmRSS %.0f MB (%+.0f MB since the start)", sys_mem.rss_kb / 1024,
            (sys_mem.rss_kb - (base and base.rss_kb or sys_mem.rss_kb)) / 1024)
    end
    if sys_mem and sys_mem.heap_kb then
        parts[#parts + 1] = string.format("Lua heap %.1f MB", sys_mem.heap_kb / 1024)
    end
    report:add("memory: " .. (#parts > 0 and table.concat(parts, ", ") or "n/a"))
    if m then
        report:add(string.format("  decoded pictures %s of %s (%d), scaled copies %s of %s (%d)",
            mb(m.decoded_bytes), mb(m.decoded_budget), m.decoded_n or 0, mb(m.copy_bytes), mb(m.copy_budget), m.copy_n or 0))
        report:add(string.format("  peak decoded %s, peak copies %s; evictions %d decoded, %d copies",
            mb(m.peak_decoded), mb(m.peak_copies), m.evicted_decoded or 0, m.evicted_copies or 0))
    end
end

-- Parts.

local function part_facts(sys, report)
    report:heading("Device and settings")
    for _, f in ipairs(sys.facts()) do
        report:fact(f[1], f[2])
    end
end

-- Reads the built-in pictures and times them outside any note. Returns
-- the pictures by kind.
local function part_pictures(sys, report, ui, ctx)
    report:heading("Pictures")
    report:note("The plugin's own pictures (its benchmark-pictures folder), the same files on every tablet")
    report:note("and in the simulator. Reading a file is timed apart and is not part of any number below.")
    local read = sys.pictures(ui.say)
    for _, line in ipairs(read.notes or {}) do
        report:note(line)
    end
    local pics = {}
    local used = PictureBench.run_kinds()
    local sw, sh = ctx.sw, ctx.sh
    for _, p in ipairs(read.list or {}) do
        p.label = PictureBench.label(p)
        if p.error then
            report:skip(string.format("%s (%s)", p.label, tostring(p.file)), tostring(p.error))
        else
            p.costs_only = not used[p.kind]
            report:add(string.format("%s: %s, %s; read in %s ms%s", p.label, kb(#p.bytes),
                PictureBench.colour_type(p.bytes) or "colour type n/a", num(p.read_ms),
                p.costs_only and "; timed here only, in no run" or ""))
            if not p.costs_only then
                pics[p.kind] = p
            end
            local bw, bh = PictureBench.fit_size(p.w, p.h, sw, sh)
            ui.say("Timing " .. p.label)
            guarded(report, p.label .. " costs", function()
                local c = sys.costs(p, {
                    { bw, bh, "at its size in a note" },
                    { floor(bw / 2), floor(bh / 2), "zoom 0.5" },
                    { bw * 2, bh * 2, "zoom 2" },
                })
                report:stats("  decode", c.decode, "ms", string.format("into %s, %s", tostring(c.decoded_type),
                    mb(c.decoded_bytes)))
                local st = c.stored
                if st then
                    report:add(string.format("  stored copy %dx%d: made in %s ms (scale %s, write %s), %s on disk",
                        st.w, st.h, num(st.scale + st.write), num(st.scale), num(st.write), kb(st.bytes)))
                    report:stats("  stored copy load", st.load, "ms", string.format("into %s, %s, instead of the decode",
                        tostring(st.type), mb(st.decoded_bytes)))
                else
                    report:add("  stored copy: none, the picture fits the screen")
                end
                for _, cp in ipairs(c.copies) do
                    report:add(string.format("  scaled copy %s, %dx%d: %s ms, %s%s%s", cp.label, cp.w, cp.h, num(cp.ms),
                        mb(cp.bytes), cp.part and ", the part on screen" or "",
                        cp.enlarged and ", enlarged by nearest neighbour" or (st and ", from the stored copy" or "")))
                end
            end)
            if p.costs_only then
                p.bytes = nil
            end
        end
        ctx.peak_rss = max(ctx.peak_rss or 0, (sys.memory() or {}).rss_kb or 0)
    end
    return pics
end

-- One run: add, open, pan, zoom, move and memory on one throwaway note.
-- Returns a summary row.
local function part_run(sys, report, ui, ctx, run, index, count)
    local row = { label = run.label, n = #run.pictures }
    report:heading(string.format("Run %d of %d: %s", index, count, run.label))
    if run.missing then
        report:skip(run.label, run.missing)
        return row
    end
    local sw, sh = ctx.sw, ctx.sh
    local sizes = {}
    for i, p in ipairs(run.pictures) do
        sizes[i] = { p.w, p.h }
    end
    local layout = PictureBench.layout(sizes, sw, sh)
    local shown = 0
    for _, l in ipairs(layout) do
        shown = shown + (l.on_screen and 1 or 0)
    end
    if #layout > 0 then
        report:note(string.format("%d on the first screen, %d just below it", shown, #layout - shown))
    end
    local ink = PictureBench.INK
    local elements = SpeedTest.synthetic_elements{ w = sw, h = sh, strokes = ink.strokes, points = ink.points,
        shapes = ink.shapes, seed = ink.seed }
    report:note(string.format("ink: %d pen strokes of %d points and %d shapes over three screens", ink.strokes,
        ink.points, ink.shapes))
    local session, err = sys.new_note(elements)
    if not session then
        report:skip("new note", err)
        return row
    end
    local id = session.id
    local open = session
    local function close()
        if open then
            local s = open
            open = nil
            s:close()
        end
    end
    local ok, failure = pcall(function()
        -- 1. Add.
        local ids, adds, makes, disk, longest = {}, {}, {}, {}, {}
        for k, p in ipairs(run.pictures) do
            ui.say(string.format("%s: adding picture %d", run.label, k))
            local where = layout[k].on_screen and "on screen" or "below the screen"
            guarded(report, string.format("add %d", k), function()
                local r = session:add(p, layout[k].box)
                ids[k] = r.el_id
                if layout[k].on_screen then
                    adds[#adds + 1] = r.ms
                end
                report:add(string.format("add %d (%s, %s): %s ms = write %s + %s + paint %s; %s", k, p.label, where,
                    num(r.ms), num(r.write), codec_text(r), num(r.paint), shown_text(r)))
                local cp = r.copy
                if cp then
                    report:add(string.format(
                        "  stored copy %dx%d made after it: %s ms in %s, the longest %s ms (%s, scale %s, write %s), %s on disk",
                        cp.w, cp.h, num(cp.ms), plural(cp.steps or 1, "step"), num(cp.longest or cp.ms),
                        (cp.decode or 0) > 0 and ("decode " .. num(cp.decode)) or "from the decoded picture",
                        num(cp.scale), num(cp.write), kb(cp.bytes)))
                    makes[#makes + 1], disk[#disk + 1] = cp.ms, (cp.bytes or 0) / 1024
                    longest[#longest + 1] = cp.longest or cp.ms
                end
            end)
        end
        row.add = Stats.summary(adds)
        row.copies = #makes
        row.make, row.disk, row.step = Stats.summary(makes), Stats.summary(disk), Stats.summary(longest)
        close()
        if ui.cancelled() then
            return
        end
        ui.progress(string.format("%s: the note opens again.", run.label), PictureBench.PROGRESS)
        if ui.cancelled() then
            return
        end
        ui.close_status()
        -- 2. Open.
        local times
        session, times = sys.open_note(id)
        if not session then
            report:skip("open", times)
            return
        end
        open = session
        report:add(string.format("open: the first full screen refresh returned after %s ms (on the tablet KOReader's refresh call waits until the panel finished it): load %s, canvas set up with the first render %s (%s), painted by KOReader after %s; %s",
            num(times.shown or times.painted), num(times.load), num(times.init), codec_text(times), num(times.painted),
            shown_text(times)))
        row.open = times.shown or times.painted
        row.open_done = times.panel
        -- 3. Pan.
        local dy = floor(PictureBench.PAN_SCREENS * sh)
        guarded(report, "pan down", function()
            local g = session:pan(-dy, PictureBench.PAN_SECONDS)
            local f = PictureBench.report_gesture(report, string.format("pan down %g screens%s",
                PictureBench.PAN_SCREENS, #layout > shown and ", bringing in the pictures below" or ""), g)
            row.pan = Stats.summary(f.work)
            row.pan_boxes = string.format("%d/%d", f.box_frames, f.n)
            row.pan_gap = Stats.summary(f.interval)
            row.pan_lift = g.lift and (g.lift.last or g.lift.shown)
            row.pan_done = g.lift and g.lift.panel
        end)
        guarded(report, "ink then pan", function()
            local g, why = session:ink_pair(-floor(PictureBench.INK_PAN_SCREENS * sh), PictureBench.INK_PAN_SECONDS)
            if not g then
                report:skip("black ink away from the pictures, then a pan", why)
                return
            end
            report:add(string.format("black ink away from the pictures and from coloured ink, then a pan %g screens down as soon as its clean refresh went out: %s",
                PictureBench.INK_PAN_SCREENS, g.clean and string.format(
                    "the clean refresh (%s) went out %s ms after the pen lift, the touch came %s ms after it",
                    tostring(g.clean.kind), num(g.clean.at), num(g.after and g.after.ago)) or
                    string.format("no clean refresh came; the touch %s ms after the pen lift", num(g.gap))))
            PictureBench.report_gesture(report, "pan right after the ink", g)
            row.ink_kind = g.clean and g.clean.kind
            row.ink_b2b = g.first_frame
        end)
        guarded(report, "pan up", function()
            local g = session:pan(dy, PictureBench.PAN_SECONDS)
            PictureBench.report_gesture(report, "pan back up to the start", g)
        end)
        guarded(report, "back to back", function()
            local g = session:pan_pair(-dy, PictureBench.PAN_SECONDS)
            report:add(string.format("back to back: pan down %g screens again, then back up as soon as the screen after it went out: %s",
                PictureBench.PAN_SCREENS, g.after and string.format("the second touch %s ms after the lift, %s ms after that update (%s)",
                    num(g.gap), num(g.after.ago), tostring(g.after.kind))
                    or string.format("no full screen update came; the second touch %s ms after the lift", num(g.gap))))
            PictureBench.report_gesture(report, "pan back up right after", g)
            row.b2b = g.first_frame
        end)
        -- 4. Zoom.
        guarded(report, "pinch zoom in", function()
            local g = session:pinch(2, PictureBench.PINCH_SECONDS)
            local f = PictureBench.report_gesture(report, "pinch zoom in to 2x", g)
            row.pinch = string.format("%d/%d", f.stretch_frames, f.n)
            row.zoom = g.lift and (g.lift.last or g.lift.shown)
            row.zoom_done = g.lift and g.lift.panel
            row.z_in = g.lift and g.lift.scale
        end)
        guarded(report, "zoomed pan down", function()
            local g = session:pan(-dy, PictureBench.PAN_SECONDS)
            PictureBench.report_gesture(report, string.format("pan down %g screens at 2x", PictureBench.PAN_SCREENS), g)
            local f = PictureBench.frame_summary(g.frames or {})
            row.zpan = string.format("%d/%d", f.box_frames, f.n)
        end)
        guarded(report, "zoomed pan up", function()
            local g = session:pan(dy, PictureBench.PAN_SECONDS)
            PictureBench.report_gesture(report, "pan back up at 2x", g)
        end)
        guarded(report, "pinch zoom out", function()
            local g = session:pinch(0.5, PictureBench.PINCH_SECONDS)
            PictureBench.report_gesture(report, "pinch zoom out to 1x", g)
            row.z_out = g.lift and g.lift.scale
        end)
        for _, b in ipairs({ { "zoom_in", "zoom button in (1.25x)", "b_in" },
                { "zoom_out", "zoom button out (back to 1x)", "b_out" } }) do
            guarded(report, b[2], function()
                local r = session:zoom_button(b[1])
                lift_line(report, b[2] .. ": redraw", r)
                row[b[3]] = r.scale
            end)
        end
        -- 5. Move.
        if #run.pictures == 0 then
            guarded(report, "move ink", function()
                local m = session:move_ink()
                if not m.selected then
                    report:skip("move ink", "the lasso took nothing")
                    return
                end
                report:add(string.format("move ink: lasso around a few lines of ink, no picture, %s, %s selected",
                    plural(m.lasso and m.lasso.samples or 0, "pen sample"), plural(m.selected_n or 0, "element")))
                lift_line(report, "move ink: lasso: pen lift to the selection shown", m.lasso and m.lasso.lift or {})
                report_previews(report, "move ink", m.move or {})
                row.move, row.move_gap = drag_medians(m.move)
            end)
        end
        for _, k in ipairs(PictureBench.move_targets(run.pictures, layout)) do
            if ids[k] then
                guarded(report, "move a picture", function()
                    local m = session:move(ids[k], layout[k].box)
                    if not m.selected then
                        report:skip("move a picture", "this build cannot select pictures")
                        report:add(string.format("  the lasso around it selected %s and not the picture",
                            plural(m.others or 0, "other element")))
                        row.move = row.move or "skipped"
                        return
                    end
                    report:add(string.format("move a picture: lasso around %s, %s, %s selected", run.pictures[k].label,
                        plural(m.lasso and m.lasso.samples or 0, "pen sample"),
                        plural(m.selected_n or 1, "element")))
                    lift_line(report, "lasso: pen lift to the selection shown", m.lasso and m.lasso.lift or {})
                    report_previews(report, "move", m.move or {})
                    if m.resize then
                        report_previews(report, "resize by a corner", m.resize)
                    else
                        report:skip("resize by a corner", "no corner handle")
                    end
                    if not row.move then
                        row.move, row.move_gap = drag_medians(m.move)
                        if m.resize then
                            row.resize, row.resize_gap = drag_medians(m.resize)
                        end
                    end
                end)
            else
                report:skip("move a picture", string.format("picture %d was not added", k))
            end
        end
        -- 6. Memory.
        local m = session:memory()
        local mem = sys.memory()
        report_memory(report, ctx.mem0, mem, m)
        row.rss = mem and mem.rss_kb
        row.evicted = m.evicted_decoded
        ctx.peak_rss = max(ctx.peak_rss or 0, mem and mem.rss_kb or 0)
        ctx.peak_decoded = max(ctx.peak_decoded or 0, m.peak_decoded or 0)
        ctx.peak_copies = max(ctx.peak_copies or 0, m.peak_copies or 0)
    end)
    local cok, cerr = pcall(close)
    local dok, derr = pcall(sys.delete_note, id)
    if not ok then
        error(failure, 0)
    end
    if not cok then
        error("closing the note: " .. tostring(cerr), 0)
    end
    if not dok then
        error("deleting the note: " .. tostring(derr), 0)
    end
    return row
end

local function summary_value(s)
    if type(s) == "table" then
        return num(s.median)
    end
    if type(s) == "number" then
        return num(s)
    end
    return s or "-"
end

local function part_summary(report, rows, ctx, sys)
    report:heading("Summary")
    report:note("add: median ms per picture added on screen; open: ms from opening until the first full")
    report:note("screen refresh call returned, which on the tablet waits until the panel finished it, so")
    report:note("open and o.done are about the same there; pan: median frame work ms of the pan down;")
    report:note("p.gap: median ms between its frames; boxes: its frames showing boxes in place of the")
    report:note("pictures, of all its frames (since version 5 the frames of a pan show a black and white")
    report:note("box where each picture goes; up to version 4 this column counted outlines, which a pan")
    report:note("no longer draws); lift: ms from lifting the finger after the pan down to the last update")
    report:note("sent; zoom: the same after the pinch zoom in, whose frames still show the pictures;")
    report:note("o.done, l.done, z.done: ms until the panel had finished, n/a where the test cannot ask")
    report:note("the display driver.")
    report:add(string.format("%-24s %3s %7s %7s %7s %7s %7s %7s %7s %7s %7s %7s", "run", "N", "add", "open",
        "o.done", "pan", "p.gap", "boxes", "lift", "l.done", "zoom", "z.done"))
    for _, r in ipairs(rows) do
        report:add(string.format("%-24s %3d %7s %7s %7s %7s %7s %7s %7s %7s %7s %7s", r.label:sub(1, 24), r.n or 0,
            summary_value(r.add), summary_value(r.open), summary_value(r.open_done or r.open and "n/a"),
            summary_value(r.pan), summary_value(r.pan_gap), r.pan_boxes or "-", summary_value(r.pan_lift),
            summary_value(r.pan_done or r.pan_lift and "n/a"), summary_value(r.zoom),
            summary_value(r.zoom_done or r.zoom and "n/a")))
    end
    report:add("")
    report:note("b2b: ms to the first frame of a pan started while the screen after the last pan still runs;")
    report:note("ink: the clean refresh after black ink away from the pictures; i.b2b: ms to the first frame of")
    report:note("a pan started as soon as it went out; pinch: frames with pictures stretched of all frames")
    report:note("of the pinch zoom in; z.pan: frames showing boxes of all frames of the pan down at 2x, where")
    report:note("up to version 4 the pictures were stretched; move, resize: median ms per preview of the")
    report:note("largest picture moved, which the previews show as a box (of the ink in the run without")
    report:note("pictures); m.gap, r.gap: median ms between the display updates during the move and the")
    report:note("resize; evicted: decoded pictures freed to keep the cache within its budget; VmRSS: MB")
    report:note("after the run.")
    report:add(string.format("%-24s %3s %7s %11s %7s %6s %6s %8s %8s %6s %6s %8s %6s", "run", "N", "b2b", "ink",
        "i.b2b", "pinch", "z.pan", "move", "resize", "m.gap", "r.gap", "evicted", "VmRSS"))
    for _, r in ipairs(rows) do
        local skipped = r.move == "skipped"
        report:add(string.format("%-24s %3d %7s %11s %7s %6s %6s %8s %8s %6s %6s %8s %6s", r.label:sub(1, 24),
            r.n or 0, summary_value(r.b2b), r.ink_kind or "-", summary_value(r.ink_b2b), r.pinch or "-",
            r.zpan or "-", summary_value(r.move), summary_value(skipped and r.move or r.resize),
            summary_value(not skipped and r.move_gap or nil), summary_value(not skipped and r.resize_gap or nil),
            r.evicted and tostring(r.evicted) or "-", r.rss and string.format("%.0f", r.rss / 1024) or "-"))
    end
    report:add("")
    report:note("copies: stored copies made after the pictures were added (pictures larger than the screen);")
    report:note("make: median ms to make one (decode when needed, scale, write); step: median ms of the")
    report:note("longest step of one (the screen waits that long at most); disk: median KB of one;")
    report:note("z.in, z.out, b.in, b.out: ms spent making scaled copies when the pinch zoom in and out")
    report:note("ended and after the zoom buttons in and out (enlarged copies included).")
    report:add(string.format("%-24s %3s %7s %7s %7s %7s %7s %7s %7s %7s", "run", "N", "copies", "make", "step",
        "disk", "z.in", "z.out", "b.in", "b.out"))
    for _, r in ipairs(rows) do
        report:add(string.format("%-24s %3d %7s %7s %7s %7s %7s %7s %7s %7s", r.label:sub(1, 24), r.n or 0,
            r.copies and tostring(r.copies) or "-", summary_value(r.make), summary_value(r.step),
            summary_value(r.disk), summary_value(r.z_in), summary_value(r.z_out), summary_value(r.b_in),
            summary_value(r.b_out)))
    end
    local mem = sys.memory() or {}
    report:add(string.format("memory: VmRSS %s at the start, %s at the end, highest seen %s; VmHWM (the process's peak) %s at the start, %s at the end",
        ctx.mem0 and ctx.mem0.rss_kb and string.format("%.0f MB", ctx.mem0.rss_kb / 1024) or "n/a",
        mem.rss_kb and string.format("%.0f MB", mem.rss_kb / 1024) or "n/a",
        ctx.peak_rss and ctx.peak_rss > 0 and string.format("%.0f MB", ctx.peak_rss / 1024) or "n/a",
        ctx.mem0 and ctx.mem0.hwm_kb and string.format("%.0f MB", ctx.mem0.hwm_kb / 1024) or "n/a",
        mem.hwm_kb and string.format("%.0f MB", mem.hwm_kb / 1024) or "n/a"))
    report:add(string.format("picture caches: peak decoded %s, peak copies %s", mb(ctx.peak_decoded), mb(ctx.peak_copies)))
end

-- Runs the whole test. Call inside a coroutine (ui functions may yield).
-- Returns the report.
function PictureBench.run(sys, ui)
    local report = Report.new()
    report:add(string.format("kobo-draw picture speed test, version %d", PictureBench.VERSION))
    report:add("Times in ms unless marked. median / p95 (95th percentile) / max / min / n (count).")
    for _, line in ipairs(sys.header or {}) do
        report:add(line)
    end
    local ctx = {}
    ctx.sw, ctx.sh = sys.screen_size()
    guarded(report, "facts", part_facts, sys, report)
    ctx.mem0 = sys.memory()
    ui.say("Reading the pictures.")
    local ok, pics = guarded(report, "pictures", part_pictures, sys, report, ui, ctx)
    if not ok then
        pics = {}
    end
    local runs = PictureBench.runs(pics)
    local rows = {}
    for i, run in ipairs(runs) do
        if not ui.cancelled() then
            ui.progress(string.format("Run %d of %d: %s.", i, #runs, run.label), PictureBench.PROGRESS)
        end
        if ui.cancelled() then
            report:heading("Cancelled")
            report:add(string.format("cancelled by the owner before run %d of %d", i, #runs))
            break
        end
        ui.close_status()
        local rok, row = guarded(report, run.label, part_run, sys, report, ui, ctx, run, i, #runs)
        rows[#rows + 1] = rok and row or { label = run.label, n = #run.pictures }
    end
    guarded(report, "summary", part_summary, report, rows, ctx, sys)
    if sys.footer then
        guarded(report, "footer", function()
            local heading, lines = sys.footer()
            if heading then
                report:heading(heading)
                for _, line in ipairs(lines or {}) do
                    report:add(line)
                end
            end
        end)
    end
    report:heading("End")
    report:fact("parts skipped", report.skipped)
    return report
end

return PictureBench
