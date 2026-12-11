--[[
Smoke test of live ink, the lasso line and the eraser over a picture, on
the panel model of tests/panel_model.lua with colour on, as on the Libra
Colour. DU and A2 only drive pixels to black or white, so over a picture
they showed black and white boxes around the pen until the clean
refresh; the canvas sends those updates with AUTO instead, and only
those (canvas_widget.lua, send_over_pictures).

A stroke from empty paper across a picture and off again, with each live
ink refresh mode and dithering on and off: every live update over the
picture is AUTO straight to the driver, every one away from it the mode
chosen; the UI mode stays KOReader's "ui" refresh everywhere. The lasso
line the same. The eraser: the redraw of an erased stroke over the
picture is AUTO, of one away from it DU. With the direct AUTO refused by
the driver, KOReader's "ui" refresh. Each flow ends with the panel equal
to a full render and no update started over a running one. Run on its
own:

  luajit tests/smoke_ink_pictures.lua

SMOKE_VERBOSE=1 prints the timeline of every flow.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_ink_pictures.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Model = dofile(tests_dir .. "/panel_model.lua")

local plugin = KoboDraw:new{}
local settings = plugin.shared.settings
local verbose = os.getenv("SMOKE_VERBOSE")

-- The Libra Colour with colour on.
Env.Screen.isColorEnabled = function() return true end
Env.Device.hasKaleidoWfm = function() return true end

-- The owner's settings (picture speed test report of v0.10.0).
settings:set("cleanup_delay_ms", 30)
settings:set("cleanup_mode", "full")
settings:set("live_black", true)
settings:set("drag_refresh", "a2_fast")

-- What each live ink refresh mode sends away from a picture, in the
-- panel model: its kind and what sent it.
local MODES = {
    du = { kind = "du", via = "refreshFast" },
    a2 = { kind = "a2", via = "refreshA2" },
    a2_pen = { kind = "a2", via = "pen" },
    ui = { kind = "auto", via = "refreshUI" },
}

-- The picture's screen rect, off the 16 pixel grid the updates are
-- aligned to, so no update only touches its edge.
local PIC = { 205, 305, 395, 445 }

local function overlaps(u, x1, y1, x2, y2)
    return u.x < x2 and x1 < u.x + u.w and u.y < y2 and y1 < u.y + u.h
end

-- The screen rect a picture element shows at.
local function screen_box(c, el)
    local x1, y1 = c.view:to_screen(el.x, el.y)
    local x2, y2 = c.view:to_screen(el.x + el.width, el.y + el.height)
    return x1, y1, x2, y2
end

-- Opens a new note with a picture and the live ink refresh `mode`,
-- attaches the panel model and runs fn(c, m, el); then 3 s of quiet, no
-- update may have started over a running one and the panel must show a
-- full render.
local function with_picture(label, mode, dither, fn)
    settings:set("refresh_mode", mode)
    settings:set("live_dither", dither)
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    local m = Model.attach(Env, c)
    local ok, err = pcall(function()
        local el = Env.add_picture(c, PIC[1], PIC[2], PIC[3], PIC[4])
        Env.advance(3)
        m:collisions()
        m:mark()
        fn(c, m, el)
        Env.advance(3)
        Env.check_errors()
        local bad, live = m:collisions()
        if verbose or #bad > 0 or #live > 0 then
            io.write("    ", label, "\n      ", table.concat(m:timeline(), "\n      "), "\n")
        end
        T.eq(#bad, 0, label .. ": updates started over running ones:\n" .. table.concat(bad, "\n"))
        T.eq(#live, 0, label .. ": live ink started over other running updates:\n" .. table.concat(live, "\n"))
        local ref = Env.full_render(c)
        T.eq(Env.differing(ref, m.panel, 0, 0, c.sw, c.sh), 0, label .. ": the panel after 3 s of quiet")
        ref:free()
        Env.shows_full_render(c, label)
    end)
    m:detach()
    c:onClose()
    Env.tick()
    if not ok then
        error(err, 0)
    end
end

-- Checks the live updates since the model's mark: over the picture `el`
-- (none when nil) AUTO straight to the driver, away from it what `mode`
-- sends; at least one of each when `both`. Returns the counts over and
-- away.
local function check_live(label, m, c, el, mode, both)
    local x1, y1, x2, y2 = 0, 0, 0, 0
    if el then
        x1, y1, x2, y2 = screen_box(c, el)
    end
    local want = MODES[mode]
    local over, away = 0, 0
    for i = m.first, #m.updates do
        local u = m.updates[i]
        if u.live then
            local where = string.format("%s: live update %d,%d %dx%d", label, u.x, u.y, u.w, u.h)
            if mode ~= "ui" and overlaps(u, x1, y1, x2, y2) then
                over = over + 1
                T.eq(u.kind, "auto", where .. " over the picture")
                T.eq(u.via, "gentle", where .. " over the picture goes straight to the driver")
            else
                away = away + 1
                T.eq(u.kind, want.kind, where)
                T.eq(u.via, want.via, where)
            end
        end
    end
    if both then
        T.truthy(over > 0, label .. ": live updates over the picture")
        T.truthy(away > 0, label .. ": live updates away from the picture")
    end
    return over, away
end

-- A stroke from empty paper across the picture's middle and off again
-- (from x 100 to 500 when not given), with the pen lifted at the end.
local function across(y, from, to)
    local points = {}
    for x = from or 100, to or 500, 8 do
        points[#points + 1] = x
        points[#points + 1] = y + (x % 32 < 16 and 0 or 6)
    end
    Env.stroke(points, { after = 0 })
end

for _, mode in ipairs({ "du", "a2", "a2_pen", "ui" }) do
    for _, dither in ipairs({ true, false }) do
        local label = string.format("live ink %s, dither %s, across a picture", mode, dither and "on" or "off")
        T.case(label, function()
            with_picture(label, mode, dither, function(c, m, el)
                across(375)
                -- Recorded with the kind the clean refresh and the pacing
                -- wait for: auto apart from the toolbar's gentle.
                local kinds = {}
                for i = 1, #c.inflight.kind do
                    if not c.inflight.done[i] then
                        kinds[c.inflight.kind[i]] = true
                    end
                end
                if mode == "ui" then
                    T.truthy(kinds.gentle, label .. ": the UI mode's ink runs as gentle")
                    T.falsy(kinds.auto, label .. ": no auto kind in the UI mode")
                else
                    T.truthy(kinds.auto, label .. ": ink over the picture runs as auto")
                end
                check_live(label, m, c, el, mode, mode ~= "ui")
                -- The clean refresh after it is the colour one, as before.
                Env.advance(1)
                local clean
                for i = m.first, #m.updates do
                    if m.updates[i].via == "clean" then
                        clean = m.updates[i].kind
                    end
                end
                T.eq(clean, "glrc16", label .. ": the clean refresh")
            end)
        end)
    end
end

T.case("ink away from every picture keeps the mode chosen", function()
    with_picture("ink away from the picture", "du", true, function(c, m, el)
        across(600)
        local over, away = check_live("ink away from the picture", m, c, el, "du", false)
        T.eq(over, 0, "no live update over the picture")
        T.truthy(away > 0, "live updates sent")
    end)
end)

T.case("where the pictures are is taken again at each pen down: after a pan, a delete, undo, a new picture, a zoom",
    function()
        with_picture("pictures between strokes", "du", true, function(c, m, el)
            local function stroke_at(label, y, target, from, to)
                m:mark()
                across(y, from, to)
                Env.advance(2)
                return check_live(label, m, c, target, "du", false)
            end
            -- A finger drag moves the page and the picture 200 pixels down.
            c:onTouch()
            for i = 1, 5 do
                Env.advance(0.06)
                c:onPan(nil, { relative = { x = 0, y = 40 * i } })
            end
            c:onPanRelease()
            Env.advance(3)
            local _, y1, _, y2 = screen_box(c, el)
            T.truthy(math.abs(y1 - PIC[2] - 200) < 1, "the picture moved down: " .. y1)
            T.eq(stroke_at("where the picture was", 375, nil), 0, "no AUTO where the picture was")
            T.truthy(stroke_at("where the picture is", (y1 + y2) / 2, el) > 0, "AUTO where it is now")
            -- Selected with a loop round it and deleted.
            c:on_button("select")
            Env.stroke({ 180, y1 - 30, 420, y1 - 30, 420, y2 + 30, 180, y2 + 30, 180, y1 - 20 }, { after = 1 })
            T.truthy(c.selection, "the loop selected the picture")
            c:delete_selection()
            c:on_button("pen")
            Env.advance(2)
            T.eq(stroke_at("where the deleted picture was", (y1 + y2) / 2, nil), 0, "no AUTO after Delete")
            -- Undo takes the stroke, then the delete, back.
            c:on_button("undo")
            c:on_button("undo")
            Env.advance(2)
            T.truthy(stroke_at("after undo", (y1 + y2) / 2, el) > 0, "AUTO over the picture undo brought back")
            -- A picture that arrives below it.
            local new = Env.add_picture(c, 205, 665, 395, 765)
            Env.advance(1)
            T.truthy(stroke_at("over a new picture", 715, new) > 0, "AUTO over the new picture")
            -- Zoomed in, the first picture grows around the middle of the
            -- screen.
            c:on_button("zoom_in")
            Env.advance(3)
            local zx1, zy1, zx2, zy2 = screen_box(c, el)
            T.truthy(zx2 - zx1 > 200, "the picture grew: " .. (zx2 - zx1))
            local over, away = stroke_at("zoomed in", (math.max(zy1, 100) + math.min(zy2, 640)) / 2, el, 10, 590)
            T.truthy(over > 0 and away > 0, "AUTO over the zoomed picture, DU beside it")
        end)
    end)

T.case("the lasso line across a picture: AUTO over it, the mode chosen away from it", function()
    with_picture("lasso across a picture", "du", true, function(c, m, el)
        c:on_button("select")
        T.eq(c.state.tool, "select")
        Env.advance(1)
        m:mark()
        -- A loop that crosses the picture without going round it.
        Env.stroke({ 100, 520, 200, 440, 300, 380, 400, 440, 500, 520, 400, 600, 300, 640, 200, 600, 120, 540 },
            { after = 0 })
        T.falsy(c.selection, "nothing went round")
        check_live("lasso across a picture", m, c, el, "du", true)
    end)
end)

T.case("the eraser: the redraw over a picture is AUTO, away from it DU", function()
    with_picture("eraser over a picture", "du", true, function(c, m, el)
        local x1, y1, x2, y2 = screen_box(c, el)
        across(375)
        across(650)
        Env.advance(3)
        c:on_button("eraser")
        T.eq(c.state.tool, "eraser")
        Env.advance(1)
        local count = #c.note.elements
        m:mark()
        Env.stroke({ 300, 340, 302, 360, 304, 380, 306, 400 }, { after = 2 })
        Env.stroke({ 300, 620, 302, 640, 304, 660, 306, 680 }, { after = 0 })
        T.eq(#c.note.elements, count - 2, "both strokes erased")
        local over, away = 0, 0
        for i = m.first, #m.updates do
            local u = m.updates[i]
            if u.via ~= "clean" and u.via ~= "full" then
                local where = string.format("erased area %d,%d %dx%d", u.x, u.y, u.w, u.h)
                if overlaps(u, x1, y1, x2, y2) then
                    over = over + 1
                    T.eq(u.kind, "auto", where .. " over the picture")
                elseif overlaps(u, 0, 560, c.sw, 740) then
                    away = away + 1
                    T.eq(u.kind, "du", where .. " away from the picture")
                end
            end
        end
        T.truthy(over > 0, "an erased area over the picture was sent")
        T.truthy(away > 0, "an erased area away from the picture was sent")
        c:on_button("pen")
    end)
end)

T.case("the driver refuses the direct AUTO: KOReader's ui refresh from then on, one warning", function()
    with_picture("direct AUTO refused", "du", true, function(c, m, el)
        -- Refused only as ink over the picture sends it, dithered; the
        -- toolbar's gentle refresh still goes through.
        local tried = 0
        local real = m.hw.send_gentle
        m.hw.send_gentle = function(hw, x, y, w, h, dither)
            if dither then
                tried = tried + 1
                return false
            end
            return real(hw, x, y, w, h)
        end
        local warnings = #Env.warnings
        across(375)
        local x1, y1, x2, y2 = screen_box(c, el)
        local over = 0
        for i = m.first, #m.updates do
            local u = m.updates[i]
            if u.live and overlaps(u, x1, y1, x2, y2) then
                over = over + 1
                T.eq(u.kind, "auto")
                T.eq(u.via, "refreshUI")
            end
        end
        T.truthy(over > 1, "several live updates over the picture")
        T.eq(tried, 1, "the direct update was tried once")
        T.eq(#Env.warnings, warnings + 1, "one warning")
    end)
end)

os.exit(T.report() and 0 or 1)
