--[[
Page notes in the real KOReader reader: run inside a real KOReader build
started headless on a PDF (tests/real/run.sh installs the plugin and a
user patch that loads this file). It drives the real ReaderUI, the real
Input path and the plugin (drive.lua), then quits with status 0 when every
check passed. Screenshots of the screen buffer go to $KOBODRAW_REAL_OUT.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local T = D.T
local Screen = Device.screen
local input = D.input
local logged, note, shot, grab, clear_popups, wait = D.logged, D.note, D.shot, D.grab, D.clear_popups, D.wait
local stroke_path, contact, two, key, names = D.stroke_path, D.contact, D.two, D.key, D.names
local dark, differ, guarded = D.dark, D.differ, D.guarded
local TOOL_FINGER, TOOL_PEN = D.TOOL_FINGER, D.TOOL_PEN

local function main(ui)
    local SW, SH = Screen:getWidth(), Screen:getHeight()

    -- The page part a page canvas shows (below its toolbar) equals the
    -- same part of the page as the reader renders it.
    local function canvas_shows_page(c, w, h)
        local sx, sy, W, H = c.backdrop:screen_rect(c:shown_view())
        local top = D.below_toolbar(c)
        return D.screen_shows_page(ui, c.note.page.n, sx, sy, W, H, 0, top, w or SW, (h or SH) - top)
    end

    local plugin = ui and ui.kobodraw
    local Canvas, PageNotes, PageOverlay
    T.case("the plugin loads in the real reader without errors", function()
        T.truthy(ui and ui.document, "no reader with a document")
        T.truthy(plugin, "ui.kobodraw is missing: the plugin did not load")
        Canvas = require("kobodraw.canvas_widget")
        PageNotes = require("kobodraw.page_notes")
        PageOverlay = require("kobodraw.page_overlay")
        T.truthy(ui.view.view_modules[PageOverlay.NAME], "the page overlay is not a view module")
        for _, l in ipairs(logged) do
            if l:find("_meta.lua") then
                note("KOReader says:", l)
            else
                T.falsy(l:find("kobodraw") or l:find("traceback"), l)
            end
        end
    end)
    if not plugin then
        return
    end
    -- One page at a time: the setting's other way, in the same build as
    -- column.lua.
    plugin.shared.settings:set("page_notes", "page")
    shot("01-reader")

    T.case("the Draw menu builds with Draw on this page and Notes in this book", function()
        ui.menu:onShowMenu()
        wait(0.5)
        shot("02-menu")
        -- MenuSorter moves the entries into the tabs.
        local entry
        for _, tab in ipairs(ui.menu.tab_item_table or {}) do
            for _, item in ipairs(tab) do
                if item.text == "Draw" then entry = item end
            end
        end
        T.truthy(entry, "no Draw entry in the real main menu")
        local texts = {}
        for _, item in ipairs(entry.sub_item_table_func()) do
            texts[#texts + 1] = item.text or (item.text_func and item.text_func())
        end
        local all = table.concat(texts, " | ")
        T.truthy(all:find("Draw on this page", 1, true), all)
        T.truthy(all:find("Notes in this book", 1, true), all)
        ui.menu:onCloseReaderMenu()
        wait(0.5)
    end)

    -- What the pen rule saw: the swipe's time and the pen's last lift.
    local seen = {}
    local pen_swipe = PageNotes.pen_swipe
    PageNotes.pen_swipe = function(ges, lift)
        seen[#seen + 1] = { time = ges.time, lift = lift, direction = ges.direction }
        return pen_swipe(ges, lift)
    end

    -- Where our two zones (swipe, multiswipe) and the other zones of
    -- those gestures are: the last of ours, every other one, every id.
    local OURS = { [PageNotes.ZONE] = true, [PageNotes.ZONE .. "_multi"] = true }
    local function zone_order()
        local ours, n, ids, swipes = nil, 0, {}, {}
        for i, z in ipairs(ui._ordered_touch_zones) do
            local id = z.def.id
            ids[#ids + 1] = id
            if OURS[id] then
                ours, n = i, n + 1
            elseif z.def.ges == "swipe" or z.def.ges == "multiswipe" then
                swipes[#swipes + 1] = { id = id, at = i }
            end
        end
        return n == 2 and ours or nil, swipes, ids
    end

    T.case("the pen swipe zones stay first when the reader and the gestures plugin register their zones again", function()
        ui.paging:setupTouchZones()
        if ui.gestures then ui.gestures:initGesture() end
        ui.highlight:setupTouchZones()
        local ours, swipes = zone_order()
        note("after re-registering: the last of ours at", ours, "first other swipe or multiswipe zone at", swipes[1] and swipes[1].at)
        T.truthy(ours and swipes[1] and ours < swipes[1].at, "a swipe zone runs before the pen swipe zones")
    end)

    T.case("the pen swipe zones come before every real swipe and multiswipe zone", function()
        local ours, swipes, ids = zone_order()
        note("zones in order:", table.concat(ids, ", "))
        T.truthy(ours, "the pen swipe zones are not both registered")
        local wanted = {}
        for _, id in ipairs(PageNotes.OVERRIDES) do wanted[id] = true end
        local late, missing = {}, {}
        for _, s in ipairs(swipes) do
            if s.at < ours then late[#late + 1] = s.id .. " (" .. s.at .. ")" end
            if not wanted[s.id] then missing[#missing + 1] = s.id end
        end
        local present = {}
        for _, id in ipairs(ids) do present[id] = true end
        local absent = {}
        for _, id in ipairs(PageNotes.OVERRIDES) do
            if not present[id] then absent[#absent + 1] = id end
        end
        note("the last of ours at", ours, "; real swipe and multiswipe zones:", #swipes,
            "; not in OVERRIDES:", #missing > 0 and table.concat(missing, ", ") or "none",
            "; OVERRIDES not registered here:", #absent > 0 and table.concat(absent, ", ") or "none")
        T.eq(#late, 0, "swipe zones before ours: " .. table.concat(late, ", "))
        T.eq(#missing, 0, "swipe zones the OVERRIDES list misses")
    end)

    -- Which zone kept each swipe or multiswipe, which zones saw one, and
    -- the gestures the detector made.
    -- Zones registered again (the setting turned off and on) are wrapped
    -- again.
    local kept, reached = {}, {}
    local wrapped = setmetatable({}, { __mode = "k" })
    local function wrap_zones()
        for _, z in ipairs(ui._ordered_touch_zones) do
            if not wrapped[z] then
                wrapped[z] = true
                local handler, id = z.handler, z.def.id
                z.handler = function(ges)
                    local r = handler(ges)
                    if ges.ges == "swipe" or ges.ges == "multiswipe" then
                        reached[#reached + 1] = id
                        if r then kept[#kept + 1] = id end
                    end
                    return r
                end
            end
        end
    end
    wrap_zones()

    -- Zoom to page width, where a page fits the screen and a swipe turns it.
    ui:handleEvent(Event:new("SetZoomMode", "pagewidth"))
    wait(1)
    clear_popups(ui)
    wait(0.5)
    local start_page = ui:getCurrentPage()
    T.case("a finger swipe through the real input path turns the page and opens nothing", function()
        local gs = contact(TOOL_FINGER, 0, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(0.5)
        note("gestures:", names(gs), "; kept by", table.concat(kept, ", "))
        T.eq(Canvas.current(), nil, "a canvas opened")
        T.eq(ui:getCurrentPage(), start_page + 1, "the page did not turn")
        ui:handleEvent(Event:new("GotoPage", start_page))
        wait(0.5)
    end)

    T.case("Pen swipe opens the canvas off: no observer and no zones, a pen swipe turns the page; on again: both back", function()
        local item
        for _, group in ipairs(plugin:settings_menu()) do
            if group.text == "Notes and books" then
                for _, it in ipairs(group.sub_item_table_func()) do
                    if it.text == "Pen swipe opens the canvas" then item = it end
                end
            end
        end
        T.truthy(item, "no setting in Notes and books")
        item.callback()
        T.eq(input.stylus_callback, nil, "the observer is still installed")
        T.eq(zone_order(), nil, "the pen swipe zones are still registered")
        local gs = contact(TOOL_PEN, 1, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(0.5)
        note("gestures with the setting off:", names(gs))
        T.eq(Canvas.current(), nil, "a canvas opened")
        T.eq(ui:getCurrentPage(), start_page + 1, "the pen swipe did not turn the page")
        ui:handleEvent(Event:new("GotoPage", start_page))
        wait(0.5)
        item.callback()
        T.truthy(input.stylus_callback ~= nil, "no observer after turning it on again")
        local ours, swipes = zone_order()
        T.truthy(ours and swipes[1] and ours < swipes[1].at, "the pen swipe zones are not back first")
        wrap_zones()
    end)

    local reader_before = grab()
    local c
    T.case("a pen swipe through the real input path opens the page canvas; lift time equals ges.time", function()
        seen, kept = {}, {}
        local gs = contact(TOOL_PEN, 1, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(1)
        note("gestures:", names(gs), "; kept by", table.concat(kept, ", "),
            "; time", gs[#gs] and gs[#gs].time, "; pen rule saw", #seen, seen[1] and seen[1].time, seen[1] and seen[1].lift)
        T.truthy(seen[1], "the pen swipe zone never saw the swipe")
        T.eq(seen[1].lift, seen[1].time, "the observer's lift is not the swipe's time")
        c = Canvas.current()
        T.truthy(c and c.pages, "no page canvas opened")
        if c then
            c:onClose()
            wait(1)
            c = nil
        end
    end)

    T.case("PageNotes.open: the real page under the canvas at the reader's size and height, slid aside", function()
        c = D.time_open(plugin, "a PDF page")
        wait(1.5)
        T.truthy(c and c.pages and c.backdrop, "no page canvas with a page under it")
        shot("03-canvas-right")
        local place = PageOverlay.places(ui.view, 0, 0)[1]
        local native = ui.document:getNativePageDimensions(place.page)
        local page_w = math.floor(place.zoom * native.w + 0.5)
        local sx, sy, W, H = c.backdrop:screen_rect(c:shown_view())
        note(string.format("reader: page %d at zoom %.4f, origin (%.1f, %.1f), %d wide; canvas: page at (%d, %d) %dx%d, scale %.4f",
            place.page, place.zoom, place.ox, place.oy, page_w, sx, sy, W, H, c:shown_view().scale))
        T.truthy(math.abs(W - page_w) <= 1, "page width differs from the reader's")
        T.truthy(math.abs(sy - place.oy) <= 1, "page top differs from the reader's")
        T.truthy(math.abs(sx + W - SW / 3) <= 1, "the page's right edge is not at a third of the screen")
        local share = canvas_shows_page(c)
        T.truthy(share and share < 0.01, "the canvas does not show the page as the reader renders it")
        -- The strip of the page still on screen equals the reader's
        -- pixels of the same part of the page (away from the toolbar).
        local now = grab()
        local x0 = math.max(0, sx)
        local w = math.floor(SW / 3) - x0 - 4
        local y0 = math.max(sy, 0) + math.floor(SH * 0.25)
        local h = math.floor(SH * 0.4)
        share = differ(now, x0, y0, reader_before, x0 - sx + place.ox, y0 - sy + place.oy, w, h)
        note(string.format("strip %dx%d at (%d, %d): %.3f%% of pixels differ from the reader's", w, h, x0, y0, share * 100))
        T.truthy(share < 0.01, "the page under the canvas is not the reader's page")
        now:free()
    end)

    local stroke_page = c and c.note.page.n
    T.case("a pen stroke on the page through the real input path goes into the note", function()
        T.truthy(c, "no canvas")
        local n0 = #c.note.elements
        contact(TOOL_PEN, 1, SW * 0.05, SH * 0.45, SW * 0.28, SH * 0.55, 12)
        wait(1)
        T.eq(#c.note.elements, n0 + 1, "the stroke is not in the note")
        contact(TOOL_PEN, 1, SW * 0.5, SH * 0.3, SW * 0.9, SH * 0.35, 12)
        wait(1)
        T.eq(#c.note.elements, n0 + 2, "the stroke beside the page is not in the note")
        shot("04-canvas-ink")
    end)

    T.case("the page keys turn the canvas to the next page and back, the reader stays", function()
        T.truthy(c, "no canvas")
        key("RPgFwd")
        wait(1.5)
        T.eq(c.note.page.n, stroke_page + 1, "RPgFwd did not turn")
        T.eq(ui:getCurrentPage(), stroke_page, "the reader moved")
        shot("05-canvas-next-page")
        key("RPgBack")
        wait(1.5)
        T.eq(c.note.page.n, stroke_page, "RPgBack did not turn back")
        T.eq(#c.note.elements, 2, "the ink is not there after the turn back")
    end)

    T.case("closing shows the reader at the page with the ink over it and a flag", function()
        T.truthy(c, "no canvas")
        c:onClose()
        wait(1.5)
        T.eq(Canvas.current(), nil, "the canvas is still open")
        local after = grab()
        shot("06-reader-ink")
        local place = PageOverlay.places(ui.view, 0, 0)[1]
        T.eq(place.page, stroke_page)
        -- The stroke went from (0.05, 0.45) to (0.28, 0.55) of the screen
        -- in the canvas; in the reader the page is slid back.
        local dx = place.ox - c.backdrop:screen_rect(c:shown_view())
        local share = differ(after, 0, 0, reader_before, 0, 0, SW, SH)
        local ink = dark(after, math.floor(SW * 0.05 + dx), math.floor(SH * 0.45), math.floor(SW * 0.23), math.floor(SH * 0.1))
            - dark(reader_before, math.floor(SW * 0.05 + dx), math.floor(SH * 0.45), math.floor(SW * 0.23), math.floor(SH * 0.1))
        note(string.format("%.3f%% of the screen changed; %d more dark pixels where the stroke is (shift %.1f)", share * 100, ink, dx))
        T.truthy(ink > 50, "no ink over the page in the reader")
        after:free()
    end)

    local function back_to_page_mode()
        clear_popups(ui)
        if Canvas.current() then Canvas.current():onClose() end
        ui:handleEvent(Event:new("SetRotationMode", 0))
        ui:handleEvent(Event:new("SetScrollMode", false))
        ui:handleEvent(Event:new("SetZoomMode", "pagewidth"))
        ui:handleEvent(Event:new("GotoPage", stroke_page))
        wait(1.5)
        clear_popups(ui)
    end

    -- In continuous scroll mode, a pen stroke along path: the reader's page
    -- and its pan state after it, which zone kept it, and the canvas
    -- closed again. No scroll activation delay (KOReader's default when
    -- multiswipes and swipe menus are off, readerscrolling.lua).
    local function scroll_mode_stroke(path, zone)
        ui:handleEvent(Event:new("GotoPage", stroke_page))
        ui:handleEvent(Event:new("SetScrollMode", true))
        wait(1.5)
        clear_popups(ui)
        wait(0.5)
        local function at() return ui.view.page_states[1].page, ui.view.page_states[1].visible_area.y end
        local p0, y0 = at()
        local delay = ui.paging.scroll_activation_delay
        ui.paging.scroll_activation_delay = 0
        seen, kept = {}, {}
        local gs = stroke_path(TOOL_PEN, 1, path)
        wait(1.5)
        local p1, y1 = at()
        note("gestures:", names(gs), "; kept by", table.concat(kept, ", "),
            "; reader before", p0, y0, "after", p1, y1, "; paging _pan_started", tostring(ui.paging._pan_started),
            "; currently_scrolling", tostring(UIManager.currently_scrolling))
        local sc = Canvas.current()
        T.truthy(sc and sc.pages, "no page canvas")
        if sc then
            sc:onClose()
            wait(1)
        end
        ui.paging.scroll_activation_delay = delay
        local p2, y2 = at()
        note("after closing the canvas:", p2, y2)
        T.eq(kept[1], zone)
        T.falsy(ui.paging._pan_started, "the reader still thinks a pan is going on")
        T.falsy(UIManager.currently_scrolling, "UIManager still thinks the reader is scrolling")
        T.truthy(p2 == p0 and y2 == y0, "the pen moved the reader's page before the canvas opened")
    end

    -- 70 pixels up in one frame (past the pan threshold, short of the
    -- multiswipe threshold at 300 dpi), then 700 to the left: a swipe to
    -- the west whose first pan goes north.
    T.case("scroll mode: a pen swipe that starts with a small vertical move leaves the reader as it was", guarded(function()
        scroll_mode_stroke({ { 1000, 900 }, { 1000, 830 }, { 650, 830 }, { 300, 830 } }, PageNotes.ZONE)
    end, back_to_page_mode))

    -- 150 pixels up over three frames (past the multiswipe threshold),
    -- then 700 to the left: a multiswipe north then west, west overall.
    T.case("scroll mode: a pen stroke that drifts up, then goes left, opens the canvas and leaves the reader as it was", guarded(function()
        scroll_mode_stroke({ { 1000, 900 }, { 1000, 850 }, { 1000, 800 }, { 1000, 750 }, { 650, 750 }, { 300, 750 } },
            PageNotes.ZONE .. "_multi")
    end, back_to_page_mode))

    T.case("a finger multiswipe goes past the pen swipe zones to the gestures plugin", function()
        reached = {}
        local gs = stroke_path(TOOL_FINGER, 0, { { 1000, 900 }, { 1000, 850 }, { 1000, 800 }, { 1000, 750 }, { 650, 750 }, { 300, 750 } })
        wait(1)
        note("gestures:", names(gs), "; zones reached:", table.concat(reached, ", "))
        T.eq(Canvas.current(), nil, "a canvas opened")
        T.eq(reached[#reached], "multiswipe", "the gestures plugin's multiswipe zone did not get it")
        clear_popups(ui)
        wait(0.5)
    end)

    T.case("closing the canvas on the next page puts the reader there", function()
        ui:handleEvent(Event:new("GotoPage", stroke_page))
        wait(1)
        PageNotes.open(plugin)
        wait(1.5)
        local pc = Canvas.current()
        T.truthy(pc and pc.pages, "no page canvas")
        key("RPgFwd")
        wait(1.5)
        T.eq(pc.note.page.n, stroke_page + 1)
        pc:onClose()
        wait(1.5)
        T.eq(Canvas.current(), nil)
        T.eq(ui:getCurrentPage(), stroke_page + 1, "the reader is not on the page the canvas closed on")
        T.eq(plugin.shared.store:find_page(plugin:open_book(), stroke_page + 1), nil, "a page only looked at left a file")
        ui:handleEvent(Event:new("GotoPage", stroke_page))
        wait(1)
    end)

    T.case("the Book button under the corner arrows: a finger tap and a pen tap go back to the reader", function()
        -- The third cell of the corner column (Toolbar.CELL is 76).
        local bx, by = 38, 2 * 76 + 38
        for i, tool in ipairs({ TOOL_FINGER, TOOL_PEN }) do
            ui:handleEvent(Event:new("GotoPage", stroke_page))
            wait(1)
            PageNotes.open(plugin)
            wait(1.5)
            local pc = Canvas.current()
            T.truthy(pc and pc.pages, "no page canvas")
            T.eq(pc.toolbar:hit(bx, by, pc.state), "book", "no Book button under the arrows")
            key("RPgFwd")
            wait(1.5)
            if i == 1 then
                shot("06b-canvas-book-button")
            end
            contact(tool, tool == TOOL_PEN and 1 or 0, bx, by, bx, by, 1)
            wait(1.5)
            T.eq(Canvas.current(), nil, "the Book button did not close the canvas")
            T.eq(ui:getCurrentPage(), stroke_page + 1, "the reader is not on the page shown")
        end
        ui:handleEvent(Event:new("GotoPage", stroke_page))
        wait(1)
    end)

    -- The reader painted without and with the overlay: the pixels the ink
    -- changed must lie where the note's ink on the page belongs at the
    -- reader's current view (PageOverlay.layout), none elsewhere but the
    -- flags. The note is the one written above.
    local written = c and c.note
    local function check_overlay(label, file)
        return D.check_overlay(ui, label, file, { written })
    end

    T.case("single page mode at page width: the ink lands where it belongs", function()
        note("the reader started in", ui.view.page_scroll and "continuous scroll mode" or "single page mode")
        ui:handleEvent(Event:new("SetScrollMode", false))
        wait(1)
        T.falsy(ui.view.page_scroll, "scroll mode is still on")
        check_overlay("page width", "07-reader-pagewidth")
    end)

    T.case("continuous scroll mode, scrolled into the page: the ink lands where it belongs", guarded(function()
        ui:handleEvent(Event:new("SetScrollMode", true))
        wait(1)
        ui:handleEvent(Event:new("ScrollPanRel", 600))
        wait(1.5)
        clear_popups(ui)
        wait(0.5)
        T.truthy(ui.view.page_scroll, "scroll mode is not on")
        local places = check_overlay("scroll", "08-reader-scroll")
        T.truthy(#places >= 2, "only one page shows in scroll mode")
    end, back_to_page_mode))

    T.case("zoomed in (manual zoom 2): the ink lands where it belongs, the canvas opens at that scale", guarded(function()
        ui:handleEvent(Event:new("SetZoomPan", { kopt_zoom_factor = 2, zoom_mode = "manual" }))
        ui:handleEvent(Event:new("SetZoomMode", "manual"))
        wait(1.5)
        local places = check_overlay("manual zoom", "09-reader-zoomed")
        T.truthy(places[1].zoom > 1.5 * SW / ui.document:getNativePageDimensions(places[1].page).w, "not zoomed in")
        PageNotes.open(plugin, { side = "left" })
        wait(1.5)
        c = Canvas.current()
        T.truthy(c and c.pages, "no page canvas when zoomed in")
        shot("10-canvas-zoomed-left")
        local sx, sy, W = c.backdrop:screen_rect(c:shown_view())
        note(string.format("zoomed canvas: page at (%d, %d), %d wide; reader zoom %.3f", sx, sy, W, places[1].zoom))
        T.truthy(math.abs(sx - SW * 2 / 3) <= 1, "canvas on the left: the page's left edge is not at two thirds")
        T.truthy(math.abs(sy - places[1].oy) <= 1, "the page's top is not where the reader showed it")
        local share = canvas_shows_page(c)
        T.truthy(share and share < 0.01, "the canvas does not show the page as the reader renders it")
    end, back_to_page_mode))

    T.case("content width (a crop mode): the ink lands where it belongs", guarded(function()
        ui:handleEvent(Event:new("SetZoomMode", "contentwidth"))
        wait(1.5)
        check_overlay("content width", "11-reader-contentwidth")
    end, back_to_page_mode))

    T.case("landscape: the canvas opens at the reader's scale and the ink lands where it belongs", guarded(function()
        ui:handleEvent(Event:new("SetRotationMode", 1))
        wait(1.5)
        clear_popups(ui)
        ui:handleEvent(Event:new("SetZoomMode", "pagewidth"))
        wait(1.5)
        local LW, LH = Screen:getWidth(), Screen:getHeight()
        T.truthy(LW > LH, "the screen did not turn")
        check_overlay("landscape", "12-reader-landscape")
        local place = PageOverlay.places(ui.view, 0, 0)[1]
        PageNotes.open(plugin)
        wait(1.5)
        c = Canvas.current()
        T.truthy(c and c.pages, "no page canvas in landscape")
        shot("13-canvas-landscape")
        local sx, sy, W = c.backdrop:screen_rect(c:shown_view())
        local page_w = place.zoom * ui.document:getNativePageDimensions(place.page).w
        note(string.format("landscape %dx%d: reader page %.0f wide at y %.0f; canvas page at (%d, %d) %d wide",
            LW, LH, page_w, place.oy, sx, sy, W))
        T.truthy(math.abs(W - page_w) <= 1, "the page is not at the reader's size")
        T.truthy(math.abs(sy - place.oy) <= 1, "the page is not at the reader's height")
        T.truthy(math.abs(sx + W - LW / 3) <= 1, "the page's right edge is not at a third")
        local share = canvas_shows_page(c, LW, LH)
        T.truthy(share and share < 0.01, "the canvas does not show the page as the reader renders it")
    end, back_to_page_mode))

    T.case("the page note on disk: its page block and its line in Notes in this book", function()
        local store = plugin.shared.store
        local book = plugin:open_book()
        local id = store:find_page(book, stroke_page)
        T.truthy(id, "no page note on disk")
        local loaded = store:load(id)
        local native = ui.document:getNativePageDimensions(stroke_page)
        note(string.format("page block: n %s, w %s, h %s, of %s; native %sx%s; %d elements",
            loaded.page.n, loaded.page.w, loaded.page.h, tostring(loaded.page.of), native.w, native.h, #loaded.elements))
        T.eq(loaded.page.n, stroke_page)
        T.eq(loaded.page.w, math.min(SW, SH))
        T.near(loaded.page.h, loaded.page.w * native.h / native.w, 1e-6)
        T.eq(loaded.page.of, ui.document:getPageCount())
        T.eq(#loaded.elements, 2)
        local items = PageOverlay.page_items(plugin:page_notes_opts())
        local texts = {}
        for _, it in ipairs(items) do texts[#texts + 1] = it.text end
        note("pages with notes:", table.concat(texts, " | "))
        T.eq(texts[1], "p. " .. stroke_page)
    end)

    T.case("a pen swipe to the right after all that opens the canvas on the left", function()
        clear_popups(ui)
        seen = {}
        contact(TOOL_PEN, 1, SW * 0.2, SH / 2, SW * 0.8, SH / 2)
        wait(1.5)
        c = Canvas.current()
        T.truthy(c and c.pages, "no page canvas")
        local sx = c.backdrop:screen_rect(c:shown_view())
        T.truthy(math.abs(sx - SW * 2 / 3) <= 1, "the page's left edge is not at two thirds")
    end)

    T.case("a finger pan and a pinch in the canvas: the page follows, rendered again at the new zoom", function()
        T.truthy(c, "no canvas")
        local renders = c.backdrop.renders
        -- Slow, so the detector makes a pan, not a swipe.
        local gs = contact(TOOL_FINGER, 0, SW * 0.6, SH * 0.7, SW * 0.5, SH * 0.6, 40)
        wait(1.5)
        local sx, sy = c.backdrop:screen_rect(c:shown_view())
        note("pan:", #gs, "gestures, page now at", sx, sy, "renders", renders, "->", c.backdrop.renders)
        local share = canvas_shows_page(c)
        T.truthy(share and share < 0.01, "after the pan the canvas does not show the page")
        local scale = c:shown_view().scale
        -- Spread 2 times around the page's text near the screen's bottom right.
        gs = two({ 800, 1200 }, { 1000, 1200 }, { 700, 1200 }, { 1100, 1200 })
        wait(2)
        note("pinch gestures:", names(gs), "; scale", scale, "->", c:shown_view().scale,
            "; renders", c.backdrop.renders, "; held scale", c.backdrop.held and c.backdrop.held.scale)
        T.truthy(c:shown_view().scale > scale * 1.5, "the spread did not zoom in")
        shot("05b-canvas-after-spread")
        share = canvas_shows_page(c)
        T.truthy(share and share < 0.01, "after the spread the canvas does not show the page at its zoom")
    end)

    T.case("the canvas closes and the observer is back", function()
        c:onClose()
        wait(1)
        T.eq(Canvas.current(), nil)
        T.truthy(input.stylus_callback ~= nil, "no observer after the canvas closed")
    end)

    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)
end

-- Closing the reader takes the observer out (synchronously: once the
-- reader is gone KOReader may quit).
D.run("reader.lua", 2, main, function(ui)
    if ui then
        T.case("closing the book takes the pen observer out", function()
            ui:onClose()
            T.eq(input.stylus_callback, nil, "the stylus callback is still installed")
        end)
    end
end)
