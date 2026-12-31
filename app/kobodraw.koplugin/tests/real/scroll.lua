--[[
The page canvas from scroll mode, and the work on pages meanwhile, in the
real KOReader reader: run inside a real KOReader build started headless on
scroll.epub (tests/real/run.sh copies test.epub into a KOReader home of its
own).

Checks, in both ways of Notes beside a page: opened from the middle of a
page the canvas is on that page, with the reader's own pixels at the same
height; pages all over the book are drawn as in page mode; a pen stroke is kept; closed there, the reader is at the same
pixel, in scroll mode, its screen as it was (so no ink over it) and the
layout's name the same; closed on another page, the reader is at that
page's start; the place is saved while the canvas is open; with the book
set to pages meanwhile the reader is on the page shown. The worker fills in
the note, with the lines of its page as they are made in page mode, and the
pages with highlights are made while the book scrolls; the pen on the
scrolling page writes nothing and says why. With
Two Columns on, which scroll mode does not show, all of it works too and
nothing is laid out again. Logs what one trip to a page costs.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local time = require("ui/time")

local T = D.T
local Screen = Device.screen
local note, wait, contact, key = D.note, D.wait, D.contact, D.key
local TOOL_PEN = D.TOOL_PEN

-- Pages well inside a chapter, one for each way of the setting (the ink of
-- the one is not on the other), and one with a highlight, never opened.
local PAGES, OTHER = { page = 12, column = 15 }, 20
local PAGE = PAGES.page

local function main(ui)
    local SW, SH = Screen:getWidth(), Screen:getHeight()
    local plugin = ui.kobodraw
    local Canvas = require("kobodraw.canvas_widget")
    local FlowingPage = require("kobodraw.flowing_page")
    local Highlights = require("kobodraw.highlights")
    local Messages = require("kobodraw.messages")
    local PageLines = require("kobodraw.page_lines")
    local PageNotes = require("kobodraw.page_notes")
    local settings, store = plugin.shared.settings, plugin.shared.store
    local cre = ui.document._document
    local layout = FlowingPage.layout(ui.document)
    local book = plugin:open_book()

    -- Where the pages start, read in page mode.
    local starts = {}
    for n = 1, ui.document:getPageCount() do
        starts[n] = cre:getPageStartY(n)
    end
    -- Pages all over the book, as they are drawn in page mode.
    local function drawn(n)
        local bb = FlowingPage.bitmap(ui.document, n)
        local data = ffi.string(bb.data, tonumber(bb.stride) * bb:getHeight())
        bb:free()
        return data
    end
    local pages = {}
    for n = 1, #starts, 7 do
        pages[n] = drawn(n)
    end
    -- The lines of the pages written on and highlighted, pages of text, as
    -- they are made in page mode.
    local lines = {}
    for _, n in ipairs({ PAGES.page, PAGES.column, OTHER }) do
        lines[n] = assert(PageLines.of(ui.document, n), "page " .. n .. " is no page of text")
    end
    local function here()
        return { cre:getCurrentPos(), ui.rolling.current_pos, ui.view.view_mode,
            cre:getPageStartY(PAGE), FlowingPage.layout(ui.document) }
    end
    local function at(pos)
        return { pos, pos, "scroll", -1, layout }
    end
    local function go(pos)
        ui.rolling:_gotoPos(pos)
        wait(0.3)
    end
    local function screen()
        UIManager:setDirty(ui, "full")
        return D.grab()
    end

    ui:handleEvent(Event:new("SetViewMode", "scroll"))
    wait(1)
    D.clear_popups(ui)
    local POS = starts[PAGE] + 500

    for _, kind in ipairs({ "page", "column" }) do
        local PAGE = PAGES[kind]
        local POS = starts[PAGE] + 500
        T.case(kind .. ": a pen swipe in the middle of a page opens that page where the reader has it; a stroke is kept; closing gives the same pixel", function()
            settings:set("page_notes", kind)
            go(POS)
            T.same(here(), at(POS))
            local before = screen()
            contact(TOOL_PEN, 1, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
            wait(1.5)
            local c = Canvas.current()
            T.eq(c and c.note.page.n, PAGE, "the page")
            local now = D.grab()
            local top, x = D.below_toolbar(c), math.floor(SW * 2 / 3 + 0.5)
            -- The strip of the page left of the canvas, down to its end.
            local bottom = math.min(starts[PAGE + 1] - POS, SH - 80)
            T.eq(D.differ(now, 0, top, before, x, top, SW - x - 2, bottom - top), 0, "not the reader's pixels")
            T.truthy(D.dark(now, 0, top, SW - x - 2, bottom - top) > 1000, "no text")
            now:free()
            D.shot("scroll-" .. kind .. "-canvas")
            local id, had = c.note.id, #c.note.elements
            contact(TOOL_PEN, 1, SW * 0.05, SH * 0.45, SW * 0.6, SH * 0.5, 12)
            wait(1)
            c:onClose()
            wait(0.5)
            T.same(here(), at(POS), "not where it was")
            local after = screen()
            T.eq(D.differ(after, 0, 0, before, 0, 0, SW, SH), 0, "the reader's screen changed")
            after:free()
            before:free()
            T.eq(#store:load(id).elements, had + 1, "the stroke")
            wait(PageNotes.PICTURE_WAIT * 3)
            local saved = store:load(id)
            T.same(saved.page.lines, lines[PAGE], "not the lines of the page")
            T.truthy(saved.page.anchor, "no place in the text")
            T.truthy(saved.elements[had + 1].customData, "no word of the ink")
            T.same(here(), at(POS))
        end)

        T.case(kind .. ": closed on another page the reader is at its start, also when KOReader saves meanwhile", function()
            go(POS)
            plugin:draw_on_page()
            wait(1)
            local c = Canvas.current()
            local shown = c:shown_page()
            key("RPgFwd")
            key("RPgFwd")
            wait(1)
            T.eq(c:shown_page(), shown + 2)
            UIManager:flushSettings()
            local saved = ui.doc_settings:readSetting("last_xpointer")
            T.eq(ui.document:getPageFromXPointer(saved), shown + 2, "the place saved")
            key("RPgFwd")
            wait(1)
            c:onClose()
            wait(0.5)
            T.same(here(), at(starts[shown + 3]))
            -- And back on the page it opened on.
            go(POS)
            plugin:draw_on_page()
            wait(1)
            c = Canvas.current()
            key("RPgFwd")
            wait(0.5)
            UIManager:flushSettings()
            key("RPgBack")
            wait(0.5)
            c:onClose()
            wait(0.5)
            T.same(here(), at(POS), "not the place it opened from")
        end)
    end

    T.case("the last line of a page at the top of the screen: one page at a time opens the page in the middle, the column the one at the top, both with the lines where the reader has them", function()
        for kind, page in pairs({ page = PAGE + 1, column = PAGE }) do
            settings:set("page_notes", kind)
            local pos = starts[PAGE + 1] - 60
            go(pos)
            local before = screen()
            plugin:draw_on_page()
            wait(1.5)
            local c = Canvas.current()
            T.eq(c and c.note.page.n, page, kind)
            local now = D.grab()
            local x = math.floor(SW * 2 / 3 + 0.5)
            -- The lines of the page in the middle, or the last line above it
            -- right of the toolbar's corner.
            local left, top, h = 0, D.below_toolbar(c), SH - 80 - D.below_toolbar(c)
            if kind == "column" then
                left, top, h = c.toolbar:corner_height(), 0, 59
            end
            T.eq(D.differ(now, left, top, before, x + left, top, SW - x - left - 2, h), 0, kind .. ": not the reader's pixels")
            T.truthy(D.dark(now, left, top, SW - x - left - 2, h) > 300, kind .. ": no text")
            now:free()
            before:free()
            local shown = c:shown_page()
            c:onClose()
            wait(0.5)
            T.same(here(), at(pos), kind .. ": not where it was")
            plugin:draw_on_page()
            wait(1)
            key("RPgFwd")
            wait(0.5)
            Canvas.current():onClose()
            wait(0.5)
            T.same(here(), at(starts[shown + 1]), kind .. ": not the page's start")
        end
        -- One page at a time: a pen swipe opens the page it started on, here
        -- the one that ends at the top of the screen.
        local was, pos = settings:get("page_notes"), starts[PAGE + 1] - 60
        settings:set("page_notes", "page")
        go(pos)
        contact(TOOL_PEN, 1, SW * 0.8, 30, SW * 0.2, 30)
        wait(1.5)
        local c = Canvas.current()
        T.eq(c and c.note.page.n, PAGE, "the page under the swipe")
        c:onClose()
        wait(0.5)
        T.same(here(), at(pos), "not where it was after the swipe")
        settings:set("page_notes", was)
    end)

    T.case("the book set to pages while the canvas is open: closed on the page it opened on, the reader shows that page", D.guarded(function()
        go(POS)
        plugin:draw_on_page()
        wait(1)
        local c = Canvas.current()
        local shown = c:shown_page()
        key("RPgFwd")
        wait(0.5)
        UIManager:flushSettings()
        ui:handleEvent(Event:new("SetViewMode", "page"))
        key("RPgBack")
        wait(0.5)
        T.eq(c:shown_page(), shown)
        c:onClose()
        wait(0.5)
        T.same({ ui.view.state.page, cre:getCurrentPage() }, { shown, shown })
    end, function()
        ui:handleEvent(Event:new("SetViewMode", "scroll"))
        wait(1)
        D.clear_popups(ui)
    end))

    T.case("pages all over the book are drawn as in page mode, wherever the reader is", function()
        for _, pos in ipairs({ POS, starts[#starts] }) do
            go(pos)
            local was = here()
            for n, data in pairs(pages) do
                T.truthy(drawn(n) == data, "page " .. n .. " is another picture")
            end
            T.same(here(), was)
        end
    end)

    T.case("every page: at any place in it the canvas would open on it", function()
        for n = 1, #starts - 1 do
            for _, y in ipairs({ 0, 1, math.floor((starts[n + 1] - starts[n]) / 2) }) do
                cre:gotoPos(starts[n] + y)
                local page, top = FlowingPage.place_at(ui.document, 0)
                if starts[n + 1] > starts[n] + y then
                    T.eq(page, n, "at " .. y)
                    T.eq(top == 0, y == 0, string.format("page %d at %d: its top at %s", n, y, top))
                    -- The page in the middle of the screen, past every page
                    -- shorter than half of it.
                    local want = n
                    while starts[want + 1] and starts[want + 1] <= starts[n] + y + SH / 2 do
                        want = want + 1
                    end
                    T.eq((FlowingPage.place_at(ui.document, SH / 2)), want, "in the middle at " .. y)
                end
                T.eq(cre:getCurrentPos(), starts[n] + y)
            end
        end
        cre:gotoPos(POS)
        local t0 = time.monotonic()
        for _ = 1, 20 do
            FlowingPage.on_page(ui.document, PAGE, function() end)
        end
        note(string.format("a trip to a page and back in scroll mode: %.2f ms", time.to_s(time.monotonic() - t0) * 50))
    end)

    T.case("a highlight made while the book scrolls gets its page note with the page's lines, though that page was never opened", function()
        go(POS)
        local size = FlowingPage.size()
        local found
        for y = SH * 0.4, SH * 0.6, 5 do
            found = found or Highlights.find(ui, { n = OTHER, w = size.w, h = size.h }, { SW * 0.4 }, { y }, 1)
        end
        T.truthy(found, "no word there")
        ui.highlight.selected_text = { text = found.text, pos0 = found.pos0, pos1 = found.pos1 }
        ui.highlight:saveHighlight()
        ui.highlight.selected_text = nil
        wait(5)
        local p = store:book_pages(book, layout)[OTHER]
        local n = p and store:load(p.id)
        T.truthy(n and Highlights.ids(n), "no note with the highlight")
        T.same(n and n.page.lines, lines[OTHER], "not the lines of the page")
        T.same(here(), at(POS))
    end)

    T.case("the pen on the scrolling page writes nothing and says why", D.guarded(function()
        settings:set("pen_on_page", true)
        plugin:pen_settings_changed()
        go(POS)
        local id = store:book_pages(book, layout)[PAGE].id
        local had = #store:load(id).elements
        contact(TOOL_PEN, 1, SW * 0.3, SH * 0.4, SW * 0.5, SH * 0.42)
        wait(1)
        local stack = UIManager._window_stack
        T.eq(stack[#stack].widget.text, Messages.page_ink_unready(true), "not said")
        D.clear_popups(ui)
        wait(3)
        T.eq(#store:load(id).elements, had)
    end, function()
        settings:set("pen_on_page", false)
        plugin:pen_settings_changed()
        D.clear_popups(ui)
    end))

    T.case("Two Columns on: scroll mode shows one, and all works as before", D.guarded(function()
        ui:handleEvent(Event:new("SetVisiblePages", 2))
        wait(1)
        D.clear_popups(ui)
        go(POS)
        T.same(here(), at(POS))
        local t0 = time.monotonic()
        plugin:draw_on_page()
        note(string.format("opened in %.1f ms", time.to_s(time.monotonic() - t0) * 1000))
        wait(1)
        local c = Canvas.current()
        T.eq(c and c.note.page.n, PAGE)
        c:onClose()
        wait(1)
        T.same(here(), at(POS))
        ui:handleEvent(Event:new("SetViewMode", "page"))
        wait(1)
        T.eq(ui.document:getVisiblePageCount(), 2, "KOReader's two columns are lost")
    end, function()
        ui:handleEvent(Event:new("SetVisiblePages", 1))
        ui:handleEvent(Event:new("SetViewMode", "page"))
        wait(1)
        D.clear_popups(ui)
    end))

    T.case("nothing was logged as an error by the plugin", function()
        T.same(D.plugin_errors(), {})
    end)
end

D.run("scroll.lua", PAGE, main)
