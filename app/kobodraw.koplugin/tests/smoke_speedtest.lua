--[[
Smoke test of the speed test: runs it from the Draw menu over the
stand-ins of tests/smoke_env.lua, with a note open, answers its dialogs,
scribbles and drags in its input phases and checks that the report is
complete, saved, shown, and that the note opens again with the screen and
settings as they were. Run on its own:

  luajit tests/smoke_speedtest.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_speedtest.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local SpeedTestUI = require("kobodraw.speedtest_ui")

-- A small synthetic note: the harness runs without the JIT.
SpeedTestUI.SYNTHETIC = { strokes = 60, points = 20, shapes = 10 }

local plugin = KoboDraw:new{}
local shared = plugin.shared
local settings_snapshot = Env.settings_snapshot

-- A stand-in for the kernel side of the display driver: the command file
-- (only the log level matters) and the kernel log, a ring of at most
-- `cap` lines like the kernel's. With the log level at 2 every update
-- writes the lines hwtcon_fb.c and hwtcon_core.c write, in their format.
local function fake_kernel(cap)
    local k = { lines = {}, level = 0, seq = 0, cap = cap, cmds = {} }
    local function add(text)
        k.seq = k.seq + 1
        k.lines[#k.lines + 1] = string.format("[%12.6f] [HWTCON LOG 2]%s", Env.clock + k.seq * 1e-6, text)
        while #k.lines > k.cap do
            table.remove(k.lines, 1)
        end
    end
    -- One finished update; `chosen` adds a "driver update" line, as when
    -- the driver chooses the waveform again.
    function k.update(marker, rect, wfm, ms, chosen)
        if k.level < 2 then
            return
        end
        local start = math.floor(Env.clock * 1000) + k.seq
        local x, y, w, h = math.floor(rect.x or 0), math.floor(rect.y or 0), math.floor(rect.w or 0), math.floor(rect.h or 0)
        add(string.format("user update %d [%d %d %d %d] wfm=1(%s)->1(%s), partial,flags=0x0,dither=0x0", marker,
            y, x, w, h, wfm, wfm))
        add(string.format("SUBMIT:task:0x%x marker:%d wf_mode:1(%s)", marker, marker, wfm))
        add(string.format("[%d] update start marker=%d, start time=%d", marker, marker, start))
        if chosen then
            add(string.format("driver update %d [%d %d %d %d] wfm=1(%s)->2(%s), partial,flags=0x0,dither=0x0",
                marker, y, x, w, h, wfm, chosen))
        end
        add(string.format("[%d] update end marker=%d,", marker, marker))
        add(string.format("end time=%d, time taken=%d ms", start + ms, ms))
    end
    function k.write(text)
        k.cmds[#k.cmds + 1] = text
        local level = text:match("^log (%d+)$")
        if level then
            k.level = tonumber(level)
        end
        return true
    end
    function k.read()
        return #k.lines > 0 and (table.concat(k.lines, "\n") .. "\n") or nil
    end
    return k
end

-- The canvas's own refreshes write to the stand-in log too, so the input
-- phases have a driver log. Returns a function that puts them back.
local function log_refreshes(kernel)
    local saved = {}
    local wfm = { Fast = "du", A2 = "a2", UI = "gl16", Partial = "gl16", Full = "gc16", FlashUI = "gc16",
        FlashPartial = "gc16" }
    for kind, name in pairs(wfm) do
        local key = "refresh" .. kind
        local orig = Env.Screen[key]
        saved[key] = orig
        Env.Screen[key] = function(self, x, y, w, h)
            orig(self, x, y, w, h)
            kernel.update(self.marker, { x = x, y = y, w = w, h = h }, name, name == "a2" and 120 or 220)
        end
    end
    return function()
        for key, fn in pairs(saved) do
            Env.Screen[key] = fn
        end
    end
end

-- A stand-in for the Kobo's display driver, so that the display part runs
-- here too: every update is done at once and written to `kernel`'s log.
-- `sent` counts the updates.
local function fake_hw(kernel)
    local sw, sh = Env.Screen:getWidth(), Env.Screen:getHeight()
    local function mode(name, wfm, ms, question)
        return { name = name, waveform = 1, mode = 0, flags = 0, dither = 0, question = question, wfm = wfm, ms = ms }
    end
    local full = { name = "full screen", x = 0, y = 0, w = sw, h = sh }
    local hw = {
        -- The names the experiments look modes up by.
        modes = { mode("DU partial", "du", 220), mode("A2 partial, CFA_SKIP", "a2", 120),
            mode("AUTO partial", "auto", 220), mode("GLR16 full", "glr16", 320), mode("GC16 full", "gc16", 400) },
        rects = { { name = "pen box", x = 40, y = 120, w = 64, h = 64 }, full },
        square = { name = "square", x = math.floor(sw / 2) - 50, y = math.floor(sh / 10), w = 100, h = 100 },
        visible = { mode("A2, no flags", "a2", 120, "Did a square appear?"),
            mode("DU with CFA_SKIP", "du", 220, "Did a square appear?") },
        sent = 0,
    }
    function hw.paint(rect, k)
        Env.Screen.bb:paintRect(rect.x, rect.y, rect.w, rect.h,
            k == 1 and Env.Blitbuffer.COLOR_BLACK or Env.Blitbuffer.COLOR_WHITE)
    end
    function hw.send(rect, m)
        local marker = Env.Screen:_get_next_marker()
        hw.sent = hw.sent + 1
        m = m or hw.modes[#hw.modes]
        -- AUTO is a choice the driver makes; here it picks DU.
        kernel.update(marker, rect, m.wfm, m.ms, m.wfm == "auto" and "du" or nil)
        return marker
    end
    function hw.wait_submission() return true end
    function hw.wait_complete() return true end
    function hw.get_delay() return 500 end
    function hw.set_delay() return true end
    function hw.wake() return true end
    function hw.koreader_fast(rect) Env.Screen:refreshFast(rect.x, rect.y, rect.w, rect.h) end
    function hw.reset()
        hw.paint(full, 0)
        hw.send(full)
    end
    return hw
end

-- Input reports as the kernel sends them at each SYN_REPORT, through the
-- event adjust hooks. Their time is in the units of the ui/time stand-in
-- (seconds), as the frames' times are.
local function input_report()
    local C = require("ffi").C
    local ev = { type = C.EV_SYN, code = C.SYN_REPORT, time = { sec = 0, usec = Env.clock } }
    for _, hook in ipairs(Env.input.hooks) do
        hook(Env.input, ev)
    end
end

-- Presses a button of the dialog on top: Yes or No when it has them,
-- else the first or the last choice.
local function answer_top(top, answer)
    local rows = top.buttons
    local label = answer == "no" and "No" or "Yes"
    for _, row in ipairs(rows) do
        for _, b in ipairs(row) do
            if b.text == label then
                return b.callback()
            end
        end
    end
    local row = answer == "no" and rows[#rows] or rows[1]
    return row[1].callback()
end

-- Runs the test to its end as its owner would: only what lies on top of
-- the screen can be pressed. Starts every part, answers `answer` to the
-- questions of the display part, scribbles in the pen phase and drags in
-- the finger phases. Returns the text viewer it ends with and how many
-- questions were answered.
local function run_test(answer)
    Env.dismiss("textviewer")
    local from = #Env.widgets + 1
    local asked = 0
    plugin:speed_test()
    Env.tick()
    for _ = 1, 200 do
        local viewer = Env.widgets_of("textviewer", from)
        if #viewer > 0 and Env.shown(viewer[#viewer]) then
            return viewer[#viewer], asked
        end
        local top = Env.top()
        if top and top.kind == "buttons" then
            asked = asked + 1
            answer_top(top, answer)
            Env.advance(SpeedTestUI.ANSWER_PAUSE + 0.1)
        elseif top and top.kind == "confirm" and top.ok_text == "Start" then
            -- As KOReader's ConfirmBox: the callback first, then it closes.
            top.ok_callback()
            Env.UIManager:close(top)
            Env.advance(SpeedTestUI.START_PAUSE + 0.1)
            local c = Canvas.current()
            if c and c.note.id == "speedtest-pen" then
                if answer ~= "idle" then
                    Env.stroke({ 100, 100, 140, 120, 180, 150, 220, 170, 260, 190 })
                    Env.stroke({ 100, 300, 160, 320, 220, 330 })
                end
            elseif c and c.note.id == "speedtest-finger" and answer ~= "idle" then
                c:onTouch()
                local x, y = 0, 0
                for i = 1, 30 do
                    x, y = x + 6, y + 4
                    Env.advance(0.05)
                    input_report()
                    c:onPan(nil, { relative = { x = x, y = y } })
                    if i == 15 then
                        -- The finger goes on moving but no pan arrives:
                        -- a long gap between frames with reports in it,
                        -- long enough that a frame put off until the
                        -- panel is free cannot split it into short ones.
                        for _ = 1, 20 do
                            Env.advance(0.05)
                            input_report()
                        end
                    end
                end
                c:onPanRelease()
            end
            Env.advance(answer == "idle" and SpeedTestUI.PHASE_TIMEOUT + 2 or 8)
        else
            Env.advance(2)
        end
    end
    error("the speed test did not end; on top: " .. tostring(Env.top() and Env.top().kind))
end

T.case("the speed test runs with a note open, reports, saves and opens the note again", function()
    -- Email settings, the password above all, stay out of the report.
    local email = { email_server = "smtp.example.com", email_port = 587, email_security = "starttls",
        email_account = "tablet.account@example.com", email_from = "from.address@example.com",
        email_password = "Sentinel-App-Password", email_to = "reader.address@example.com" }
    for k, v in pairs(email) do
        shared.settings:set(k, v)
    end
    plugin:new_note()
    Env.tick()
    local note_id = Canvas.current().note.id
    Env.stroke({ 150, 300, 190, 320, 230, 340 })
    local before = settings_snapshot()
    local refreshes = #Env.Screen.refreshes
    -- A book open in the reader: its page render is timed too.
    local readerui = package.loaded["apps/reader/readerui"]
    local doc = dofile(Env.tests_dir .. "/fake_document.lua").new()
    package.loaded["apps/reader/readerui"] = { instance = { paging = {}, document = doc,
        getCurrentPage = function() return 2 end } }
    local ok, viewer, asked = pcall(run_test)
    package.loaded["apps/reader/readerui"] = readerui
    assert(ok, viewer)
    Env.check_errors()
    local text = viewer.text
    T.truthy(text:find("Saved on the tablet: " .. Env.data_dir .. "/kobodraw/reports/speed-", 1, true), text)
    T.truthy(text:find("Not sent to a Mac: no hub address is set.", 1, true))
    T.truthy(text:find("kobo-draw speed test, version", 1, true))
    for _, part in ipairs({ "Device and settings", "1. CPU work", "2. Display driver",
        "3. Scribble per live ink refresh mode", "4. Drag per drag refresh mode" }) do
        T.truthy(text:find(part, 1, true), "missing part " .. part)
    end
    for _, line in ipairs({ "full screen render, zoom 1: median", "full screen render of the open note",
        "pen sample through the live ink path: median", "finish a 100 sample stroke (pen up): median",
        "JSON encode of the whole note: median", "write the whole note to storage: median",
        "hit test at a point, radius 12: median", "toolbar repaint: median",
        "scribble du: pen samples while touching: ", "scribble du: handler time per touching sample: median",
        "scribble a2: did ink appear under the pen? answer: yes, sharp; no driver log",
        "drag fast: did the page follow your finger? answer: yes, and it looked right",
        "drag fast: frames per second", "drag fast: input reports: ",
        "drag du: frames per second", "book page render at fit width: median" }) do
        T.truthy(text:find(line, 1, true), "missing line " .. line .. "\n" .. text)
    end
    -- Without the driver: two scribbles and two drags, a question each.
    T.eq(asked, 4)
    T.truthy(#doc.draws >= 3 and doc.draws[1].page == 2, "the reader's page was rendered")
    T.falsy(text:find("error:", 1, true), text)
    T.falsy(text:find("setting hub_host", 1, true))
    T.falsy(text:find("email", 1, true), "email settings in the report")
    for _, v in pairs(email) do
        T.falsy(text:find(tostring(v), 1, true), "an email setting is in the report: " .. tostring(v))
    end
    T.truthy(text:find("setting refresh_mode: du", 1, true))
    -- The saved file holds the report.
    local path = text:match("Saved on the tablet: (%S+)")
    local f = assert(io.open(path, "r"))
    local saved = f:read("*a")
    f:close()
    T.truthy(text:find(saved, 1, true))
    -- The note is open again, the settings are as they were, the screen
    -- was given back and nothing waits.
    local c = Canvas.current()
    T.truthy(c and c.note.id == note_id, "the note was not opened again")
    T.truthy(Env.top() == viewer, "the report is not on top of the note that was opened again")
    T.eq(#c.note.elements, 1)
    T.same(settings_snapshot(), before)
    T.truthy(#Env.Screen.refreshes > refreshes)
    T.eq(Env.UIManager.standby_held, 1)
    for _, entry in ipairs(Env.UIManager._window_stack) do
        T.falsy(entry.widget.covers_fullscreen and entry.widget ~= c and not entry.widget.kind,
            "a blank widget was left on screen")
    end
end)

T.case("the display part, experiments and phases run on stand-ins, read the driver log often and ask on top", function()
    local real = { new_hw = SpeedTestUI.new_hw, write_cmd = SpeedTestUI.write_cmd, read_dmesg = SpeedTestUI.read_dmesg }
    -- A ring smaller than the display part's lines: one read at its end
    -- would lose the first modes of the matrix.
    local kernel = fake_kernel(700)
    local hw = fake_hw(kernel)
    SpeedTestUI.new_hw = function() return hw end
    SpeedTestUI.write_cmd = kernel.write
    SpeedTestUI.read_dmesg = kernel.read
    local put_back = log_refreshes(kernel)
    local ok, viewer, asked = pcall(run_test, "yes")
    put_back()
    SpeedTestUI.new_hw, SpeedTestUI.write_cmd, SpeedTestUI.read_dmesg = real.new_hw, real.write_cmd, real.read_dmesg
    T.truthy(ok, tostring(viewer))
    Env.check_errors()
    local text = viewer.text
    -- Four experiments, the visible squares, three scribbles, three drags.
    T.eq(asked, 4 + #hw.visible + 3 + 3)
    for _, line in ipairs({
        "kobo-draw speed test, version 3",
        "A2, no flags: answer yes", "DU with CFA_SKIP: answer yes",
        "A2 partial, CFA_SKIP, pen box (64x64):",
        "handwriting burst, 40 overlapping pen box DU updates 16 ms apart, until the last completed",
        "handwriting burst, 100 overlapping pen box DU updates 8 ms apart, until the last completed",
        "handwriting burst, 100 overlapping pen box DU updates 4 ms apart, time between sends: median",
        "driver time, DU partial, pen box (64x64): median 220 ms",
        "driver time, GC16 full, full screen (600x800): median 400 ms",
        "matrix: waveform du, 20 updates, time taken median 220 ms, max 220",
        "matrix: waveform a2, 10 updates",
        "matrix: slowest 1: marker ",
        "burst 4 ms: updates the driver redrew with another waveform (collisions): 0",
        "burst 4 ms: waveform du, 100 updates",
        "burst 16 ms: driver time: median 220 ms",
        "unpaced drag: waveform du, 6 updates",
        "X1, the old Delete path: answer yes  (question: X1: Is the square gone, the screen all white?)",
        "X2, the 0.4.1 Delete path: answer yes",
        "X3, control, nothing overlaps: answer yes",
        "X4, ink over a running clean refresh: answer yes  (question: X4: Is there a small black box",
        "  X1 step 3, square painted white, AUTO partial: marker ",
        "; driver used du, log start +",
        "  X1 waveform changes by the driver: 1 (auto->du 1)",
        "  X2 waveform changes by the driver: 0",
        "  X4 last update complete ",
        "experiments: waveform glr16, 5 updates",
        "scribble du: did ink appear under the pen? answer: yes, sharp; driver median per update",
        "scribble a2_pen: did ink appear under the pen? answer: yes, sharp;",
        "scribble du: driver time per update: median",
        "drag fast: did the page follow your finger? answer: yes, and it looked right",
        "drag a2_fast: did the page follow your finger? answer: yes, and it looked right",
        "drag du: frames per second",
        "drag fast: driver time per update: median",
        "drag fast: waveform ",
        "drag fast: input reports: 50",
        "drag a2_fast: longest gap 1 between frames: ",
    }) do
        T.truthy(text:find(line, 1, true), "missing line " .. line .. "\n" .. text)
    end
    -- The gap where only reports came holds them.
    local reports = text:match("drag fast: longest gap 1 between frames: [^\n]- (%d+) input reports inside it")
    T.truthy(tonumber(reports) and tonumber(reports) >= 9, "reports in the longest gap: " .. tostring(reports))
    -- The display part's lines came in a read per mode of the matrix and
    -- per burst, more lines than the ring holds.
    local lines, reads = text:match("driver lines read: (%d+) in (%d+) reads")
    T.eq(tonumber(reads), #hw.modes + 4)
    T.truthy(tonumber(lines) > kernel.cap, "lines: " .. tostring(lines))
    T.falsy(text:find("error:", 1, true), text)
    T.falsy(text:find("not in the log", 1, true), text)
    T.truthy(hw.sent > 300, "updates sent: " .. hw.sent)
    -- Every "log 2" was put back, and the level ends at 0.
    T.eq(kernel.level, 0)
    local level = 0
    for _, c in ipairs(kernel.cmds) do
        if c == "log 2" then
            T.eq(level, 0, "log 2 sent twice without log 0")
            level = 2
        elseif c == "log 0" then
            level = 0
        end
    end
    for _, entry in ipairs(Env.UIManager._window_stack) do
        T.falsy(entry.widget.covers_fullscreen and not entry.widget.kind and entry.widget ~= Canvas.current(),
            "the cover was left on screen")
    end
end)

T.case("skipped parts and no touch are reported and end cleanly", function()
    -- A book that flows its text open: its page is timed zoomed too. The
    -- stand-in for MuPDF's scaling takes many seconds at this size; the
    -- real one runs in tests/real/flowing.lua.
    local PageBackdrop = require("kobodraw.page_backdrop")
    local scale_part = PageBackdrop.scale_part
    PageBackdrop.scale_part = function() end
    local readerui = package.loaded["apps/reader/readerui"]
    local doc = dofile(Env.tests_dir .. "/fake_document.lua").flowing{ size = 12 }
    package.loaded["apps/reader/readerui"] = { instance = { rolling = {}, document = doc,
        getCurrentPage = function() return 2 end } }
    local ok, viewer, asked = pcall(run_test, "idle")
    package.loaded["apps/reader/readerui"] = readerui
    PageBackdrop.scale_part = scale_part
    assert(ok, viewer)
    Env.check_errors()
    for _, how in ipairs({ "render at fit width", "zoomed to 1.5, stretched", "zoomed to 1.5, sharp" }) do
        T.truthy(viewer.text:find("book page " .. how .. ": median", 1, true), viewer.text)
    end
    T.truthy(viewer.text:find("scribble du: skipped, no touch in 40 s", 1, true), viewer.text)
    T.truthy(viewer.text:find("drag fast: skipped, no touch in 40 s", 1, true), viewer.text)
    T.eq(asked, 0)
end)

T.report()
