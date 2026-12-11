--[[
Smoke test of the picture speed test: runs it from the Draw menu over the
stand-ins of tests/smoke_env.lua, with a note open, pressing only what
lies on top of the screen, and checks that the report is complete, saved
and shown, that the throwaway notes and their pictures are gone, and that
the owner's note, settings and screen are as they were. Small stand-ins
for the built-in pictures (an eighth of their size, as the harness's
decoder only reads their headers) and few runs, since the harness runs
without the JIT; tests/test_picturebench.lua checks the real files. Run on
its own:

  luajit tests/smoke_picturetest.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_picturetest.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Images = require("kobodraw.images")
local PictureBench = require("kobodraw.picturebench")
local PictureBenchUI = require("kobodraw.picturebench_ui")
local SpeedTestUI = require("kobodraw.speedtest_ui")
local lfs = require("lfs")

-- Small: the harness runs without the JIT.
PictureBench.COUNTS = { 0, 1, 3 }
PictureBench.INK = { strokes = 30, points = 10, shapes = 5, seed = 7 }
PictureBench.PAN_SECONDS = 0.4
PictureBench.PINCH_SECONDS = 0.3
PictureBench.PROGRESS = 0.2
PictureBench.DECODES = 1
PictureBench.MAC_RUN = 4
PictureBenchUI.MOVE_SECONDS = 0.6
PictureBenchUI.RESIZE_SECONDS = 0.4

local plugin = KoboDraw:new{}
local shared = plugin.shared
local settings_snapshot = Env.settings_snapshot

local function exists(path)
    return lfs.attributes(path, "mode") ~= nil
end

local function u32(v)
    return string.char(math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256, math.floor(v / 256) % 256,
        v % 256)
end

-- A PNG the stand-in decoder takes: a signature and an IHDR with the size
-- and colour type.
local function fake_png(w, h, colour_type)
    return "\137PNG\r\n\26\n" .. u32(13) .. "IHDR" .. u32(w) .. u32(h) .. "\8" .. string.char(colour_type)
        .. "\0\0\0" .. "fakepixels"
end

local function u16(v)
    return string.char(math.floor(v / 256) % 256, v % 256)
end

-- A JPEG the stand-in decoder takes: a start of frame with the size and
-- 4:2:0 chroma.
local function fake_jpeg(w, h)
    return "\255\216" .. "\255\192" .. u16(17) .. "\8" .. u16(h) .. u16(w) .. "\3\1\34\0\2\17\1\3\17\1" .. "\255\217"
end

local function write(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

-- Runs the test from the menu as its owner would: only what lies on top
-- can be pressed. `start` false answers Cancel to the start question;
-- `cancel_at` presses Cancel on the window with that text. Returns the
-- text viewer it ends with, or nil when none came.
local function run_test(opts)
    opts = opts or {}
    Env.dismiss("textviewer")
    local from = #Env.widgets + 1
    plugin:picture_test()
    Env.tick()
    local asked = 0
    for _ = 1, 200000 do
        local viewer = Env.widgets_of("textviewer", from)
        if #viewer > 0 and Env.shown(viewer[#viewer]) then
            return viewer[#viewer], asked
        end
        local top = Env.top()
        if top and top.kind == "confirm" and top.ok_text == "Start" then
            asked = asked + 1
            if opts.start == false then
                top.cancel_callback()
                Env.UIManager:close(top)
                Env.advance(SpeedTestUI.START_PAUSE + 0.1)
                return nil, asked
            end
            T.eq(top.cancel_text, "Cancel")
            T.truthy(tostring(top.text):find("pictures that come with the plugin", 1, true), tostring(top.text))
            top.ok_callback()
            Env.UIManager:close(top)
            Env.advance(SpeedTestUI.START_PAUSE + 0.1)
        elseif top and top.kind == "buttons" and opts.cancel_at and tostring(top.title):find(opts.cancel_at, 1, true) then
            local b = top.buttons[1][1]
            T.eq(b.text, "Cancel")
            b.callback()
            opts.cancel_at = nil
            Env.advance(0.01)
        else
            Env.advance(0.01)
        end
    end
    error("the picture speed test did not end; on top: " .. tostring(Env.top() and Env.top().kind))
end

local work_dir = Env.data_dir .. "/kobodraw/picture-test"

-- The built-in pictures ship in the plugin folder; the test reads small
-- stand-ins with the same names instead.
T.eq(PictureBenchUI.pictures_dir(), Env.plugin_dir .. "/benchmark-pictures")
local stand_ins = Env.data_dir .. "/stand-in-pictures"
os.execute('mkdir -p "' .. stand_ins .. '"')
local SIZES = { ["text-editor.png"] = { 1280, 326, 2 }, ["code-editor.png"] = { 1280, 800, 2 },
    ["terminal.png"] = { 1280, 800, 2 }, ["docs-page.png"] = { 1440, 900, 2 }, ["mac-screen.png"] = { 2560, 1600, 2 },
    ["mac-screen-16in.png"] = { 3456, 2234, 2 }, ["window-shadow.png"] = { 1600, 1100, 6 },
    ["photo.jpg"] = { 1600, 1200 }, ["web-page.jpg"] = { 1440, 900 } }
for _, p in ipairs(PictureBench.PICTURES) do
    local s = SIZES[p.file]
    local w, h = math.floor(s[1] / 8), math.floor(s[2] / 8)
    write(stand_ins .. "/" .. p.file, s[3] and fake_png(w, h, s[3]) or fake_jpeg(w, h))
end
PictureBenchUI.pictures_dir = function() return stand_ins end

T.case("the picture speed test runs with a note open, reports, saves, cleans up and opens the note again", function()
    plugin:new_note()
    Env.tick()
    local c0 = Canvas.current()
    local note_id = c0.note.id
    Env.stroke({ 150, 300, 190, 320, 230, 340 })
    local before = settings_snapshot()
    local refreshes = #Env.Screen.refreshes
    local real_decode, real_copy, real_box = Images.decode, Images.make_copy, Images.box
    local real_after_paint = rawget(Env.Screen, "afterPaint")
    local viewer, asked = run_test()
    Env.check_errors()
    T.eq(asked, 1)
    local text = viewer.text
    T.truthy(text:find("Saved on the tablet: " .. Env.data_dir .. "/kobodraw/reports/pictures-", 1, true), text)
    T.truthy(text:find("Not sent to a Mac: no hub address is set.", 1, true))
    for _, line in ipairs({
        "kobo-draw picture speed test, version 5",
        "Device and settings", "picture caches: decoded pictures at most 64 MB, scaled copies at most 48 MB",
        "Pictures", "9 pictures in " .. stand_ins,
        "text editor 160x40 PNG: 0 KB, RGB; read in ", "code editor 160x100 PNG: 0 KB, RGB; read in ",
        "terminal 160x100 PNG: 0 KB, RGB; read in ", "docs page 180x112 PNG: 0 KB, RGB; read in ",
        "Mac screen 320x200 PNG: 0 KB, RGB; read in ", "Mac screen 16 inch 432x279 PNG: 0 KB, RGB; read in ",
        "; timed here only, in no run", "window with shadow 200x137 PNG: 0 KB, RGBA; read in ",
        "photo 200x150 JPEG: 0 KB, YCbCr 4:2:0; read in ", "web page 180x112 JPEG: 0 KB, YCbCr 4:2:0; read in ",
        "  decode: median ", "  scaled copy at its size in a note, ",
        "  stored copy: none, the picture fits the screen",
        "run                        N  copies    make    step    disk    z.in   z.out    b.in   b.out",
        "Run 1 of 5: no pictures (baseline)", "Run 2 of 5: 1 text screenshot", "Run 3 of 5: 3 text screenshots",
        "Run 4 of 5: mixed kinds, 8 pictures", "Run 5 of 5: 4 Mac screen captures",
        "add 3 (window with shadow 200x137 PNG, on screen): ",
        "add 4 (photo 200x150 JPEG, on screen): ",
        "add 8 (web page 180x112 JPEG, below the screen): ",
        "add 1 (text editor 160x40 PNG, on screen): ",
        "add 3 (text editor 160x40 PNG, below the screen): ",
        "open: the first full screen refresh returned after ",
        "pan down 1.5 screens, bringing in the pictures below: ",
        "pan back up to the start: ",
        "back to back: pan down 1.5 screens again, then back up as soon as the screen after it went out: the second touch ",
        "pan back up right after: ",
        "black ink away from the pictures and from coloured ink, then a pan 0.5 screens down as soon as its clean refresh went out: the clean refresh (clean) went out ",
        "pan right after the ink: ",
        "pinch zoom in to 2x: ", "pan down 1.5 screens at 2x: ", "pan back up at 2x: ", "pinch zoom out to 1x: ",
        "frames with pictures stretched from a copy at another size: 2 of 2 (2 stretches); fallback to outlines: no",
        "stretch per frame: median ",
        "zoom button in (1.25x): redraw", "zoom button out (back to 1x): redraw",
        "move ink: lasso around a few lines of ink, no picture, ", "move ink: lasso: pen lift to the selection shown: ",
        "move ink: preview per pen move: median ", "move ink: time between display updates: ",
        "move ink: estimated update times (ms) at the pen down: ", "move ink: waits for the panel during the drag: ",
        "move: estimated update times (ms) at the pen down: ", "resize by a corner: waits for the panel during the drag: ",
        "move a picture: lasso around text editor 160x40 PNG, ",
        "move a picture: lasso around Mac screen 320x200 PNG, ",
        "lasso: pen lift to the selection shown: ", "move: preview per pen move: median ",
        "move: during the drag ", "move: pen lift to the final screen: drop: ",
        "move: time between display updates: median ", "resize by a corner: time between display updates: ",
        "resize by a corner: preview per pen move: median ", "resize by a corner: pen lift to the final screen: drop: ",
        "frames showing boxes instead of pictures: ",
        "memory: ", "Summary", "End",
    }) do
        T.truthy(text:find(line, 1, true), "missing line " .. line .. "\n" .. text)
    end
    T.falsy(text:find("cannot select pictures", 1, true), text)
    -- The pans with pictures on the screen show boxes, the pinch zoom in
    -- does not, and the moved picture is a box in the previews.
    T.truthy(text:find("pan down 1.5 screens[^\n]*\n[^=]-frames showing boxes instead of pictures: [1-9]"), text)
    T.truthy(text:find("pinch zoom in to 2x:[^\n]*\n[^=]-frames showing boxes instead of pictures: 0 of"), text)
    T.truthy(text:find("move: during the drag [^\n]*; [1-9]%d* picture box[^\n]* drawn in the previews"), text)
    if os.getenv("SMOKE_VERBOSE") then print(text) end
    T.falsy(text:find("your picture", 1, true), text)
    T.truthy(text:find("parts skipped: 0\n", 1, true), "skipped parts\n" .. text)
    -- The saved file holds the report.
    local path = text:match("Saved on the tablet: (%S+)")
    local f = assert(io.open(path, "r"))
    local saved = f:read("*a")
    f:close()
    T.truthy(text:find(saved, 1, true))
    -- The throwaway notes and their pictures are gone, the owner's are
    -- not, and the painter is as it was.
    T.falsy(exists(work_dir), "the work folder is still there")
    T.truthy(exists(stand_ins .. "/mac-screen.png"), "a built-in picture was deleted")
    T.truthy(Images.decode == real_decode and Images.make_copy == real_copy and Images.box == real_box,
        "the painter is still wrapped")
    T.truthy(rawget(Env.Screen, "afterPaint") == real_after_paint, "Screen.afterPaint is still wrapped")
    local c = Canvas.current()
    T.truthy(c and c.note.id == note_id, "the note was not opened again")
    T.eq(#c.note.elements, 1)
    T.truthy(Env.top() == viewer, "the report is not on top of the note that was opened again")
    T.same(settings_snapshot(), before)
    T.truthy(#Env.Screen.refreshes > refreshes)
    T.eq(Env.UIManager.standby_held, 1)
    T.eq(#shared.store:list(), 1)
end)

T.case("the picture speed test can be cancelled between steps and cleans up", function()
    local viewer = run_test({ cancel_at = "Run 3 of" })
    Env.check_errors()
    local text = viewer.text
    T.truthy(text:find("cancelled by the owner before run 3 of 5", 1, true), text)
    T.truthy(text:find("Run 2 of 5: 1 text screenshot", 1, true))
    T.falsy(text:find("Run 3 of 5", 1, true))
    T.truthy(text:find("Summary", 1, true))
    T.falsy(exists(work_dir), "the work folder is still there")
end)

T.case("the picture speed test does nothing when it is not started", function()
    local reports = 0
    for _ in lfs.dir(Env.data_dir .. "/kobodraw/reports") do
        reports = reports + 1
    end
    local viewer, asked = run_test({ start = false })
    Env.check_errors()
    T.eq(asked, 1)
    T.falsy(viewer)
    local after = 0
    for _ in lfs.dir(Env.data_dir .. "/kobodraw/reports") do
        after = after + 1
    end
    T.eq(after, reports, "a report was saved")
    T.falsy(exists(work_dir))
    T.truthy(Canvas.current(), "the note was not opened again")
end)

T.report()
