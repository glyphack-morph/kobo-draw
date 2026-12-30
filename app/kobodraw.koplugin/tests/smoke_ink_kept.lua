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
- A palm that drags or pinches the page just before the pen comes: the
  drag or zoom ends when the pen arrives, so nothing draws the page again
  under the stroke being written (which wiped the start of the stroke
  from the screen while it went into the note), and the screen equals a
  full render after the stroke.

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

-- Counts the times the whole page is drawn again while the pen touches.
local function count_redraws_under_pen(c)
    local n = 0
    local real = c.redraw_all
    c.redraw_all = function(self)
        if self.pen.down then
            n = n + 1
        end
        return real(self)
    end
    return function()
        c.redraw_all = nil
        return n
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

-- A palm drags the page down by 100 pixels as the hand comes back, the
-- pen arrives, and a long stroke is written while the palm rests (its
-- moves are ignored) and then lifts.
local function palm_drag_then_write(c)
    c:onTouch()
    for i = 1, 5 do
        Env.advance(0.03)
        c:onPan(nil, { relative = { x = 0, y = 20 * i } })
    end
    hover(100, 600)
    local pts = {}
    for i = 0, 40 do
        pts[#pts + 1] = 100 + i * 5
        pts[#pts + 1] = 600 + (i % 2) * 10
    end
    Env.pen_down(pts[1], pts[2])
    for i = 3, #pts, 2 do
        Env.advance(0.02)
        Env.pen_move(pts[i], pts[i + 1])
        c:onPan(nil, { relative = { x = 0, y = 140 } })
    end
    c:onPanRelease()
    Env.pen_up(pts[#pts - 1], pts[#pts])
end

-- The palm rests while the pen writes, and part of it lifts or lands a while
-- after the pen left. Every contact as KOReader's gesture detector has it.
T.case("a palm that lifts bit by bit long after the pen neither moves the page nor presses a button", function()
    local c = note_with_picture()
    local contacts = {}
    Env.input.gesture_detector = { active_contacts = contacts }
    local function land(slot)
        contacts[slot] = { initial_tev = { timev = Env.clock } }
        c:onTouch(nil, { time = Env.clock })
    end
    local function drag()
        c:onPan(nil, { relative = { x = 0, y = 60 } })
        c:onPanRelease()
    end
    land(0)
    land(1)
    Env.stroke(word(100, 300), { after = 2 })
    local y0 = c.view.y
    contacts[1] = nil
    c:onHoldRelease()
    drag()
    T.near(c.view.y, y0, 1e-9, "the part still resting")
    Env.advance(1.5)
    land(1)
    drag()
    T.near(c.view.y, y0, 1e-9, "a part that came down again")
    contacts[0], contacts[1] = nil, nil
    Env.advance(0.2)
    land(0)
    drag()
    T.truthy(math.abs(c.view.y - y0) > 1, "a finger after that")
    contacts[0] = nil
    Env.input.gesture_detector = nil
    close(c)
end)

T.case("a palm drag just before the pen leaves the new stroke on the screen", function()
    local c = note_with_picture()
    Env.stroke(word(100, 300), { after = 2 })
    local y0 = c.view.y
    local redraws = count_redraws_under_pen(c)
    palm_drag_then_write(c)
    T.eq(redraws(), 0, "nothing drew the page again under the stroke")
    Env.advance(3)
    T.eq(strokes(c), 2, "both strokes are in the note")
    T.near(y0 - c.view.y, 100, 1e-6, "the page moved with the palm until the pen came")
    Env.shows_full_render(c, "after the stroke")
    close(c)
end)

T.case("a palm pinch just before the pen ends when the pen comes", function()
    local c = note_with_picture()
    Env.stroke(word(100, 300), { after = 2 })
    local redraws = count_redraws_under_pen(c)
    c:onTouch()
    for i = 1, 4 do
        Env.advance(0.03)
        c:onZoomMove(nil, { span = 100 + 5 * i, start_span = 100, pos = { x = 300, y = 400 } })
    end
    hover(100, 600)
    T.falsy(c.gesture.zoom_start, "the zoom ended as the pen came")
    T.falsy(c.gesture.rough, "the screen shows a clean render")
    Env.stroke({ 100, 600, 150, 610, 200, 600, 250, 610, 300, 600 }, { after = 3 })
    T.eq(redraws(), 0, "nothing drew the page again under the stroke")
    T.eq(strokes(c), 2, "both strokes are in the note")
    close(c)
end)

T.report()
