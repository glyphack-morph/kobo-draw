--[[
Smoke test of what the panel is left with after a drag or zoom over a
picture: loads the real main.lua and canvas_widget.lua over the stand-ins
of tests/smoke_env.lua, with the panel model of tests/panel_model.lua on a
colour screen, and records every update the canvas sends from the start of
the gesture until 3 s after it.

The panel model shows what each update puts in the framebuffer but no
ghosting, so the updates themselves are checked, on a grid of points 8
pixels apart. A point that a fast update (DU or A2) covered, or whose
pixels another update changed, must afterwards get a clean refresh that
drives every pixel (GLR16, GLRC16, GC16 or GCC16, all sent as full
updates). A point that showed a picture in colour (at the start, or after
a colour refresh) and was then covered or changed must afterwards get a
colour one (GLRC16 or GCC16): whether a black and white waveform clears
what a colour picture leaves on the Kaleido panel is not known. With the
Full setting a point a fast update covered must get a flash (GC16 or
GCC16): the clean refresh without one can leave traces of the fast frames,
which the flash, like the Refresh button, clears. The panel must also
equal a full render at the end, and no update may start over a running
one.

The cases: finger pans and pen pans with the pan key that leave the
picture on screen, partly off and fully off, each with a pause after and
with a second pan right after; the pan key let go before and after the pen
lifts; a pinch that keeps the picture and one that zooms it away; a pan
that ends as a pinch; and a second pan whose first frame goes out while
the refresh after the first still waits, as when the finger comes back
just as that refresh is due. Each with the owner's settings (upright, Lock
off for the fingers), with the defaults, and with the owner's settings but
Partial. Run on its own:

  luajit tests/smoke_gesture_end.lua

SMOKE_VERBOSE=1 prints the updates of every case.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_gesture_end.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Model = dofile(tests_dir .. "/panel_model.lua")

local plugin = KoboDraw:new{}
local settings = plugin.shared.settings
local verbose = os.getenv("SMOKE_VERBOSE")

-- The Libra Colour with colour on.
Env.Screen.isColorEnabled = function() return true end
Env.Device.hasKaleidoWfm = function() return true end

local FAST = { du = true, du_skip = true, a2 = true }
local CLEAN = { glr16 = true, glrc16 = true, gc16 = true, gcc16 = true }
local COLOUR = { glrc16 = true, gcc16 = true }
local FLASH = { gc16 = true, gcc16 = true }
local STEP = 8

-- True when the pixel shows a picture: the decoder stand-in paints every
-- picture grey 0x80, and ink is black or coloured, never that grey.
local function picture_at(bb, x, y)
    local p = bb:getPixel(x, y):getColorRGB32()
    return (p.r == 0x80 and p.g == 0x80 and p.b == 0x80) or p.r ~= p.g or p.g ~= p.b
end

local function same_pixel(a, b, x, y)
    local p, q = a:getPixel(x, y):getColorRGB32(), b:getPixel(x, y):getColorRGB32()
    return p.r == q.r and p.g == q.g and p.b == q.b
end

-- The grid points where two buffers differ. Env.differing compares every
-- pixel, which takes seconds on a turned screen.
local function differing_points(a, b, sw, sh)
    local n = 0
    for y = 0, sh - 1, STEP do
        for x = 0, sw - 1, STEP do
            if not same_pixel(a, b, x, y) then
                n = n + 1
            end
        end
    end
    return n
end

-- Checks every update the model starts from now on against the grid.
-- Returns a function that stops and returns the points left without the
-- clean refresh they need, those left without the colour one and those
-- left without a flash after a fast update.
local function watch(m, sw, sh)
    local gw, gh = math.floor(sw / STEP), math.floor(sh / STEP)
    -- Per point: covered or changed since its last clean refresh, showed a
    -- picture in colour, showed one and was covered or changed since its
    -- last colour refresh, and covered by a fast update since its last
    -- flash.
    local dirty, colour, needs_colour, needs_flash = {}, {}, {}, {}
    for i = 0, gw * gh - 1 do
        dirty[i] = false
        colour[i] = picture_at(m.panel, (i % gw) * STEP, math.floor(i / gw) * STEP)
        needs_colour[i] = false
        needs_flash[i] = false
    end
    local real = m.start
    m.start = function(self, kind, via, x, y, w, h, marker)
        local fb = Env.Screen.bb
        for gy = math.max(0, math.ceil(y / STEP)), math.min(gh - 1, math.floor((y + h - 1) / STEP)) do
            for gx = math.max(0, math.ceil(x / STEP)), math.min(gw - 1, math.floor((x + w - 1) / STEP)) do
                local i, px, py = gy * gw + gx, gx * STEP, gy * STEP
                if FLASH[kind] then
                    needs_flash[i] = false
                elseif FAST[kind] then
                    needs_flash[i] = true
                end
                if COLOUR[kind] then
                    dirty[i], needs_colour[i] = false, false
                    colour[i] = picture_at(fb, px, py)
                elseif CLEAN[kind] then
                    dirty[i] = false
                    needs_colour[i] = needs_colour[i] or colour[i]
                    colour[i] = false
                elseif FAST[kind] or not same_pixel(m.panel, fb, px, py) then
                    dirty[i] = true
                    needs_colour[i] = needs_colour[i] or colour[i]
                    colour[i] = false
                end
            end
        end
        return real(self, kind, via, x, y, w, h, marker)
    end
    return function()
        m.start = real
        local unclean, uncoloured, unflashed = 0, 0, 0
        for i = 0, gw * gh - 1 do
            unclean = unclean + (dirty[i] and 1 or 0)
            uncoloured = uncoloured + (needs_colour[i] and 1 or 0)
            unflashed = unflashed + (needs_flash[i] and 1 or 0)
        end
        return unclean, uncoloured, unflashed
    end
end

-- Where the picture lies on screen now: "on", "partly" or "off".
local function placed(c, el)
    local x, y, w, h = c.view:box_to_screen_rect(c.note:bbox(el))
    if x >= 0 and y >= 0 and x + w <= c.sw and y + h <= c.sh then
        return "on"
    end
    if x + w <= 0 or y + h <= 0 or x >= c.sw or y >= c.sh then
        return "off"
    end
    return "partly"
end

-- A one finger drag by (dx, dy) in `steps` moves `gap` seconds apart.
local function finger_pan(c, dx, dy, steps, gap)
    c:onTouch()
    for i = 1, steps do
        Env.advance(gap or 0.06)
        c:onPan(nil, { relative = { x = dx * i / steps, y = dy * i / steps } })
    end
    c:onPanRelease()
end

-- A pen drag with the pan key (key 332) held from near the right edge of
-- the screen by (dx, dy) in `steps` moves. `key_up` "before" lets the key
-- go before the last move, "after" only once the pen is up; the pen then
-- hovers a moment.
local function pen_pan(c, dx, dy, steps, key_up)
    local input = Env.input
    local x0, y0 = c.sw - 40, c.sh / 2
    input.stylus_highlighter_active = true
    Env.pen_down(x0, y0, 1500)
    for i = 1, steps do
        Env.advance(0.05)
        if key_up == "before" and i == steps then
            input.stylus_highlighter_active = false
        end
        Env.pen_move(x0 + dx * i / steps, y0 + dy * i / steps, 1500)
    end
    if key_up ~= "after" then
        input.stylus_highlighter_active = false
    end
    Env.pen_up(x0 + dx, y0 + dy)
    input.stylus_highlighter_active = false
    for _ = 1, 3 do
        Env.advance(0.02)
        Env.pen_sample(x0 + dx, y0 + dy - 30, 0)
    end
end

-- A two finger zoom by `ratio` about a screen point, in 6 moves.
local function pinch(c, cx, cy, ratio)
    local centre = { x = cx, y = cy }
    c:onTouch()
    for i = 1, 6 do
        Env.advance(0.08)
        local g = { span = 100 * (1 + (ratio - 1) * i / 6), start_span = 100, start_pos = centre, pos = centre }
        if ratio > 1 then c:onZoomMoveOut(nil, g) else c:onZoomMove(nil, g) end
    end
    local g = { span = 100 * ratio, start_span = 100, start_pos = centre, pos = centre }
    if ratio > 1 then c:onSpread(nil, g) else c:onPinch(nil, g) end
end

-- The picture lies at 150..450 by 200..400 on screen when a case starts.
-- Each case: label, what it does, where the picture ends up.
local CASES = {}
-- Where it ends, how far the finger pans it up and the pen to the left.
local PLACES = { { "on", -60, -60 }, { "partly", -280, -280 }, { "off", -600, -460 } }
for _, p in ipairs(PLACES) do
    local where, dy, dx = p[1], p[2], p[3]
    CASES[#CASES + 1] = { "finger pan, picture ends " .. where, function(c)
        finger_pan(c, 0, dy, 6)
    end, where }
    CASES[#CASES + 1] = { "finger pan, picture ends " .. where .. ", a second pan right after", function(c)
        finger_pan(c, 0, dy, 6)
        Env.advance(0.05)
        finger_pan(c, 0, -40, 3)
    end }
    CASES[#CASES + 1] = { "pen pan, picture ends " .. where, function(c)
        pen_pan(c, dx, 0, 6)
    end, where }
    CASES[#CASES + 1] = { "pen pan, picture ends " .. where .. ", a second pen pan right after", function(c)
        pen_pan(c, dx, 0, 6)
        Env.advance(0.02)
        pen_pan(c, -40, 0, 3)
    end }
end
CASES[#CASES + 1] = { "pen pan, picture ends off, key let go before the pen lifts", function(c)
    pen_pan(c, -460, 0, 6, "before")
end, "off" }
CASES[#CASES + 1] = { "pen pan, picture ends off, key let go after the pen lifts", function(c)
    pen_pan(c, -460, 0, 6, "after")
end, "off" }
CASES[#CASES + 1] = { "pinch about the picture, picture stays", function(c)
    pinch(c, 300, 300, 1.5)
end, "on" }
CASES[#CASES + 1] = { "pinch away from the picture, picture leaves", function(c)
    pinch(c, c.sw - 40, c.sh - 40, 3)
end, "off" }
CASES[#CASES + 1] = { "a pan that ends as a pinch", function(c)
    c:onTouch()
    for i = 1, 5 do
        Env.advance(0.06)
        c:onPan(nil, { relative = { x = 0, y = -110 * i } })
    end
    local centre = { x = 300, y = 300 }
    for i = 1, 3 do
        Env.advance(0.08)
        c:onZoomMove(nil, { span = 100 - i * 10, start_span = 100, start_pos = centre, pos = centre })
    end
    c:onPinch(nil, { span = 70, start_span = 100, start_pos = centre, pos = centre })
end }
CASES[#CASES + 1] = { "a second pan whose first frame goes out while the refresh after the first waits",
    function(c)
        finger_pan(c, 0, -600, 6)
        local r = c.refresh
        T.truthy(r.show, "the refresh after the first pan waits for the last frame")
        -- The finger comes back as that refresh is due: the device handles
        -- the input before the task that sends it.
        Env.clock = Env.clock + 0.3
        c:onTouch()
        c:onPan(nil, { relative = { x = 0, y = -10 } })
        T.falsy(r.show, "the first frame of the second pan dropped it")
        for i = 2, 3 do
            Env.advance(0.06)
            c:onPan(nil, { relative = { x = 0, y = -10 * i } })
        end
        c:onPanRelease()
    end, "off" }

-- The owner's settings, upright and with Lock off: turning the screen
-- changes none of these updates, and the simulated blitter is slow on a
-- turned screen.
local OWNER = {
    drag_refresh = "a2_fast", refresh_mode = "du", gesture_end_refresh = "full", cleanup_mode = "full",
    cleanup_delay_ms = 30, live_black = true, live_dither = true, refresh_every = 100, pan_lock = false,
    pan_button = "btn332", safe_painting = false, koreader_updates = false, hover_cursor = true,
}

for _, combo in ipairs({ "owner's settings", "defaults", "owner's settings but Partial" }) do
    for k, v in pairs(OWNER) do
        if combo == "defaults" then
            v = nil
        end
        settings:set(k, v)
    end
    if combo == "owner's settings but Partial" then
        settings:set("gesture_end_refresh", "partial")
    end
    local full = settings:get("gesture_end_refresh") == "full"
    for _, case in ipairs(CASES) do
        local label = combo .. ": " .. case[1]
        T.case(label, function()
            plugin:new_note()
            Env.tick()
            local c = Canvas.current()
            local m = Model.attach(Env, c)
            local ok, err = pcall(function()
                local el = Env.add_picture(c, 150, 200, 450, 400)
                Env.advance(3)
                m:collisions()
                m:mark()
                local finish = watch(m, c.sw, c.sh)
                case[2](c)
                Env.advance(3)
                local unclean, uncoloured, unflashed = finish()
                Env.check_errors()
                local bad = m:collisions()
                if verbose then
                    io.write("    ", label, "\n      ", table.concat(m:timeline(), "\n      "), "\n")
                end
                if case[3] then
                    T.eq(placed(c, el), case[3], "where the picture ends up")
                end
                T.eq(#bad, 0, "updates started over running ones:\n" .. table.concat(bad, "\n"))
                T.eq(unclean, 0, "points left without a clean refresh")
                T.eq(uncoloured, 0, "points that showed the picture left without a colour refresh")
                if full then
                    T.eq(unflashed, 0, "points a fast frame covered left without the flash of Full")
                end
                local ref = Env.full_render(c)
                T.eq(differing_points(ref, m.panel, c.sw, c.sh), 0, "the panel after 3 s")
                ref:free()
            end)
            m:detach()
            c:onClose()
            Env.tick()
            if not ok then
                error(err, 0)
            end
        end)
    end
end

os.exit(T.report() and 0 or 1)
