--[[
Pen writes on the page (page_ink.lua, a test version) in the real
KOReader reader, on a PDF and on an EPUB (KOBODRAW_INK=pdf or epub),
driven through the real input path (drive.lua). With the setting on (the
default, so this driver sets D.ink): no stroke changes nothing; a pen
stroke keeps no gesture for KOReader, shows at once, lands in the page's
note at the right page coordinates, and after the clean refresh the
screen is exactly the reader's own repaint; the ink shows after a full
repaint and after a page turn and back, where it belongs and nowhere
else; a finger swipe still turns the page, a resting palm does not; a page turn during a stroke
saves the stroke on its own page first. Then with the setting off (the
Draw book menu entry) a pen swipe opens the page canvas as before, with
the ink in it. Parentheses around words make a highlight and leave the
note; one alone and two bars stay ink. On the EPUB, scroll mode leaves the pen to the reader.
The EPUB has a web link among its identifiers, which the page's note
gets; the PDF has none and its note has no link.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
D.ink = true
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local T = D.T
local Screen = Device.screen
local note, shot, wait, contact, key = D.note, D.shot, D.wait, D.contact, D.key
local TOOL_FINGER, TOOL_PEN = D.TOOL_FINGER, D.TOOL_PEN
local kind = os.getenv("KOBODRAW_INK") or "pdf"

local START = kind == "epub" and 12 or 2

local function count(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

local function main(ui)
    local SW, SH = Screen:getWidth(), Screen:getHeight()
    local plugin = ui.kobodraw
    local Canvas = require("kobodraw.canvas_widget")
    local FlowingPage = require("kobodraw.flowing_page")
    local Messages = require("kobodraw.messages")
    local PageNotes = require("kobodraw.page_notes")
    local PageOverlay = require("kobodraw.page_overlay")
    local PagePoint = require("kobodraw.page_point")
    local settings, store = plugin.shared.settings, plugin.shared.store
    settings:set("page_notes", "page")
    if kind == "pdf" then
        ui:handleEvent(Event:new("SetZoomMode", "pagewidth"))
        wait(1)
        D.clear_popups(ui)
        wait(0.5)
    end
    local book = plugin:open_book()
    local layout = FlowingPage.layout(ui.document)
    local overlay = ui.view.view_modules[PageOverlay.NAME]
    local function pages()
        return store:book_pages(book, layout)
    end
    local function place_of(n)
        for _, pl in ipairs(PageOverlay.places(ui.view, 0, 0)) do
            if pl.page == n then return pl end
        end
    end
    local function native_w(n)
        return FlowingPage.is(ui.document) and FlowingPage.size().w or ui.document:getNativePageDimensions(n).w
    end
    -- A stroke across the middle of the page shown, as points { x, y }.
    local function path_on(pl, y, steps)
        local path = {}
        for i = 0, steps do
            path[#path + 1] = { math.floor(pl.x + pl.w * (0.3 + 0.3 * i / steps)), math.floor(y + 30 * math.sin(i)) }
        end
        return path
    end

    -- How many points of a pen path the stored ink covers on the screen
    -- now: the reader repainted with and without the overlay, compared
    -- around each point where the pen was.
    local function ink_under(path)
        overlay.failed = true
        UIManager:setDirty(ui, "full")
        local without = D.grab()
        overlay.failed = false
        UIManager:setDirty(ui, "full")
        local with = D.grab()
        local n = 0
        for _, p in ipairs(path) do
            if D.differ(with, p[1] - 3, p[2] - 3, without, p[1] - 3, p[2] - 3, 7, 7) > 0 then n = n + 1 end
        end
        with:free()
        without:free()
        return n
    end

    T.case("on by default: the reader's pen callback is in, and the overlay", function()
        T.truthy(settings:get("pen_on_page"))
        T.truthy(PageNotes.ink_on(plugin))
        T.truthy(D.input.stylus_callback ~= nil, "no stylus callback")
        T.truthy(overlay, "no overlay")
        T.eq(ui:getCurrentPage(), START)
    end)

    T.case("without a stroke nothing changes: no note, nothing held", function()
        wait(2.5)
        T.eq(count(pages()), 0, "a page note exists")
        T.eq(next(overlay.held), nil)
    end)

    local pl = place_of(START)
    local path = path_on(pl, SH * 0.45, 12)
    T.case("a pen stroke on the page: no gesture for KOReader, at once on the screen, in the page's note in page units", function()
        local gs = D.stroke_path(TOOL_PEN, 1, path)
        T.eq(D.names(gs), "", "KOReader saw gestures")
        local mid = path[7]
        T.truthy(D.dark(Screen.bb, mid[1] - 3, mid[2] - 3, 7, 7) > 0, "no live ink under the pen")
        wait(0.2)
        shot("ink-" .. kind .. "-live")
        T.eq(ui:getCurrentPage(), START, "the reader moved")
        wait(3.5)
        local listed = pages()[START]
        T.truthy(listed, "no page note on disk")
        local n = store:load(listed.id)
        T.eq(n.page.n, START)
        T.eq(ui.doc_settings:readSetting("doc_props").identifiers,
            kind == "epub" and "kobodraw-epub-spike\nsomeapp:https://example.org/a?b=1&c=2\nurn:isbn:123" or nil)
        T.eq(n.book.link, kind == "epub" and "https://example.org/a?b=1&c=2" or nil)
        T.eq(#n.elements, 1)
        local el = n.elements[1]
        local px, py = PagePoint.view(pl, native_w(START), n.page):to_canvas(path[1][1], path[1][2])
        local qx, qy = PagePoint.view(pl, native_w(START), n.page):to_canvas(path[#path][1], path[#path][2])
        note("first point in page units:", el.x, el.y, "want", px, py, "; page", n.page.w, "x", n.page.h)
        T.near(el.x, px, 1, "first point x")
        T.near(el.y, py, 1, "first point y")
        local last = el.points[#el.points]
        T.near(el.x + last[1], qx, 1, "last point x")
        T.near(el.y + last[2], qy, 1, "last point y")
        T.eq(next(overlay.held), nil, "the overlay still holds the note")
        T.eq(ink_under(path), #path, "the stored ink is not where the pen was")
    end)

    T.case("after the clean refresh the screen is exactly the reader's repaint: no ghost", function()
        local now = D.grab()
        UIManager:setDirty(ui, "full")
        local fresh = D.grab()
        local d = D.differ(now, 0, 0, fresh, 0, 0, SW, SH)
        note("share of pixels the clean refresh left different from a full repaint:", d)
        T.eq(d, 0, "the screen differs from the reader's repaint")
        now:free()
        fresh:free()
    end)

    -- Where the stored ink shows; on a PDF also that the overlay paints
    -- nothing anywhere else (D.check_overlay reads PDF page sizes).
    local function check_shown(label, file)
        T.eq(ink_under(path), #path, label .. ": the ink is not where the pen was")
        if kind == "pdf" then
            D.check_overlay(ui, label, file, { store:load(pages()[START].id) })
        else
            shot(file)
        end
    end

    T.case("the ink shows after a full repaint and after a page turn and back, where it belongs", function()
        check_shown("after the stroke", "ink-" .. kind .. "-repaint")
        key("RPgFwd")
        wait(1)
        T.eq(ui:getCurrentPage(), START + 1)
        T.eq(ink_under(path), 0, "the ink shows on the next page")
        key("RPgBack")
        wait(1)
        T.eq(ui:getCurrentPage(), START)
        check_shown("after a page turn and back", "ink-" .. kind .. "-back")
    end)

    T.case("a finger swipe still turns the page and writes nothing", function()
        local gs = contact(TOOL_FINGER, 0, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(0.5)
        T.eq(ui:getCurrentPage(), START + 1, "the finger swipe did not turn the page: " .. D.names(gs))
        T.eq(Canvas.current(), nil)
        T.eq(pages()[START + 1], nil, "a note of the next page")
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
        T.eq(#store:load(pages()[START].id).elements, 1)
    end)

    -- The hand rests in slot 0 while the pen writes in slot 1 and for two
    -- seconds after; then another part of it (slot 2) sweeps over the page
    -- as a swipe would, and the hand lifts.
    T.case("the palm turns no page and opens nothing, however long it rests after the pen; the next finger turns the page", function()
        local before = #store:load(pages()[START].id).elements
        local windows = #UIManager._window_stack
        local gs = D.contacts({
            { TOOL_FINGER, 0, D.line(SW * 0.7, SH * 0.6, SW * 0.7, SH * 0.6, 30) },
            { TOOL_PEN, 1, path_on(place_of(START), SH * 0.55, 10), 3 },
            { TOOL_FINGER, 2, D.line(SW * 0.8, SH * 0.7, SW * 0.2, SH * 0.7, 6), 18 },
        }, function(i)
            if i == 15 then wait(2) end
        end)
        wait(1)
        shot("ink-" .. kind .. "-palm")
        note("what KOReader made of the hand:", D.names(gs))
        T.truthy(D.names(gs):find("swipe"), "no swipe was made of it, so this shows nothing")
        T.eq(ui:getCurrentPage(), START, "the palm turned the page")
        T.eq(#UIManager._window_stack, windows, "the palm opened something")
        T.eq(ui.highlight.hold_pos, nil, "a word is still selected")
        wait(3)
        T.eq(#store:load(pages()[START].id).elements, before + 1, "the stroke written over the palm")
        contact(TOOL_FINGER, 0, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(0.5)
        T.eq(ui:getCurrentPage(), START + 1, "the finger after it did not turn the page")
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
    end)

    T.case("a page turn during a stroke: the stroke is saved on its own page first, the rest of the contact is no stroke", function()
        local p2 = path_on(place_of(START), SH * 0.6, 12)
        D.stroke_path(TOOL_PEN, 1, p2, function(i)
            if i == 5 then
                ui:handleEvent(Event:new("GotoPage", START + 1))
            end
        end)
        T.eq(#store:load(pages()[START].id).elements, 3, "the stroke is not on disk at once")
        wait(3.5)
        T.eq(pages()[START + 1], nil, "the rest of the contact made a note on the next page")
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
    end)

    T.case("off from the Draw book menu: a pen swipe opens the page canvas as before, with the ink", function()
        local entry = plugin:book_menu_items()[3]
        T.eq(entry.text, "Pen writes on the page")
        T.truthy(entry.checked_func())
        entry.callback()
        T.falsy(PageNotes.ink_on(plugin))
        T.falsy(settings:get("pen_on_page"))
        contact(TOOL_PEN, 1, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(1)
        local c = Canvas.current()
        T.truthy(c and c.pages, "no page canvas")
        T.eq(c and c.note.page.n, START)
        T.eq(c and #c.note.elements, 3, "the canvas lacks the ink")
        shot("ink-" .. kind .. "-canvas")
        if c then
            c:onClose()
            wait(1)
        end
        entry.callback()
        T.truthy(PageNotes.ink_on(plugin), "not on again")
    end)

    if kind == "pdf" then
        T.case("single page mode zoomed to the content width (page offset and scaled): a stroke lands at the right page point", function()
            ui:handleEvent(Event:new("SetScrollMode", false))
            wait(1)
            ui:handleEvent(Event:new("SetZoomMode", "contentwidth"))
            wait(1)
            D.clear_popups(ui)
            wait(0.5)
            local zpl = place_of(START)
            note("place:", zpl.zoom, zpl.ox, zpl.oy, zpl.x, zpl.y, zpl.w, zpl.h)
            local p3 = path_on(zpl, zpl.y + zpl.h * 0.3, 10)
            D.stroke_path(TOOL_PEN, 1, p3)
            T.truthy(PageNotes.flush_ink(plugin) == nil)
            local n = store:load(pages()[START].id)
            T.eq(#n.elements, 4)
            local el = n.elements[4]
            local px, py = PagePoint.view(zpl, native_w(START), n.page):to_canvas(p3[1][1], p3[1][2])
            note("first point in page units:", el.x, el.y, "want", px, py)
            T.near(el.x, px, 1, "first point x")
            T.near(el.y, py, 1, "first point y")
            wait(2)
            T.eq(ink_under(p3), #p3, "the stored ink is not where the pen was")
            D.check_overlay(ui, "zoomed to the content width", "ink-pdf-zoomed", { n })
            ui:handleEvent(Event:new("SetZoomMode", "pagewidth"))
            ui:handleEvent(Event:new("SetScrollMode", true))
            wait(1)
        end)
    end

    T.case("the pen as a highlighter: a stroke over words makes a KOReader highlight on the page and nothing in the note", function()
        if not PageNotes.ink_on(plugin) then
            settings:set("pen_on_page", true)
            plugin:pen_settings_changed()
        end
        ui:handleEvent(Event:new("GotoPage", START + 1))
        wait(1)
        settings:set("page_pen", "highlight")
        local before, list = #ui.annotation.annotations, pages()
        local had = list[START + 1] and #store:load(list[START + 1].id).elements or 0
        local pl = place_of(START + 1)
        local clean = D.grab()
        -- Down the page until a stroke meets text.
        local y
        for i = 3, 12 do
            y = math.floor(pl.y + math.min(pl.h, SH) * i / 16)
            D.stroke_path(TOOL_PEN, 1, { { math.floor(pl.x + pl.w * 0.3), y }, { math.floor(pl.x + pl.w * 0.45), y },
                { math.floor(pl.x + pl.w * 0.6), y } })
            wait(4)
            if #ui.annotation.annotations > before then break end
        end
        local item
        for _, a in ipairs(ui.annotation.annotations) do
            if a.drawer then item = a end
        end
        T.eq(#ui.annotation.annotations, before + 1, "no KOReader highlight")
        note("highlighted:", item and item.text, item and item.color)
        T.truthy(item and item.text and #item.text > 3)
        list = pages()
        local ink = 0
        for _, el in ipairs(list[START + 1] and store:load(list[START + 1].id).elements or {}) do
            if el.type == "freedraw" then ink = ink + 1 end
        end
        T.truthy(ink <= had, "the stroke went into the note")
        UIManager:setDirty(ui, "full")
        local now = D.grab()
        T.truthy(D.differ(now, pl.x, y - 30, clean, pl.x, y - 30, math.min(pl.w, SW), 60) > 0.02, "it does not show")
        shot("ink-highlight-" .. kind)
        now:free()
        clean:free()
        settings:set("page_pen", "write")
        ui:handleEvent(Event:new("GotoPage", START))
        wait(1)
    end)

    T.case("parentheses around words: a KOReader highlight, and the two strokes leave the note", function()
        local n = START + 2
        ui:handleEvent(Event:new("GotoPage", n))
        wait(1)
        D.clear_popups(ui)
        local page = { n = n }
        local size = FlowingPage.is(ui.document) and FlowingPage.size() or ui.document:getNativePageDimensions(n)
        page.w, page.h = size.w, size.h
        local text, open, shut, bar1, bar2 = D.parentheses(ui, page, PagePoint.view(place_of(n), size.w, page))
        local function ink()
            local listed, count = pages()[n], 0
            for _, el in ipairs(listed and store:load(listed.id).elements or {}) do
                if el.type == "freedraw" then count = count + 1 end
            end
            return count
        end
        local function write(path)
            D.stroke_path(TOOL_PEN, 1, path)
            wait(4)
        end
        local list = ui.annotation.annotations
        local before = #list
        write(bar1)
        write(bar2)
        T.eq(#list, before, "bars do nothing")
        T.eq(ink(), 2)
        write(shut)
        T.eq(#list, before, "one alone does nothing")
        T.eq(ink(), 3, "and stays")
        shot("ink-paren-one-" .. kind)
        write(open)
        shot("ink-paren-" .. kind)
        T.eq(#list, before + 1, "no highlight")
        local made
        for _, a in ipairs(list) do
            if a.text == text then made = a end
        end
        T.truthy(made and made.drawer, "not the words between them: " .. tostring(list[#list].text))
        T.eq(ink(), 2, "the two strokes are still in the note")
        local now = D.grab()
        UIManager:setDirty(ui, "full")
        local fresh = D.grab()
        T.eq(D.differ(now, 0, 0, fresh, 0, 0, SW, SH), 0, "the strokes left a ghost")
        now:free()
        fresh:free()
        ui:handleEvent(Event:new("GotoPage", START))
        wait(1)
    end)

    if kind == "epub" then
        T.case("scroll mode: said once, the pen is the reader's, nothing written", function()
            ui:handleEvent(Event:new("SetViewMode", "scroll"))
            wait(1.5)
            local before = #store:load(pages()[START].id).elements
            D.stroke_path(TOOL_PEN, 1, path_on({ x = 0, w = SW }, SH * 0.5, 8))
            wait(0.5)
            local said
            for i = #UIManager._window_stack, 1, -1 do
                local w = UIManager._window_stack[i].widget
                if w.text == Messages.page_ink_unready(true) then
                    said = true
                    UIManager:close(w)
                end
            end
            T.truthy(said, "not said")
            wait(3)
            T.eq(#store:load(pages()[START].id).elements, before)
            ui:handleEvent(Event:new("SetViewMode", "page"))
            wait(1.5)
        end)
    end

    T.case("no plugin errors were logged", function()
        T.same(D.plugin_errors(), {})
    end)
end

D.run("page_ink.lua (" .. kind .. ")", START, main)
