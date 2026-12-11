--[[
Smoke test of how pictures look while the page moves and which refresh
they get: loads the real main.lua and canvas_widget.lua over the stand-ins
of tests/smoke_env.lua, with KOReader's real BlitBuffer and the panel
model (tests/panel_model.lua) on a colour screen.

Covers the fast frames of a pan with a finger and with the pen key
showing a box where each picture goes (black border and cross, white
inside, no picture pixel anywhere in the frame, on the panel too), also
at a new zoom and for a picture never drawn, with the picture drawn again
when the pan ends; the fast frames of a pinch showing a picture stretched
from the copy made at the old zoom (no outline, nothing scaled until the
fingers lift, then one scaling), also when a pan turns into a pinch; the
outline for a pinch with Safe painting and for the rest of a pinch once a
frame stretched longer than its budget; stretch.lua on every buffer type
KOReader gives a screen; and the colour clean refresh only where a picture
or coloured ink shows: ink away from a picture, over it, after the picture
scrolled away, and a gesture that ends with a picture on screen, one that
scrolled it away (colour too) and one without it. The screen must equal a
full render after each gesture. Run on its own:

  luajit tests/smoke_picture_look.lua

run.lua starts it in a process of its own. tests/smoke_picture_grey.lua
runs the picture cases again on the 8 bit grey screen of a black and white
Kobo, by loading this file with the type name "BB8".
]]

-- The screen's BlitBuffer type name when smoke_picture_grey.lua loads this
-- file; nil (BBRGB32, the Libra Colour) when run on its own.
local BB_TYPE = ...
if type(BB_TYPE) ~= "string" or not BB_TYPE:match("^BB") then
    BB_TYPE = nil
end

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800, bb_type = BB_TYPE }

local T = require("helper")
T.file(BB_TYPE and "smoke_picture_grey.lua" or "smoke_picture_look.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Raster = require("kobodraw.raster")
local Scroll = require("kobodraw.scroll")
local Stretch = require("kobodraw.stretch")
local Model = dofile(tests_dir .. "/panel_model.lua")

local plugin = KoboDraw:new{}
local differing = Env.differing
local Blitbuffer = Env.Blitbuffer
local shows_full_render, add_picture, scalings = Env.shows_full_render, Env.add_picture, Env.scalings
local picture_pixels, shows_box = Env.picture_pixels, Env.shows_box

-- The Libra Colour with colour on: clean refreshes of colour are GLRC16.
-- A grey Kobo has neither.
Env.Screen.isColorEnabled = function() return not BB_TYPE end
Env.Device.hasKaleidoWfm = function() return not BB_TYPE end

local function canvas()
    return Canvas.current()
end

-- A render of the canvas at the view it shows into a new buffer: rough
-- as a drag frame (stretching without a budget or counting) or
-- clean. `off` renders the outlines of a gesture that stopped stretching,
-- `boxes` the boxes of a pan.
local function full_render(c, rough, off, boxes)
    local images = c.images
    local stretching = images.stretching
    if stretching then
        images.stretching = { budget = math.huge, off = off or false, frames = 0, spent = 0, n = 0, outlines = 0 }
    end
    local bb = Env.full_render(c, rough, boxes)
    images.stretching = stretching
    return bb
end

-- True when the canvas buffer shows the picture's grey at the middle of
-- the element, where its outline would leave the paper white.
local function shows_colour_at(c, el, view)
    local x, y = (view or c:shown_view()):to_screen(el.x + el.width / 2, el.y + el.height / 2)
    x, y = math.floor(x), math.floor(y)
    if x < 0 or y < 0 or x >= c.sw or y >= c.sh then
        return false
    end
    local p = c.canvas_bb:getPixel(x, y):getColorRGB32()
    return p.r == 0x80 and p.g == 0x80 and p.b == 0x80
end

-- Each drag or zoom frame that changed while `fn` runs: { stretched,
-- outlines, off, budget, equal, grey, box, why } from the gesture record
-- (images.lua), where off says stretching had stopped after the frame,
-- equal that the canvas buffer and the screen matched a rough full render
-- of the frame and grey counts the picture pixels in the drag band of the
-- screen. opts (optional): boxes, true when the frames should show the
-- boxes of a pan, or a function of the frame's number that says so; el,
-- a picture whose box the screen must show at its place in the frame
-- (box true, or false with why); panel, a copy of what the panel shows
-- (panel_model.lua), which must show the same box and no picture pixel.
local function frames_of(c, fn, opts)
    opts = opts or {}
    local out = {}
    local real = c.drag_frame
    c.drag_frame = function(self, ...)
        local before = self.images.stretching
        local off, painted = before and before.off, before and before.frames
        real(self, ...)
        local s = self.images.stretching
        if not s or (s == before and s.frames == painted) then
            -- Nothing changed: the frame was not painted.
            return
        end
        local boxes = opts.boxes
        if type(boxes) == "function" then
            boxes = boxes(#out + 1)
        end
        local ref = full_render(self, true, off, boxes)
        local top, band = self:drag_band()
        local f = { stretched = s.n, outlines = s.outlines, off = s.off, budget = s.budget,
            equal = differing(ref, self.canvas_bb, 0, top, self.sw, band) == 0
                and differing(ref, Env.Screen.bb, 0, top, self.sw, band) == 0,
            grey = picture_pixels(Env.Screen.bb, 0, top, self.sw, band) }
        if opts.el then
            local x, y, w, h = Env.screen_rect(self:shown_view(), opts.el)
            f.box, f.why = shows_box(Env.Screen.bb, x, y, w, h)
            if f.box and opts.panel then
                f.box, f.why = shows_box(opts.panel, x, y, w, h)
                local grey = picture_pixels(opts.panel, 0, top, self.sw, band)
                if f.box and grey > 0 then
                    f.box, f.why = false, string.format("%d picture pixels on the panel", grey)
                end
            end
        end
        out[#out + 1] = f
        ref:free()
    end
    local ok, err = pcall(fn)
    c.drag_frame = nil
    if not ok then
        error(err, 0)
    end
    return out
end

-- A two finger zoom about (300, 400) by `ratio`, in `steps` moves a tenth
-- of a second apart.
local function pinch(c, ratio, steps)
    local centre = { x = 300, y = 400 }
    c:onTouch()
    for i = 1, steps do
        Env.advance(0.1)
        local span = 100 * (1 + (ratio - 1) * i / steps)
        if ratio > 1 then
            c:onZoomMoveOut(nil, { span = span, start_span = 100, start_pos = centre, pos = centre })
        else
            c:onZoomMove(nil, { span = span, start_span = 100, start_pos = centre, pos = centre })
        end
    end
    local g = { span = 100 * ratio, start_span = 100, start_pos = centre, pos = centre }
    if ratio > 1 then
        c:onSpread(nil, g)
    else
        c:onPinch(nil, g)
    end
    Env.advance(1)
end

-- A one finger drag by (dx, dy) in `steps` moves 60 ms apart.
local function pan(c, dx, dy, steps)
    c:onTouch()
    for i = 1, steps do
        Env.advance(0.06)
        c:onPan(nil, { relative = { x = dx * i / steps, y = dy * i / steps } })
    end
    c:onPanRelease()
    Env.advance(1)
end

local function sum(frames, key)
    local n = 0
    for _, f in ipairs(frames) do
        n = n + (f[key] == true and 1 or f[key] or 0)
    end
    return n
end

plugin:new_note()
Env.tick()

T.case("a pinch shows the picture stretched from its copy and scales it once when the fingers lift", function()
    local c = canvas()
    local el = add_picture(c, 200, 300, 400, 420)
    local frames
    local during = scalings(c, function()
        frames = frames_of(c, function()
            local centre = { x = 300, y = 400 }
            c:onTouch()
            for i = 1, 8 do
                Env.advance(0.06)
                c:onZoomMoveOut(nil, { span = 100 + i * 12, start_span = 100, start_pos = centre, pos = centre })
                if c.gesture.frame_view and not c.gesture.frame_due then
                    T.truthy(shows_colour_at(c, el), "the picture shows in frame " .. i)
                end
            end
        end)
    end)
    T.truthy(#frames >= 2, "frames went out")
    T.eq(during, 0, "nothing scaled while the fingers move")
    T.eq(sum(frames, "outlines"), 0, "no outline")
    T.eq(sum(frames, "stretched"), #frames, "the picture is stretched in every frame")
    T.eq(sum(frames, "equal"), #frames, "every frame equals a rough full render")
    local lift = scalings(c, function()
        c:onSpread(nil, { span = 196, start_span = 100, start_pos = { x = 300, y = 400 }, pos = { x = 300, y = 400 } })
        Env.advance(1)
    end)
    T.eq(lift, 1, "scaled once at the lift")
    T.eq(sum(frames, "off"), 0, "no fallback")
    T.truthy(frames[1].budget > 0)
    shows_full_render(c, "after the pinch")
    c:on_button("home")
    Env.advance(1)
    Env.check_errors()
end)

-- Checks that every frame shows the box at the picture's moving place,
-- on the screen and on the panel, and no picture pixel anywhere.
local function all_boxes(frames, label)
    T.truthy(#frames >= 3, label .. ": frames went out")
    for i, f in ipairs(frames) do
        T.truthy(f.box, string.format("%s: frame %d shows the box: %s", label, i, tostring(f.why)))
        T.eq(f.grey, 0, string.format("%s: frame %d has no picture pixel", label, i))
        T.truthy(f.equal, string.format("%s: frame %d equals a full render with boxes", label, i))
    end
    T.eq(sum(frames, "stretched"), 0, label .. ": nothing stretched")
    T.eq(sum(frames, "outlines"), 0, label .. ": no outline")
end

T.case("a pan shows a box where the picture goes, with a finger and with the pen key", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    -- Ink under the picture, which the box hides as the picture does.
    Env.stroke({ 120, 330, 300, 360, 480, 330 })
    Env.advance(2)
    local el = add_picture(c, 150, 250, 450, 400)
    local m = Model.attach(Env, c)
    local ok, err = pcall(function()
        local frames
        local during = scalings(c, function()
            frames = frames_of(c, function()
                c:onTouch()
                for i = 1, 10 do
                    Env.advance(0.06)
                    c:onPan(nil, { relative = { x = -4 * i, y = -15 * i } })
                end
            end, { boxes = true, el = el, panel = m.panel })
        end)
        all_boxes(frames, "finger")
        T.eq(during, 0, "nothing scaled while the finger moves")
        local lift = scalings(c, function()
            c:onPanRelease()
            Env.advance(1)
        end)
        T.eq(lift, 0, "the lift draws the picture from its copy")
        T.truthy(shows_colour_at(c, el), "the picture shows again")
        shows_full_render(c, "after the finger pan")
        -- The pen with its pan key, back down.
        Env.input.stylus_highlighter_active = true
        frames = frames_of(c, function()
            Env.pen_down(300, 300)
            for i = 1, 12 do
                Env.advance(0.05)
                Env.pen_move(300 + 3 * i, 300 + 12 * i)
            end
        end, { boxes = true, el = el, panel = m.panel })
        T.eq(c.pen.mode, "pan")
        Env.pen_up(336, 444)
        Env.input.stylus_highlighter_active = false
        Env.advance(1)
        all_boxes(frames, "pen")
        T.truthy(shows_colour_at(c, el), "the picture shows again after the pen pan")
        shows_full_render(c, "after the pen pan")
        local ref = full_render(c, false)
        T.eq(differing(ref, m.panel, 0, 0, c.sw, c.sh), 0, "the panel shows the picture")
        ref:free()
        local v = m:collisions()
        T.eq(#v, 0, table.concat(v, "\n"))
    end)
    m:detach()
    if not ok then
        error(err, 0)
    end
    c:on_button("home")
    Env.advance(1)
    Env.check_errors()
end)

T.case("a pan at a new zoom shows boxes too, for pictures with a copy at the old zoom and without one", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local top = add_picture(c, 200, 300, 400, 420)
    -- One below the screen, drawn once at zoom 1 by a pan down and back.
    local below = add_picture(c, 200, 1000, 400, 1120)
    T.falsy(c.images.copies[below.id], "not drawn yet")
    pan(c, 0, -500, 8)
    T.truthy(c.images.copies[below.id], "drawn at the end of the pan")
    pan(c, 0, 500, 8)
    -- A third, never drawn.
    local never = add_picture(c, 200, 1500, 400, 1620)
    T.falsy(c.images.copies[never.id])
    c:on_button("zoom_in")
    Env.advance(1)
    T.truthy(c.images.copies[top.id].W ~= c.images.copies[below.id].W, "the copies have other sizes now")
    local frames
    local seen = {}
    local during = scalings(c, function()
        frames = frames_of(c, function()
            c:onTouch()
            for i = 1, 20 do
                Env.advance(0.1)
                c:onPan(nil, { relative = { x = 0, y = -1300 * i / 20 } })
                for _, el in ipairs({ below, never }) do
                    local x, y, w, h = Env.screen_rect(c:shown_view(), el)
                    if c.gesture.frame_view and y > 0 and y + h < c.sh and shows_box(Env.Screen.bb, x, y, w, h) then
                        seen[el.id] = true
                    end
                end
            end
        end, { boxes = true })
    end)
    T.eq(during, 0, "nothing scaled while the finger moves")
    T.eq(sum(frames, "stretched"), 0, "nothing stretched")
    T.eq(sum(frames, "outlines"), 0, "no outline")
    T.eq(sum(frames, "grey"), 0, "no picture pixel in any frame")
    T.eq(sum(frames, "equal"), #frames, "every frame equals a rough full render with boxes")
    T.truthy(seen[below.id], "the picture with a copy at the old zoom showed as a box")
    T.truthy(seen[never.id], "the picture never drawn showed as a box")
    local lift = scalings(c, function()
        c:onPanRelease()
        Env.advance(1)
    end)
    T.truthy(lift >= 1, "scaled at the lift")
    shows_full_render(c, "after the zoomed pan")
    c:on_button("home")
    Env.advance(1)
    Env.check_errors()
end)

T.case("a pan that turns into a pinch shows the pictures from the pinch's first frame", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local el = add_picture(c, 200, 300, 400, 420)
    local centre = { x = 300, y = 400 }
    local frames = frames_of(c, function()
        c:onTouch()
        for i = 1, 8 do
            Env.advance(0.1)
            c:onPan(nil, { relative = { x = 0, y = -6 * i } })
        end
        -- A second finger: the pan goes on as a pinch.
        for i = 1, 8 do
            Env.advance(0.1)
            c:onZoomMoveOut(nil, { span = 100 + i * 8, start_span = 100, start_pos = centre, pos = centre })
        end
        -- The frame still due.
        Env.advance(0.3)
    end, { boxes = function() return c.gesture.zoom_start == nil end, el = el })
    local pans, pinches = 0, 0
    for i, f in ipairs(frames) do
        T.truthy(f.equal, "frame " .. i .. " equals a full render of its kind")
        if f.box then
            T.eq(pinches, 0, "no box after the pinch began")
            T.eq(f.grey, 0, "a box and no picture in frame " .. i)
            pans = pans + 1
        else
            T.eq(f.stretched, 1, "the picture stretched in frame " .. i)
            T.truthy(f.grey > 0, "the picture shows in frame " .. i)
            pinches = pinches + 1
        end
    end
    T.truthy(pans >= 2, "the pan showed boxes")
    T.truthy(pinches >= 2, "the pinch showed the picture")
    c:onSpread(nil, { span = 164, start_span = 100, start_pos = centre, pos = centre })
    Env.advance(1)
    T.truthy(shows_colour_at(c, el), "the picture shows at the end")
    shows_full_render(c, "after the pan and pinch")
    c:on_button("home")
    Env.advance(1)
    Env.check_errors()
end)

T.case("with Safe painting a pinch draws the outline and a pan the box", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local el = add_picture(c, 200, 300, 400, 420)
    Raster.safe, Scroll.safe, Stretch.safe = true, true, true
    local ok, err = pcall(function()
        local frames = frames_of(c, function() pinch(c, 1.8, 8) end)
        T.truthy(#frames >= 2)
        T.eq(sum(frames, "stretched"), 0)
        T.eq(sum(frames, "outlines"), #frames)
        T.eq(sum(frames, "equal"), #frames)
        shows_full_render(c, "after the pinch with Safe painting")
        frames = frames_of(c, function() pan(c, -20, -60, 15) end, { boxes = true, el = el })
        all_boxes(frames, "pan with Safe painting")
        shows_full_render(c, "after the pan with Safe painting")
    end)
    Raster.safe, Scroll.safe, Stretch.safe = false, false, false
    if not ok then
        error(err, 0)
    end
    c:on_button("home")
    Env.advance(1)
    Env.check_errors()
end)

T.case("a frame that stretched longer than its budget leaves outlines for the rest of the gesture", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    add_picture(c, 200, 300, 400, 420)
    local images = c.images
    -- Every stretch takes a second.
    local t = 0
    images.clock = function()
        t = t + 0.5
        return t
    end
    local frames = frames_of(c, function() pinch(c, 1.8, 12) end)
    images.clock = os.clock
    T.truthy(#frames >= 3)
    T.eq(frames[1].stretched, 1)
    T.eq(frames[1].outlines, 0)
    for i = 2, #frames do
        T.eq(frames[i].stretched, 0, "frame " .. i)
        T.eq(frames[i].outlines, 1, "frame " .. i)
    end
    T.eq(sum(frames, "equal"), #frames)
    T.truthy(frames[1].budget > 0)
    T.eq(sum(frames, "off"), #frames, "stretching stopped in the first frame")
    shows_full_render(c, "after the pinch that fell back")
    -- The next gesture stretches again.
    frames = frames_of(c, function() pinch(c, 0.6, 8) end)
    T.eq(sum(frames, "outlines"), 0)
    T.eq(sum(frames, "stretched"), #frames)
    shows_full_render(c, "after the next pinch")
    c:on_button("home")
    Env.advance(1)
    Env.check_errors()
end)

-- The buffer types once, with the colour screen.
if not BB_TYPE then
    T.case("stretch.lua copies nearest neighbour on every buffer type a screen has", function()
        local types = { "BB8", "BB8A", "BBRGB16", "BBRGB24", "BBRGB32" }
        for _, name in ipairs(types) do
            local kind = Blitbuffer["TYPE_" .. name]
            local src = Blitbuffer.new(7, 5, kind)
            for y = 0, 4 do
                for x = 0, 6 do
                    src:setPixel(x, y, Blitbuffer.ColorRGB32(x * 36, y * 60, (x + y) * 20, 0xFF))
                end
            end
            local dst = Blitbuffer.new(24, 16, kind)
            dst:fill(Blitbuffer.COLOR_WHITE)
            local ref = Blitbuffer.new(24, 16, kind)
            ref:fill(Blitbuffer.COLOR_WHITE)
            T.truthy(Stretch.can(dst, src), name)
            -- src lands at (2.5, 1.25), each of its pixels 2 x 2.5 pixels.
            local fx, fy, kx, ky = 2.5, 1.25, 0.5, 0.4
            Stretch.blit(dst, 3, 2, 16, 13, src, fx, fy, kx, ky)
            for y = 2, 12 do
                for x = 3, 15 do
                    local sx = math.min(6, math.max(0, math.floor((x + 0.5 - fx) * kx)))
                    local sy = math.min(4, math.max(0, math.floor((y + 0.5 - fy) * ky)))
                    ref:setPixel(x, y, src:getPixel(sx, sy))
                end
            end
            T.eq(differing(ref, dst, 0, 0, 24, 16), 0, name .. ": every pixel")
            T.eq(dst:getPixel(2, 5):getColorRGB32().r, 0xFF, name .. ": left of the rect untouched")
            T.eq(dst:getPixel(16, 5):getColorRGB32().r, 0xFF, name .. ": right of the rect untouched")
            -- Another type, a rotated buffer or Safe painting: no.
            local other = Blitbuffer.new(24, 16, name == "BB8" and Blitbuffer.TYPE_BBRGB32 or Blitbuffer.TYPE_BB8)
            T.falsy(Stretch.can(other, src), name .. ": another type")
            dst:setRotation(1)
            T.falsy(Stretch.can(dst, src), name .. ": rotated")
            dst:setRotation(0)
            Stretch.safe = true
            T.falsy(Stretch.can(dst, src), name .. ": safe painting")
            Stretch.safe = false
            src:free()
            dst:free()
            ref:free()
            other:free()
        end
        T.falsy(Stretch.can(Blitbuffer.new(8, 8, Blitbuffer.TYPE_BB4), Blitbuffer.new(8, 8, Blitbuffer.TYPE_BB4)),
            "4 bit buffers draw the outline")
    end)
end

-- Colour.

-- The kinds of the updates the panel model saw from index `from` on, by
-- what sent them.
local function kinds_since(m, from, via)
    local out = {}
    for i = from, #m.updates do
        local u = m.updates[i]
        if not via or u.via == via then
            out[#out + 1] = u.kind
        end
    end
    return out
end

-- The colour kind, or on a grey Kobo the plain one.
local function colour(kind, plain)
    return BB_TYPE and plain or kind
end

local function last_kind(m, from, via)
    local list = kinds_since(m, from, via)
    return list[#list]
end

T.case("the colour clean refresh only where a picture or coloured ink shows", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local m = Model.attach(Env, c)
    local ok, err = pcall(function()
        local el = add_picture(c, 200, 120, 400, 240)
        -- Black ink well away from the picture: the plain clean refresh.
        local from = #m.updates + 1
        Env.stroke({ 150, 600, 250, 650, 350, 600 })
        Env.advance(2)
        T.eq(last_kind(m, from, "clean"), "glr16", "ink away from the picture")
        shows_full_render(c, "ink away from the picture")
        -- Ink across the picture: colour.
        from = #m.updates + 1
        Env.stroke({ 250, 160, 300, 200, 350, 160 })
        Env.advance(2)
        T.eq(last_kind(m, from, "clean"), colour("glrc16", "glr16"), "ink over the picture")
        -- Coloured ink away from the picture: colour.
        c.state.color = "#e03131"
        from = #m.updates + 1
        Env.stroke({ 150, 700, 250, 740, 350, 700 })
        Env.advance(2)
        T.eq(last_kind(m, from, "clean"), colour("glrc16", "glr16"), "coloured ink")
        c.state.color = "#1e1e1e"
        -- A pan that ends with the picture on screen: the colour flash of
        -- the Full setting, as the Refresh button sends it.
        from = #m.updates + 1
        pan(c, 0, 40, 4)
        T.eq(last_kind(m, from, "full"), colour("gcc16", "gc16"), "gesture end with the picture on screen")
        T.eq(#kinds_since(m, from, "clean"), 0, "a flash with the picture on screen")
        shows_full_render(c, "after a pan with the picture on screen")
        -- Scroll the picture and the coloured ink away: the gesture ends
        -- with the flash the setting asks for, in colour since the picture
        -- showed as it began. The next one, without colour at its start or
        -- end, with the plain flash.
        from = #m.updates + 1
        pan(c, 0, -900, 8)
        T.falsy(shows_colour_at(c, el), "the picture is off screen")
        T.eq(last_kind(m, from, "full"), colour("gcc16", "gc16"), "gesture end after the picture scrolled away")
        from = #m.updates + 1
        pan(c, 0, -40, 4)
        T.eq(last_kind(m, from, "full"), "gc16", "gesture end without the picture")
        shows_full_render(c, "after the picture scrolled away")
        -- Black ink right after that: plain.
        from = #m.updates + 1
        Env.stroke({ 150, 400, 250, 450, 350, 400 })
        Env.advance(2)
        T.eq(last_kind(m, from, "clean"), "glr16", "ink after the picture scrolled away")
        shows_full_render(c, "ink after the picture scrolled away")
        -- Refresh on the side bar flashes in colour only with the picture
        -- on screen.
        from = #m.updates + 1
        c:full_repaint("full")
        Env.advance(2)
        T.eq(last_kind(m, from, "full"), "gc16", "Refresh without the picture")
        pan(c, 0, 900, 8)
        from = #m.updates + 1
        c:full_repaint("full")
        Env.advance(2)
        T.eq(last_kind(m, from, "full"), colour("gcc16", "gc16"), "Refresh with the picture")
        shows_full_render(c, "after Refresh")
        local v = m:collisions()
        T.eq(#v, 0, table.concat(v, "\n"))
    end)
    m:detach()
    if not ok then
        error(err, 0)
    end
    c:on_button("home")
    Env.advance(1)
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
