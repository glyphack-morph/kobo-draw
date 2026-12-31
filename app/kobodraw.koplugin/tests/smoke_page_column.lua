--[[
Smoke test of the page canvas with all pages in one column (the setting
"Notes beside a page" on "All pages on one canvas", canvas_column.lua and
page_column.lua): the real main.lua and canvas_widget.lua over the
stand-ins of tests/smoke_env.lua, with the fake reader of
tests/page_reader.lua. Page 6 of the book lies on its side (420 by 300
points), the others stand (300 by 420).

The canvas opens on page 3 at the reader's zoom, canvas on the right: the
note's page is 600 units wide at scale 0.75 (450 pixels), its left edge
at x -250 and its top at y 20. Pages are 840 units tall with a gap of
18.75 (14 pixels), so page 4's top is at y 664 and pages 2 (a few rows at
the top), 3 and 4 meet the screen.
Run on its own:

  luajit tests/smoke_page_column.lua
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_page_column.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local CanvasColumn = require("kobodraw.canvas_column")
local Event = require("ui/event")
local FakeDocument = dofile(tests_dir .. "/fake_document.lua")
local PageReader = dofile(tests_dir .. "/page_reader.lua")
local codec = require("kobodraw.jsoncodec")

local close, key = PageReader.close, PageReader.key

local book_file = Env.data_dir .. "/Mechanics.pdf"
io.open(book_file, "wb"):close()
local reader = PageReader.new_reader(Env, { file = book_file, page = 3, title = "Mechanics" })
Env.ReaderUI.instance = reader
local doc = reader.document
local native = doc.getNativePageDimensions
function doc:getNativePageDimensions(n)
    if n == 6 then
        return { w = FakeDocument.H, h = FakeDocument.W }
    end
    return native(self, n)
end
local plugin = KoboDraw:new{ ui = reader }
local store, settings = plugin.shared.store, plugin.shared.settings
local sync = plugin.shared.sync
local book = plugin:open_book()
-- The pen swipe is tested here; the pen writing on the page, on by
-- default, is off (smoke_page_ink.lua tests it).
settings:set("pen_on_page", false)
plugin:onReaderReady()

-- Counts of what the canvas does: files written, folder listings, page
-- renders (doc.draws) and what the hub is sent.
local counts = { save = 0, list = 0, sent = 0 }
local real_save, real_list = store.save, store.list
function store:save(...)
    counts.save = counts.save + 1
    return real_save(self, ...)
end
function store:list(...)
    counts.list = counts.list + 1
    return real_list(self, ...)
end
for _, name in ipairs({ "send", "note_opened", "send_view", "stroke_begin" }) do
    local real = sync[name]
    sync[name] = function(self, ...)
        counts.sent = counts.sent + 1
        return real(self, ...)
    end
end

local lefts = {}
local real_page_left = plugin.page_left
function plugin:page_left(b, n)
    lefts[#lefts + 1] = n
    return real_page_left(self, b, n)
end

-- Opens the canvas beside the reader's page n, canvas on the right, and
-- lets the page renders run.
local function open(n)
    reader:handleEvent(Event:new("GotoPage", n))
    reader.view.state.page = n
    plugin:onKoboDrawPageNotes()
    Env.tick()
    return Canvas.current()
end

local function pan(c, dx, dy, steps)
    c:onTouch()
    for i = 1, steps do
        Env.advance(0.06)
        c:onPan(nil, { relative = { x = dx * i / steps, y = dy * i / steps } })
    end
    c:onPanRelease()
    Env.advance(1)
end

-- The pages rendered since draw number `from`, in order.
local function rendered(from)
    local out = {}
    for i = from + 1, #doc.draws do
        out[#out + 1] = doc.draws[i].page
    end
    return out
end

local function held_pages(c)
    local out = {}
    for n in pairs(c.column.held) do
        out[#out + 1] = n
    end
    table.sort(out)
    return out
end

-- A page note's first point, in the note's own units.
local function first_point(el)
    return el.x + el.points[1][1], el.y + el.points[1][2]
end

local function rgb(bb, x, y)
    local p = bb:getPixel(x, y):getColorRGB32()
    return p.r, p.g, p.b
end

local function is_black(bb, x, y)
    local r, g, b = rgb(bb, x, y)
    return r < 80 and g < 80 and b < 80
end

local function page_files()
    local n = 0
    for _ in pairs(store:book_pages(book)) do
        n = n + 1
    end
    return n
end

T.case("the setting starts on one canvas", function()
    T.eq(settings:get("page_notes"), "column")
end)

T.case("a page only scrolled past leaves no file and sends nothing", function()
    local sent = counts.sent
    local c = open(3)
    T.truthy(c and c.column, "a column of pages")
    pan(c, 0, -1500, 6)
    pan(c, -100, 900, 4)
    key("RPgFwd")
    key("RPgBack")
    T.eq(c.sync, nil, "the hub is not attached")
    close(c)
    T.eq(page_files(), 0, "no page note on disk")
    T.eq(counts.sent, sent, "nothing sent to the hub")
end)

T.case("it opens on the page at the reader's place, the middle rendered first, each page once", function()
    local draws = #doc.draws
    local c = open(3)
    T.eq(c.note.page.n, 3)
    T.near(c.view.scale, 0.75, 1e-12)
    T.near((c.view:to_screen(600, 0)), 200, 1e-9, "the page's right edge at a third of the screen")
    T.near(select(2, c.view:to_screen(0, 0)), 20, 1e-9)
    T.same(held_pages(c), { 2, 3, 4 })
    T.same(rendered(draws), { 3, 4, 2 }, "nearest the middle first")
    local __, y4 = c.column.layout:screen_rect(4, c:column_view())
    T.eq(y4, 664, "page 4 below with the gap")
    Env.shows_full_render(c, "opened")
    close(c)
end)

T.case("a stroke on the second page lands in its note in its own units; the first page's ink is kept and saved", function()
    local c = open(3)
    local saves, lists, draws = counts.save, counts.list, #doc.draws
    Env.stroke({ 300, 300, 380, 320, 460, 300 }, { after = 0.1 })
    local id3 = c.note.id
    T.eq(c.note.page.n, 3)
    T.eq(counts.save, saves, "page 3 not saved yet")
    -- The pen goes down on page 4's band, to the right of the page.
    Env.pen_down(300, 700)
    T.eq(counts.save, saves, "the switch writes nothing")
    T.eq(counts.list, lists, "and lists no folder")
    T.eq(#doc.draws, draws, "and renders nothing")
    T.eq(c.note.page.n, 4, "page 4 is the active page")
    Env.pen_move(380, 720)
    Env.pen_move(460, 700)
    Env.pen_up(460, 700)
    Env.advance(3)
    local n4 = c.note
    T.eq(#n4.elements, 1)
    local x, y = first_point(n4.elements[1])
    T.near(x, 1000 / 3 + 300 / 0.75, 3, "x in page 4's units")
    T.near(y, -80 / 3 + 700 / 0.75 - 858.75, 3, "y from page 4's top")
    local saved3 = store:load(id3)
    T.eq(saved3 and #saved3.elements, 1, "page 3's stroke saved by its own autosaver")
    T.eq(#store:load(n4.id).elements, 1, "page 4's note on disk")
    T.eq(store:find_page(book, 4), n4.id)
    T.eq(c.sync, sync, "the hub hears of page 4 once it has ink")
    -- Both strokes show, each at its page.
    T.truthy(PageReader.ink_at(c, 380, 320), "page 3's ink")
    T.truthy(PageReader.ink_at(c, 380, 720), "page 4's ink")
    Env.shows_full_render(c, "two pages with ink")
    close(c)
end)

T.case("a tap with the pen key that pans selects on the page under it", function()
    local c = open(3)
    local function key_tap(x, y)
        Env.input.stylus_highlighter_active = true
        Env.pen_tap(x, y)
        Env.input.stylus_highlighter_active = false
        Env.advance(1)
    end
    key_tap(380, 320)
    T.eq(c.note.page.n, 3)
    T.truthy(c.selection, "page 3's stroke")
    -- The selection of page 3 does not hold the tap back.
    key_tap(380, 720)
    T.eq(c.note.page.n, 4, "page 4 is the active page")
    T.truthy(c.selection, "page 4's stroke")
    key_tap(380, 600)
    T.eq(c.selection, nil, "an empty spot drops it")
    Env.shows_full_render(c, "after the taps")
    close(c)
end)

T.case("eraser and undo act on the page they start on", function()
    local c = open(3)
    T.eq(#c.note.elements, 1, "page 3 has its stroke")
    -- Active page 3; an eraser that starts on page 4 and moves up over
    -- page 3's stroke erases on page 4 only.
    Env.pen_tool = 2
    Env.pen_down(380, 690)
    Env.pen_move(380, 500)
    Env.pen_move(380, 318)
    Env.pen_move(380, 300)
    Env.pen_up(380, 300)
    Env.pen_tool = 1
    Env.advance(3)
    T.eq(c.note.page.n, 4, "the eraser made page 4 active")
    T.eq(#c.note.elements, 1, "page 4's stroke is not under the eraser")
    T.eq(#c.column.held[3].note.elements, 1, "page 3's stroke stays")
    -- On page 4 now: it erases page 4's stroke.
    Env.pen_tool = 2
    Env.pen_down(380, 690)
    Env.pen_move(380, 720)
    Env.pen_move(380, 740)
    Env.pen_up(380, 740)
    Env.pen_tool = 1
    Env.advance(3)
    T.eq(#c.note.elements, 0, "erased on page 4")
    -- A stroke on page 3, then undo: page 3's stroke goes, page 4 stays
    -- as it is.
    Env.stroke({ 300, 400, 400, 420 })
    T.eq(c.note.page.n, 3)
    T.eq(#c.note.elements, 2)
    c:undo()
    T.eq(#c.note.elements, 1, "undo on page 3")
    T.eq(#c.column.held[4].note.elements, 0, "page 4 unchanged")
    Env.advance(3)
    close(c)
    T.eq(#store:load(store:find_page(book, 4)).elements, 0, "page 4's erase saved")
    T.eq(#store:load(store:find_page(book, 3)).elements, 1)
end)

T.case("an arrow beside the page: drawn, moved, erased, undone and redone, its heads whole and nothing left", function()
    local c = open(3)
    local n = #c.note.elements
    local function arrows()
        local out = {}
        for _, el in ipairs(c.note.elements) do
            if el.type == "arrow" then out[#out + 1] = el end
        end
        return out
    end
    -- A bar and a dot, the heads that reach furthest to the side.
    c.state.style.startArrowhead = "circle"
    c.state.style.endArrowhead = "bar"
    c:on_button("arrow")
    Env.stroke({ 300, 500, 400, 500, 500, 500 })
    Env.advance(1)
    T.eq(#arrows(), 1)
    Env.shows_full_render(c, "drawn")
    c:on_button("select")
    Env.pen_down(400, 500)
    Env.advance(0.6)
    T.eq(c.pen.mode, "move")
    for i = 1, 5 do
        Env.pen_move(400, 500 + i * 5)
    end
    Env.pen_up(400, 525)
    Env.advance(1)
    c:deselect()
    Env.advance(1)
    Env.shows_full_render(c, "moved")
    c:on_button("eraser")
    Env.stroke({ 400, 505, 400, 525, 400, 545 })
    Env.advance(1)
    T.eq(#arrows(), 0, "erased")
    Env.shows_full_render(c, "erased")
    c:on_button("undo")
    Env.advance(1)
    Env.shows_full_render(c, "undone")
    c:on_button("redo")
    Env.advance(1)
    T.eq(#arrows(), 0)
    Env.shows_full_render(c, "redone")
    T.eq(#c.note.elements, n)
    c.state.style.startArrowhead, c.state.style.endArrowhead = "none", "arrow"
    c:on_button("pen")
    close(c)
end)

T.case("rough frames stay black and white, with outlines where nothing is held", function()
    local c = open(3)
    local frames = {}
    local outlined = 0
    local real = c.send_rough_frame
    c.send_rough_frame = function(self, ...)
        local top, band = self:drag_band()
        local grey = 0
        for y = top, top + band - 1, 3 do
            for x = 0, self.sw - 1, 3 do
                local r, g, b = rgb(Env.Screen.bb, x, y)
                if not ((r == 0 and g == 0 and b == 0) or (r == 255 and g == 255 and b == 255)) then
                    grey = grey + 1
                end
            end
        end
        frames[#frames + 1] = grey
        local e = self.column.held[5]
        local px, py, pw = self.column.layout:screen_rect(5, self:column_view())
        if not (e and e.backdrop.held) and py > top and py < top + band and px + pw > 100 then
            -- The frame's view moves by whole pixels: the line may be a
            -- row away.
            local line = is_black(Env.Screen.bb, 100, py - 1) or is_black(Env.Screen.bb, 100, py)
                or is_black(Env.Screen.bb, 100, py + 1)
            T.truthy(line, "page 5's outline at its top")
            T.truthy(not is_black(Env.Screen.bb, 100, py + 20), "white inside it")
            outlined = outlined + 1
        end
        return real(self, ...)
    end
    pan(c, 0, -700, 6)
    c.send_rough_frame = nil
    T.truthy(#frames > 1, "frames were sent")
    for i, grey in ipairs(frames) do
        T.eq(grey, 0, "no grey or colour in frame " .. i)
    end
    T.truthy(outlined > 0, "page 5 outlined while not held")
    T.truthy(c.column.held[5].backdrop.held, "page 5 rendered once the pan ended")
    Env.shows_full_render(c, "after the pan")
    close(c)
end)

T.case("a pan across three pages renders each page once and lets go of what left the screen", function()
    local c = open(3)
    local draws = #doc.draws
    local first = {}
    for n, e in pairs(c.column.held) do
        first[n] = e
    end
    local step = 858.75 * 0.75
    pan(c, 0, -step, 4)
    pan(c, 0, -step, 4)
    pan(c, 0, -step, 4)
    local seen = {}
    for _, n in ipairs(rendered(draws)) do
        T.eq(seen[n], nil, "page " .. n .. " rendered once")
        seen[n] = true
    end
    T.truthy(seen[5] and seen[6], "the pages that came into view were rendered")
    T.eq(c.column.held[2], nil, "page 2 let go of")
    T.eq(first[2].backdrop.held, nil, "its page render freed")
    T.eq(c.column.held[4], nil, "page 4 let go of")
    T.eq(first[4].backdrop.held, nil)
    T.truthy(c.column.held[3], "the active page stays held")
    T.eq(first[3].backdrop.held, nil, "but its page render is freed off screen")
    local cv = c:column_view()
    for n, e in pairs(c.column.held) do
        if n ~= 3 then
            local __, y, __, h = c.column.layout:screen_rect(n, cv)
            T.truthy(y < 800 + 10 and y + h > -10, "held page " .. n .. " is on screen")
            T.truthy(e.backdrop.held, "and rendered")
        end
    end
    T.eq(c.column.held[5].note, nil, "page 5, without a note, has none in memory")
    close(c)
end)

T.case("pages of different sizes stack without overlap; a stroke on the wide page lands in its note", function()
    local c = open(5)
    local L = c.column.layout
    pan(c, 0, -600, 4)
    T.near(L:height(6), 600 * 300 / 420, 1e-9, "page 6 lies on its side")
    for n = 4, 7 do
        T.near(L:top(n + 1) - (L:top(n) + L:height(n)), L.gap, 1e-9, "the gap below page " .. n)
    end
    T.truthy(c.column.held[6], "page 6 on screen")
    local cv = c:column_view()
    local __, y6, __, h6 = L:screen_rect(6, cv)
    local draw6
    for _, d in ipairs(doc.draws) do
        if d.page == 6 then
            draw6 = d
        end
    end
    T.truthy(draw6, "page 6 rendered")
    T.near(draw6.zoom, cv.scale * 600 / 420, 1e-9, "at the zoom that makes it the column's width")
    local ym = y6 + math.floor(h6 / 2)
    Env.stroke({ 300, ym, 400, ym + 10 })
    T.eq(c.note.page.n, 6)
    T.near(c.note.page.h, 600 * 300 / 420, 1e-9, "its note's page is as tall as its shape")
    local __, y = first_point(c.note.elements[1])
    T.near(y, c.note.page.h / 2, 3, "in the middle of the page")
    Env.shows_full_render(c, "pages of different sizes")
    close(c)
end)

T.case("pending renders are dropped by a new gesture, and none starts while the pen touches", function()
    local c = open(3)
    pan(c, 0, -1500, 4)
    -- The first render of the next pan starts a pan: the others wait.
    local real = doc._document.openPage
    local started = false
    doc._document.openPage = function(...)
        if not started then
            started = true
            c:onTouch()
            c:onPan(nil, { relative = { x = 0, y = -10 } })
        end
        return real(...)
    end
    local draws = #doc.draws
    c:onTouch()
    c:onPan(nil, { relative = { x = 0, y = -1500 } })
    c:onPanRelease()
    Env.tick()
    doc._document.openPage = real
    T.eq(#rendered(draws), 1, "one render, then the pan dropped the rest")
    T.truthy(c.gesture.pan_start, "the new pan is under way")
    -- The pen touches as the pan ends: nothing renders until it lifts.
    Env.pen_down(560, 400)
    c:onPanRelease()
    Env.tick()
    Env.advance(CanvasColumn.RENDER_WAIT * 2)
    T.eq(#rendered(draws), 1, "no render while the pen touches")
    Env.pen_up(560, 400)
    Env.advance(1)
    T.truthy(#rendered(draws) > 1, "the renders after the pen lifted")
    T.truthy(not Env.scheduled(c.column.render_fn), "and none left waiting")
    close(c)
end)

T.case("the page buttons move by one page; closing sends the reader to the page in the middle", function()
    lefts = {}
    local c = open(3)
    local x, scale = c:column_view().x, c.view.scale
    key("RPgFwd")
    local cv = c:column_view()
    local __, y4 = c.column.layout:screen_rect(4, cv)
    T.eq(y4, 20, "page 4's top where page 3's was")
    T.near(cv.x, x, 1e-9, "the same sideways place")
    T.near(c.view.scale, scale, 1e-12, "the same zoom")
    T.eq(c:middle_page(), 4)
    key("RPgFwd")
    key("RPgFwd", true)
    T.eq(c:middle_page(), 5, "a held key does not repeat")
    key("RPgBack")
    key("RPgFwd")
    T.eq(reader:getCurrentPage(), 3, "the reader stays while the canvas moves")
    close(c)
    T.eq(reader:getCurrentPage(), 5, "the reader on the page in the middle")
    T.eq(lefts[#lefts], 5, "and told it was left")
end)

T.case("zoomed out no further than the column's smallest zoom", function()
    local c = open(3)
    local centre = { x = 300, y = 400 }
    c:onTouch()
    c:onZoomMoveOut(nil, { span = 10, start_span = 100, start_pos = centre, pos = centre })
    c:onSpread(nil, { span = 10, start_span = 100, start_pos = centre, pos = centre })
    Env.advance(1)
    T.near(c:column_view().scale, CanvasColumn.MIN_ZOOM, 1e-9)
    Env.shows_full_render(c, "zoomed out")
    -- A pinch at the limit: the point under the fingers stays there, in
    -- every frame and at the end (not zoomed back about the screen's
    -- middle, which would throw the column aside).
    local at = { x = 500, y = 700 }
    local cx, cy = c:column_view():to_canvas(at.x, at.y)
    c:onTouch()
    for _, span in ipairs({ 80, 40 }) do
        c:onZoomMoveOut(nil, { span = span, start_span = 100, start_pos = at, pos = at })
        T.near(c:column_view().scale, CanvasColumn.MIN_ZOOM, 1e-9, "no further while the fingers move")
    end
    c:onSpread(nil, { span = 40, start_span = 100, start_pos = at, pos = at })
    Env.advance(1)
    local sx, sy = c:column_view():to_screen(cx, cy)
    T.near(sx, at.x, 1e-6, "the point under the fingers stays")
    T.near(sy, at.y, 1e-6)
    close(c)
end)

T.case("zoom reset: the zoom the column opened with, the pages it shows held and drawn, also from another page", function()
    local c = open(5)
    local opened = c:column_view().scale
    local held = held_pages(c)
    local centre = { x = 300, y = 400 }
    c:on_button("side")
    c:onTouch()
    c:onSpread(nil, { span = 300, start_span = 100, start_pos = centre, pos = centre })
    Env.advance(1)
    T.truthy(#held_pages(c) < #held, "zoomed in, fewer pages held")
    local mx, my = c:column_view():to_canvas(c.sw / 2, c.sh / 2)
    local draws = #doc.draws
    local r = c.toolbar:side_cell_rect("zoom_reset")
    Env.pen_tap(r[1] + r[3] / 2, r[2] + r[4] / 2)
    Env.advance(1)
    T.near(c:column_view().scale, opened, 1e-12)
    local nx, ny = c:column_view():to_canvas(c.sw / 2, c.sh / 2)
    T.near(nx, mx, 1e-6, "the middle of the screen stays")
    T.near(ny, my, 1e-6)
    T.same(held_pages(c), held, "the pages on screen held again")
    T.truthy(#rendered(draws) > 0, "and drawn")
    Env.shows_full_render(c, "after zoom reset")
    -- With page 6 active (it lies on its side) the opening zoom holds
    -- too, and after a page key.
    c:on_button("side")
    pan(c, 0, -600, 4)
    local cv = c:column_view()
    local __, y6, __, h6 = c.column.layout:screen_rect(6, cv)
    Env.stroke({ 300, y6 + math.floor(h6 / 2), 400, y6 + math.floor(h6 / 2) + 10 })
    T.eq(c.note.page.n, 6)
    c:on_button("zoom_in")
    c:on_button("zoom_reset")
    T.near(c:column_view().scale, opened, 1e-12, "page 6 active")
    c:on_button("zoom_out")
    key("RPgFwd")
    c:on_button("zoom_reset")
    T.near(c:column_view().scale, opened, 1e-12, "after a page key")
    Env.advance(1)
    Env.shows_full_render(c, "after zoom reset on page 6")
    close(c)
end)

T.case("a save that fails keeps the canvas open and says so", function()
    local c = open(3)
    Env.stroke({ 300, 500, 400, 520 }, { after = 0.1 })
    Env.stroke({ 300, 700, 400, 720 }, { after = 0.1 })
    T.eq(c.note.page.n, 4)
    local real = store.save
    store.save = function() return false, "disk full" end
    c:close_note()
    Env.tick()
    T.eq(Canvas.current(), c, "still open")
    T.truthy(PageReader.has_text("Saving the note failed."))
    Env.dismiss("info")
    store.save = real
    close(c)
    T.eq(#store:load(store:find_page(book, 3)).elements, 2, "page 3 saved once it can be")
    T.eq(#store:load(store:find_page(book, 4)).elements, 1)
end)

T.case("the Book button under the toggles closes the column, saved, on the page in the middle", function()
    -- The third cell of the corner column (Toolbar.CELL is 76).
    local bx, by = 38, 2 * 76 + 38
    lefts = {}
    local c = open(3)
    T.eq(c.toolbar:corner_cells(), 3, "a Book button in the column of pages")
    Env.stroke({ 300, 700, 400, 720 }, { after = 0.1 })
    T.eq(c.note.page.n, 4)
    local id = c.note.id
    local count = #c.note.elements
    key("RPgFwd")
    -- A finger tap.
    Env.advance(0.5)
    c:onTouch()
    c:onTap(nil, { pos = { x = bx, y = by } })
    Env.tick()
    T.eq(Canvas.current(), nil, "a finger tap closed it")
    T.eq(reader:getCurrentPage(), 4, "the reader on the page in the middle")
    T.eq(lefts[#lefts], 4)
    T.eq(#store:load(id).elements, count, "page 4's note saved")
    -- A pen tap.
    c = open(3)
    Env.stroke({ 300, 300, 400, 320 }, { after = 0.1 })
    local id3, count3 = c.note.id, #c.note.elements
    Env.advance(0.5)
    Env.pen_tap(bx, by)
    T.eq(Canvas.current(), nil, "a pen tap closed it")
    T.eq(reader:getCurrentPage(), 3)
    T.eq(#store:load(id3).elements, count3, "page 3's note saved")
    Env.check_errors()
end)

T.case("an arrow from beside a page onto the next: that page gets a note, for its picture; ink in the margin gives none", function()
    local c = open(8)
    Env.stroke({ 400, 300, 400, 500, 400, 720 }, { after = 0.1 })
    close(c)
    T.eq(store:find_page(book, 9), nil, "beside page 9 only")
    c = open(8)
    Env.stroke({ 400, 300, 400, 690, 150, 720 }, { after = 0.1 })
    T.eq(c.note.page.n, 8)
    -- Also when the notes are sent with the canvas open.
    plugin:finish_pages(1)
    local id9 = assert(store:find_page(book, 9), "sent with the canvas open")
    close(c)
    T.eq(store:find_page(book, 9), id9, "the same note after it closed")
    local note = store:load(id9)
    T.eq(#note.elements, 0)
    T.eq(note.page.reached, nil, "the Mac sees page 8's ink on it by itself")
    T.truthy(store:has_book_notes(book))
end)

T.case("an arrow from the free sheet onto page 1 is named in page 1's note, once, with its other content kept", function()
    plugin:book_note_id(book)
    local names
    for i = 1, 2 do
        reader:handleEvent(Event:new("GotoPage", 1))
        reader.view.state.page = 1
        plugin:onKoboDrawBookNote()
        Env.tick()
        local c = Canvas.current()
        T.eq(c.column.active, 0, "the sheet")
        pan(c, 0, -500, 6)
        local __, y1 = c.column.layout:screen_rect(1, c:column_view())
        T.truthy(y1 > 100 and y1 < 700, "page 1 in view at " .. y1)
        Env.stroke({ 150, y1 - 60, 150, y1 + 40 }, { after = 0.1 })
        Env.stroke({ 250, y1 - 90, 260, y1 - 60 }, { after = 0.1 })
        T.eq(c.column.active, 0)
        -- The first of the two strokes; the page stamp may follow it.
        local strokes = {}
        for _, el in ipairs(c.note.elements) do
            if el.type == "freedraw" then strokes[#strokes + 1] = el end
        end
        names = (names and names .. " " or "") .. c.note.id .. "_" .. strokes[#strokes - 1].id
        plugin:finish_pages(1)
        T.eq(store:load(assert(store:find_page(book, 1))).page.reached, names, "sent with the canvas open")
        close(c)
        T.eq(store:load(assert(store:find_page(book, 1))).page.reached, names, "opening " .. i)
    end
end)

T.case("pages written on again: each page's changes, whole when KOReader saves and when the page leaves the screen", function()
    local c = open(3)
    local ids = { [3] = store:find_page(book, 3), [4] = store:find_page(book, 4) }
    local function changed(n)
        local f = io.open(store:changes_path(ids[n]), "rb")
        return f ~= nil and f:close()
    end
    -- How many elements the note files have more than at the start.
    local start = { 0, 0 }
    local function more()
        local out = {}
        for i, n in ipairs({ 3, 4 }) do
            out[i] = #codec.decode(store:read_raw(ids[n])).elements - start[i]
        end
        return out
    end
    start = more()
    local y = 340
    local function write_on_both()
        y = y + 40
        Env.stroke({ 300, y, 380, y + 10 }, { after = 0.1 })
        Env.stroke({ 300, y + 370, 380, y + 380 }, { after = 0.1 })
        Env.advance(3)
        T.truthy(changed(3) and changed(4), "both on their timers")
    end
    write_on_both()
    T.same(more(), { 0, 0 }, "the note files wait")
    Env.UIManager:broadcastEvent(Event:new("FlushSettings"))
    T.falsy(changed(3) or changed(4))
    T.same(more(), { 1, 1 }, "the page the pen is on and the other one")
    write_on_both()
    pan(c, 0, -2400, 8)
    T.eq(c.column.held[3], nil, "page 3 left the screen")
    T.falsy(changed(3))
    close(c)
    T.falsy(changed(4))
    T.same(more(), { 2, 2 })
end)

T.case("the setting switches between the two ways", function()
    Env.choose_setting(plugin, "Notes beside a page", "One page at a time")
    T.eq(settings:get("page_notes"), "page")
    local c = open(3)
    T.eq(c.column, nil, "one page at a time")
    key("RPgFwd")
    T.eq(c.note.page.n, 4, "the page key turns to the next page's note")
    close(c)
    Env.choose_setting(plugin, "Notes beside a page", "All pages on one canvas")
    c = open(3)
    T.truthy(c.column, "one canvas")
    key("RPgFwd")
    T.eq(c:middle_page(), 4)
    close(c)
end)

Env.check_errors()
Env.done = true
os.exit(T.report() and 0 or 1)
