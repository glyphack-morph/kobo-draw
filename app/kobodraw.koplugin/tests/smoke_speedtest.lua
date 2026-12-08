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

local function settings_snapshot()
    local out = {}
    for k, v in pairs(Env.settings_files[next(Env.settings_files)] or {}) do
        out[k] = v
    end
    return out
end

-- Runs the test to its end: starts every part, scribbles in the pen phase
-- and drags in the finger phases. Returns the text viewer it ends with.
local function run_test(answer)
    Env.dismiss("textviewer")
    local from = #Env.widgets + 1
    plugin:speed_test()
    Env.tick()
    for _ = 1, 20 do
        local viewer = Env.widgets_of("textviewer", from)
        if #viewer > 0 and Env.shown(viewer[#viewer]) then
            return viewer[#viewer]
        end
        local start = Env.find_button("Start")
        if start then
            start.callback()
            Env.tick()
            local c = Canvas.current()
            if c and c.note.id == "speedtest-pen" then
                if answer ~= "idle" then
                    Env.stroke({ 100, 100, 140, 120, 180, 150, 220, 170, 260, 190 })
                    Env.stroke({ 100, 300, 160, 320, 220, 330 })
                end
            elseif c and c.note.id == "speedtest-finger" and answer ~= "idle" then
                c:onTouch()
                local x, y = 0, 0
                for _ = 1, 30 do
                    x, y = x + 6, y + 4
                    Env.advance(0.05)
                    c:onPan(nil, { relative = { x = x, y = y } })
                end
                c:onPanRelease()
            end
        end
        Env.advance(answer == "idle" and SpeedTestUI.PHASE_TIMEOUT + 2 or 8)
    end
    error("the speed test did not end")
end

T.case("the speed test runs with a note open, reports, saves and opens the note again", function()
    plugin:new_note()
    Env.tick()
    local note_id = Canvas.current().note.id
    Env.stroke({ 150, 300, 190, 320, 230, 340 })
    local before = settings_snapshot()
    local refreshes = #Env.Screen.refreshes
    local viewer = run_test()
    Env.check_errors()
    local text = viewer.text
    T.truthy(text:find("Saved on the tablet: " .. Env.data_dir .. "/kobodraw/reports/speed-", 1, true), text)
    T.truthy(text:find("Not sent to a Mac: no hub address is set.", 1, true))
    T.truthy(text:find("kobo-draw speed test, version", 1, true))
    for _, part in ipairs({ "Device and settings", "1. CPU work", "2. Display driver", "3. Input",
        "4. Drag frame rate" }) do
        T.truthy(text:find(part, 1, true), "missing part " .. part)
    end
    for _, line in ipairs({ "full screen render, zoom 1: median", "full screen render of the open note",
        "pen sample through the live ink path: median", "finish a 100 sample stroke (pen up): median",
        "JSON encode of the whole note: median", "write the whole note to storage: median",
        "hit test at a point, radius 12: median", "toolbar repaint: median",
        "scribble: pen samples while touching: ", "scribble: handler time per touching sample: median",
        "finger: drag frames per second (fast)",
        "drag du: frames per second" }) do
        T.truthy(text:find(line, 1, true), "missing line " .. line .. "\n" .. text)
    end
    T.falsy(text:find("error:", 1, true), text)
    T.falsy(text:find("setting hub_host", 1, true))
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
    T.eq(#c.note.elements, 1)
    T.same(settings_snapshot(), before)
    T.truthy(#Env.Screen.refreshes > refreshes)
    T.eq(Env.UIManager.standby_held, 1)
    for _, entry in ipairs(Env.UIManager._window_stack) do
        T.falsy(entry.widget.covers_fullscreen and entry.widget ~= c and not entry.widget.kind,
            "a blank widget was left on screen")
    end
end)

T.case("skipped parts and no touch are reported and end cleanly", function()
    local viewer = run_test("idle")
    Env.check_errors()
    T.truthy(viewer.text:find("pen input: skipped, no touch in 40 s", 1, true), viewer.text)
end)

T.report()
