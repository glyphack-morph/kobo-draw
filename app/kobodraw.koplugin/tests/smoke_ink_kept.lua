--[[
Smoke test: ink just written stays, in the note and on the screen, when a
hand touches the page around the pen. Loads the real main.lua and
canvas_widget.lua over the stand-ins of tests/smoke_env.lua, in a note
with a picture under the ink, as a Mac screen picture lies.

- A palm that lands as the hand comes back to write taps like two fingers
  before the pen is near enough to block it. The undo of a two finger tap
  waits half a second and the pen showing up in that time cancels it, so
  the stroke written last stays. A two finger tap with the pen away still
  undoes, once per tap; one while the pen hovers does nothing.

Run on its own:

  luajit tests/smoke_ink_kept.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_ink_kept.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")

local plugin = KoboDraw:new{}

local function strokes(c)
    local n = 0
    for _, el in ipairs(c.note.elements) do
        if el.type == "freedraw" then
            n = n + 1
        end
    end
    return n
end

-- A short handwritten zigzag starting at (x, y).
local function word(x, y)
    return { x, y, x + 10, y - 20, x + 20, y, x + 30, y - 20, x + 40, y, x + 50, y - 15 }
end

-- A new note with a picture under everything, filling the screen.
local function note_with_picture()
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    Env.add_picture(c, 0, 0, 600, 800, { at = "bottom" })
    return c
end

local function close(c)
    c:onClose()
    Env.tick()
    Env.check_errors()
end

-- Two contacts that land and lift within KOReader's two finger tap time.
local function two_finger_tap(c)
    c:onTouch()
    c:onTouch()
    Env.advance(0.1)
    c:onTwoFingerTap()
end

-- The pen hovers at a screen point for a moment.
local function hover(x, y)
    for _ = 1, 3 do
        Env.advance(0.03)
        Env.pen_sample(x, y, 0)
    end
end

T.case("a palm tapping as the pen comes back undoes nothing", function()
    local c = note_with_picture()
    Env.stroke(word(100, 300), { after = 2 })
    T.eq(strokes(c), 1, "the first stroke")
    -- The hand comes back: the palm lands and lifts before the pen is in
    -- range, then the pen hovers and writes on.
    two_finger_tap(c)
    Env.advance(0.2)
    hover(200, 300)
    Env.stroke(word(200, 300), { after = 2 })
    T.eq(strokes(c), 2, "the stroke written before the palm landed stays")
    Env.shows_full_render(c, "after the palm")
    close(c)
end)

T.case("a two finger tap with the pen away undoes, once per tap", function()
    local c = note_with_picture()
    for i = 1, 3 do
        Env.stroke(word(100 * i, 300), { after = 0.2 })
    end
    Env.advance(2)
    T.eq(strokes(c), 3, "three strokes")
    two_finger_tap(c)
    T.eq(strokes(c), 3, "the undo waits for the pen")
    Env.advance(0.6)
    T.eq(strokes(c), 2, "then it undoes")
    two_finger_tap(c)
    Env.advance(0.1)
    two_finger_tap(c)
    Env.advance(0.6)
    T.eq(strokes(c), 0, "two more taps undo two more strokes")
    Env.shows_full_render(c, "after the undos")
    close(c)
end)

T.case("a two finger tap while the pen hovers does nothing", function()
    local c = note_with_picture()
    Env.stroke(word(100, 300), { after = 0 })
    hover(150, 300)
    two_finger_tap(c)
    Env.advance(1)
    T.eq(strokes(c), 1, "the stroke stays")
    close(c)
end)

T.report()
