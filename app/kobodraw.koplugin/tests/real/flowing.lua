--[[
Notes beside a page of a flowing book (flowing_page.lua) in the real
KOReader reader: run inside a real KOReader build started headless on
test.epub (make_epub.lua; tests/real/run.sh writes it and installs the
plugin and a user patch that loads this file). It drives the real
ReaderUI, crengine, the real Input path and the plugin (drive.lua), then
quits with status 0 when every check passed. Screenshots go to
$KOBODRAW_REAL_OUT.

Checks: the page under the canvas is the reader's own page pixel for
pixel at zoom 1; a pen swipe opens the note and a finger swipe turns the
page; ink shows over the page in the reader; the page keys in both ways of
the setting; after a layout change the old ink is not drawn, its note
opens on the picture of its page and a new note of the same page number
is a note of its own, and once the old layout is back its ink is drawn
again; scroll mode and a book being laid out again open nothing and say
why. Times of opening the canvas are logged (run.sh's reader.lua logs the
same for a PDF).
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local time = require("ui/time")

local T = D.T
local Screen = Device.screen
local note, shot, wait, contact, key = D.note, D.shot, D.wait, D.contact, D.key
local TOOL_FINGER, TOOL_PEN = D.TOOL_FINGER, D.TOOL_PEN

-- The page the runs start on: well inside the book, away from a chapter
-- start.
local START = 12

local function cur_ui()
    return require("apps/reader/readerui").instance
end

-- The screen as the reader shows it now, repainted whole.
local function grab(ui)
    UIManager:setDirty(ui, "full")
    return D.grab()
end

-- Pixels that differ at all between a rect of a at (ax, ay) and of b at
-- (bx, by).
local function exact_diff(a, ax, ay, b, bx, by, w, h)
    local n = 0
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local p = a:getPixel(ax + x, ay + y):getColorRGB32()
            local q = b:getPixel(bx + x, by + y):getColorRGB32()
            if p.r ~= q.r or p.g ~= q.g or p.b ~= q.b then n = n + 1 end
        end
    end
    return n
end

local function ms(t0)
    return time.to_s(time.monotonic() - t0) * 1000
end

-- The InfoMessage over everything with this text, closed; true when one
-- showed.
local function told(text)
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if w.text == text then
            UIManager:close(w)
            return true
        end
    end
    return false
end

local function main(ui)
    local SW, SH = Screen:getWidth(), Screen:getHeight()
    local plugin = ui.kobodraw
    local Canvas = require("kobodraw.canvas_widget")
    local FlowingPage = require("kobodraw.flowing_page")
    local Messages = require("kobodraw.messages")
    local PageNotes = require("kobodraw.page_notes")
    local PageOverlay = require("kobodraw.page_overlay")
    local settings, store = plugin.shared.settings, plugin.shared.store
    local book = plugin:open_book()
    settings:set("page_notes", "page")
    -- Layout changes below render the whole book at once, in this ReaderUI;
    -- the last check turns KOReader's partial rerendering on again.
    ui.rolling.partial_rerendering = false
    ui.document:enablePartialRerendering(false)

    local function page_texts()
        local out = {}
        for i, it in ipairs(PageOverlay.page_items(plugin:page_notes_opts())) do out[i] = it.text end
        return out
    end

    -- The crengine page n by itself, the view's size, in the screen's type.
    local function page_alone(n)
        local bb = Blitbuffer.new(SW, SH, Screen.bb:getType())
        FlowingPage.draw(ui.document, n, bb)
        return bb
    end

    T.case("the plugin is set up in the reader of an EPUB: the overlay and the pen swipe zones", function()
        T.truthy(FlowingPage.is(ui.document), "not a crengine document")
        T.truthy(ui.view.view_modules[PageOverlay.NAME], "no overlay")
        T.eq(FlowingPage.unready(ui), nil, "page notes unready in page mode")
        note("layout:", FlowingPage.layout(ui.document))
    end)

    T.case("a finger swipe turns the page; a pen swipe opens the page canvas", function()
        local gs = contact(TOOL_FINGER, 0, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(0.5)
        T.eq(ui:getCurrentPage(), START + 1, "the finger swipe did not turn the page: " .. D.names(gs))
        T.eq(Canvas.current(), nil)
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
        contact(TOOL_PEN, 1, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(1)
        local c = Canvas.current()
        T.truthy(c and c.pages, "no page canvas")
        T.eq(c and c.note.page.n, START)
        if c then
            c:onClose()
            wait(1)
        end
        T.eq(ui:getCurrentPage(), START, "the reader moved")
    end)

    local before = grab(ui)
    local c
    T.case("the page under the canvas is the reader's page pixel for pixel, at zoom 1", function()
        local cre = ui.document._document
        local pos = cre:getCurrentPos()
        c = D.time_open(plugin, "an EPUB page")
        T.eq(cre:getCurrentPos(), pos, "crengine moved")
        T.truthy(c and c.backdrop, "no canvas with the page")
        T.eq(c.view.scale, 1, "not at zoom 1")
        local sx, sy, W, H = c.backdrop:screen_rect(c:shown_view())
        T.same({ sx, sy, W, H }, { math.floor(-SW * 2 / 3 + 0.5), 0, SW, SH }, "the page is not the view slid aside")
        -- The strip of the page on screen, below the corner column, left
        -- of the page's edge line and above the reader's footer.
        local now = D.grab()
        local top, w = D.below_toolbar(c), sx + W - 1
        local h = SH - 80 - top
        local n = exact_diff(now, 0, top, before, -sx, top, w, h)
        note(string.format("%dx%d pixels of the page compared with the reader's: %d differ", w, h, n))
        T.eq(n, 0, "the page under the canvas differs from the reader's")
        now:free()
    end)

    local page_with_ink = START
    local first_id
    T.case("pen strokes go into the note; the page keys turn and come back", function()
        local n0 = #c.note.elements
        contact(TOOL_PEN, 1, SW * 0.05, SH * 0.45, SW * 0.28, SH * 0.55, 12)
        wait(1)
        contact(TOOL_PEN, 1, SW * 0.5, SH * 0.3, SW * 0.9, SH * 0.35, 12)
        wait(1)
        T.eq(#c.note.elements, n0 + 2, "the strokes are not in the note")
        first_id = c.note.id
        shot("flowing-01-canvas-ink")
        key("RPgFwd")
        wait(1)
        T.eq(c.note.page.n, START + 1, "RPgFwd did not turn")
        local now = D.grab()
        local fresh = page_alone(START + 1)
        local top = D.below_toolbar(c)
        T.eq(exact_diff(now, 0, top, fresh, -math.floor(-SW * 2 / 3 + 0.5), top, math.floor(SW / 3) - 2, SH - 80 - top), 0,
            "the next page is not crengine's page")
        now:free()
        fresh:free()
        key("RPgBack")
        wait(1)
        T.eq(c.note.page.n, START)
        T.eq(c.note.id, first_id)
        T.eq(ui:getCurrentPage(), START, "the reader moved")
    end)

    T.case("closing shows the reader with the ink over the page; the picture of the page is written after", function()
        c:onClose()
        wait(0.5)
        local after = grab(ui)
        shot("flowing-02-reader-ink")
        local dx = math.floor(SW * 2 / 3 + 0.5)
        local rx, ry, rw, rh = math.floor(SW * 0.05) + dx, math.floor(SH * 0.45), math.floor(SW * 0.23), math.floor(SH * 0.1)
        local ink = D.dark(after, rx, ry, rw, rh) - D.dark(before, rx, ry, rw, rh)
        note("dark pixels added where the stroke is:", ink)
        T.truthy(ink > 200, "no ink over the page")
        after:free()
        local saved = store:load(first_id)
        T.eq(saved and saved.page.layout, FlowingPage.layout(ui.document), "the layout is not in the file")
        wait(PageNotes.PICTURE_WAIT * 3)
        saved = store:load(first_id)
        local pic = saved and saved.page.picture
        T.truthy(pic, "the note does not name the picture of its page")
        local path = pic and store:page_picture(saved)
        T.eq(path, pic and store:file_path(first_id, pic), "the picture is not in the note's pictures")
        local f = path and io.open(path, "rb")
        T.truthy(f, "no picture of the page")
        if f then
            note("picture of the page:", f:seek("end"), "bytes")
            f:close()
        end
        local t0 = time.monotonic()
        FlowingPage.write_picture(ui.document, START, os.getenv("KOBODRAW_REAL_OUT") .. "/picture-timing.png")
        note(string.format("writing the picture of a page: %.1f ms", ms(t0)))
    end)

    T.case("all pages on one canvas: the page keys move by one page, closing goes to the page in the middle", function()
        settings:set("page_notes", "column")
        PageNotes.open(plugin)
        wait(1.5)
        local cc = Canvas.current()
        T.truthy(cc and cc.column, "no column")
        T.eq(cc:middle_page(), START)
        key("RPgFwd")
        wait(1.5)
        T.eq(cc:middle_page(), START + 1, "RPgFwd did not move by one page")
        shot("flowing-03-column")
        cc:onClose()
        wait(1)
        T.eq(ui:getCurrentPage(), START + 1, "the reader is not on the page in the middle")
        settings:set("page_notes", "page")
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
    end)

    local font = ui.document.configurable.font_size
    local first_layout = FlowingPage.layout(ui.document)
    T.case("another font size: the old ink is not drawn; its note is listed and opens on its picture", function()
        ui:handleEvent(Event:new("SetFontSize", font + 2))
        wait(0.5)
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
        note("layout now:", FlowingPage.layout(ui.document))
        T.truthy(FlowingPage.layout(ui.document) ~= first_layout, "the layout did not change")
        local now = grab(ui)
        local alone = page_alone(START)
        local n = exact_diff(now, 0, 0, alone, 0, 0, SW, SH - 80)
        note("pixels of the reader's page that are not crengine's own page:", n)
        T.eq(n, 0, "ink is drawn over a page of another layout")
        now:free()
        alone:free()
        local texts = page_texts()
        T.same(texts, { "p. " .. START .. " (other layout)" })
        local items = PageOverlay.page_items(plugin:page_notes_opts())
        items[1].callback()
        wait(1)
        local oc = Canvas.current()
        T.truthy(oc and oc.backdrop and oc.backdrop.picture, "not opened on its picture")
        T.eq(oc and oc.note.id, first_id)
        local now = D.grab()
        local text = D.dark(now, 0, D.below_toolbar(oc), math.floor(SW / 3) - 2, SH / 2)
        note("dark pixels of the picture on screen:", text)
        T.truthy(text > 5000, "the picture of the page does not show")
        now:free()
        shot("flowing-04-other-layout-on-picture")
        if oc then
            oc:onClose()
            wait(0.5)
        end
    end)

    local second_id
    T.case("a new note of the same page number under the new layout is a note of its own", function()
        PageNotes.open(plugin)
        wait(1)
        local nc = Canvas.current()
        T.truthy(nc and nc.pages, "no page canvas")
        T.truthy(nc.note.id ~= first_id, "the old note opened")
        T.eq(#nc.note.elements, 0)
        contact(TOOL_PEN, 1, SW * 0.05, SH * 0.2, SW * 0.28, SH * 0.25, 12)
        wait(1)
        second_id = nc.note.id
        nc:onClose()
        wait(1)
        T.same(page_texts(), { "p. " .. START, "p. " .. START .. " (other layout)" })
    end)

    T.case("back to the first font size: the first note's ink is drawn again, the second's is not", function()
        ui:handleEvent(Event:new("SetFontSize", font))
        wait(0.5)
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
        T.eq(FlowingPage.layout(ui.document), first_layout, "the layout did not come back")
        local now = grab(ui)
        local dx = math.floor(SW * 2 / 3 + 0.5)
        local rx, ry, rw, rh = math.floor(SW * 0.05) + dx, math.floor(SH * 0.45), math.floor(SW * 0.23), math.floor(SH * 0.1)
        T.truthy(D.dark(now, rx, ry, rw, rh) - D.dark(before, rx, ry, rw, rh) > 200, "the first ink is not back")
        local alone = page_alone(START)
        local sy = math.floor(SH * 0.2)
        T.eq(exact_diff(now, rx, sy, alone, rx, sy, rw, math.floor(SH * 0.05)), 0, "the second note's ink is drawn")
        now:free()
        alone:free()
        T.same(page_texts(), { "p. " .. START, "p. " .. START .. " (other layout)" })
        T.truthy(store:load(second_id), "the second note is gone")
    end)

    T.case("scroll mode: a pen swipe is the reader's; Draw on this page says why in a window and opens nothing", function()
        ui:handleEvent(Event:new("SetViewMode", "scroll"))
        wait(1)
        contact(TOOL_PEN, 1, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(1)
        T.eq(Canvas.current(), nil, "a canvas opened in scroll mode")
        plugin:draw_on_page()
        wait(0.5)
        T.eq(Canvas.current(), nil)
        local stack = UIManager._window_stack
        local dialog = stack[#stack].widget
        T.eq(dialog.title, Messages.page_notes_mode(), "the window does not say why")
        UIManager:close(dialog)
        wait(0.3)
        ui:handleEvent(Event:new("SetViewMode", "page"))
        wait(1)
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
    end)

    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)

    T.case("while KOReader lays the book out again (partial rerendering): no note opens, no ink is drawn", function()
        ui.rolling.partial_rerendering = true
        ui.document:enablePartialRerendering(true)
        ui:handleEvent(Event:new("SetFontSize", font + 1))
        wait(0.3)
        UIManager:forceRePaint()
        note("rendering state", tostring(ui.rolling.rendering_state), "delayed", tostring(ui.document:isRerenderingDelayed()))
        T.truthy(FlowingPage.unready(ui) == "rendering", "not seen as being laid out again")
        PageNotes.open(plugin)
        wait(0.2)
        T.eq(Canvas.current(), nil, "a canvas opened")
        T.truthy(told(Messages.page_notes_rendering()), "not told to wait")
        T.eq(#PageOverlay.places(ui.view, 0, 0), 0, "a page shows to the overlay")
        before:free()
    end)
end

D.run("flowing.lua", START, main)
