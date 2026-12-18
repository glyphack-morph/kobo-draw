--[[
Smoke test of notes beside a page opened from the reader (page_notes.lua)
and of turning pages in the page canvas (canvas_pages.lua): the real
main.lua and canvas_widget.lua over the stand-ins of tests/smoke_env.lua,
with the fake reader of tests/page_reader.lua (the setting "Notes beside a
page" on "One page at a time"; smoke_page_column.lua runs the other).
The menu entry and the action open the canvas; a swipe, with the pen or
a finger, stays the reader's.

Also the pure parts of page_notes.lua: the placement and the side.
Run on its own:

  luajit tests/smoke_page_canvas.lua
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_page_canvas.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Event = require("ui/event")
local NotesBrowser = require("kobodraw.notes_browser")
local PageNotes = require("kobodraw.page_notes")

local SW = 600

-- Pure parts.

T.case("placement: the reader's scale and height, the page's edge at a third or two thirds", function()
    -- A page 300 points wide shown at zoom 1.5 (450 pixels), its top 20
    -- pixels down; the note's page is 600 units wide.
    local place = { page = 3, zoom = 1.5, ox = 75, oy = 20, x = 75, y = 20, w = 450, h = 630 }
    local page = { n = 3, w = 600, h = 840 }
    local v = PageNotes.view_for(place, 300, page, SW, "right")
    T.near(v.scale, 0.75, 1e-12, "zoom * native width / page width")
    local right, top = v:to_screen(page.w, 0)
    T.near(right, SW / 3, 1e-9, "canvas on the right: the page's right edge at a third")
    T.near(top, 20, 1e-9, "the page's top where the reader shows it")
    v = PageNotes.view_for(place, 300, page, SW, "left")
    local left = v:to_screen(0, 0)
    T.near(left, SW * 2 / 3, 1e-9, "canvas on the left: the page's left edge at two thirds")
    -- Zoomed in: the page is wider and taller than the screen, its top
    -- scrolled away by 900 pixels.
    place = { page = 3, zoom = 4, ox = -300, oy = -900, x = 0, y = 0, w = 600, h = 800 }
    v = PageNotes.view_for(place, 300, page, SW, "right")
    T.near(v.scale, 2, 1e-12)
    local __, y = v:to_screen(0, 450)
    T.near(y, 0, 1e-9, "the point at the screen's top stays there")
    T.near((v:to_screen(page.w, 0)), SW / 3, 1e-9)
end)

T.case("the page at a screen height: the one under it, else the nearest", function()
    local places = { { page = 3, y = -500, h = 700 }, { page = 4, y = 208, h = 700 } }
    T.eq(PageNotes.place_at(places, 100).page, 3)
    T.eq(PageNotes.place_at(places, 204).page, 4, "in the gap: the nearer page")
    T.eq(PageNotes.place_at(places, 700).page, 4)
    T.eq(PageNotes.place_at({}, 100), nil)
end)

T.case("the side: the canvas away from the bars", function()
    local function settings(bars_right)
        return { get = function(_, key) return key == "bars_right" and bars_right or nil end }
    end
    T.eq(PageNotes.side(settings(false)), "right")
    T.eq(PageNotes.side(settings(true)), "left", "bars on the right (left hand): canvas on the left")
end)

-- The reader.

local book_file = Env.data_dir .. "/Mechanics.pdf"
io.open(book_file, "wb"):close()

local PageReader = dofile(tests_dir .. "/page_reader.lua")
local function new_reader(o)
    return PageReader.new_reader(Env, o)
end

local reader = new_reader{ file = book_file, page = 3, title = "Mechanics" }
Env.ReaderUI.instance = reader
local doc = reader.document
local plugin = KoboDraw:new{ ui = reader }
local store, settings = plugin.shared.store, plugin.shared.settings
-- These runs are of one page at a time; smoke_page_column.lua has the
-- column of pages.
settings:set("page_notes", "page")
local book = plugin:open_book()

-- What the canvas told the reader about pages it left, and the reader's
-- page at that moment.
local lefts = {}
local real_page_left = plugin.page_left
function plugin:page_left(b, n)
    lefts[#lefts + 1] = { n = n, reader_at = reader:getCurrentPage() }
    return real_page_left(self, b, n)
end

-- A swipe made with the pen from (x1, y) to (x2, y): the pen's samples,
-- then the gesture with the time of the frame the pen lifted in; returns
-- the id of the zone that kept it. kind is "swipe" or "multiswipe" (a
-- stroke that bent on the way).
local function pen_swipe(x1, x2, y, direction, kind)
    Env.pen_down(x1, y)
    Env.pen_move((x1 + x2) / 2, y)
    Env.pen_up(x2, y)
    local lifted = Env.clock
    local kept = reader:gesture{ ges = kind or "swipe", direction = direction, time = lifted,
        pos = { x = x1, y = y }, end_pos = { x = x2, y = y } }
    Env.tick()
    return kept
end

local function finger_swipe(x1, x2, y, direction, kind)
    Env.advance(0.2)
    local kept = reader:gesture{ ges = kind or "swipe", direction = direction, time = Env.clock,
        pos = { x = x1, y = y }, end_pos = { x = x2, y = y } }
    Env.tick()
    return kept
end

-- Opens the canvas beside page n with the action.
local function open_at(n)
    reader:handleEvent(Event:new("GotoPage", n))
    reader.view.state.page = n
    plugin:onKoboDrawPageNotes()
    Env.tick()
    return Canvas.current()
end

local close, key, has_text, ink_at = PageReader.close, PageReader.key, PageReader.has_text, PageReader.ink_at

local function page_files()
    local n = 0
    for _ in pairs(store:book_pages(book)) do
        n = n + 1
    end
    return n
end

T.case("the reader keeps the pen: no stylus callback and no swipe zone of the plugin", function()
    T.eq(Env.input.stylus_callback, nil)
    local ids = {}
    for _, z in ipairs(reader.zones) do
        ids[#ids + 1] = z.id
    end
    T.eq(table.concat(ids, " "), "paging_swipe multiswipe")
end)

T.case("a swipe, with a finger or the pen, turns the page and opens nothing", function()
    for _, swipe in ipairs({ finger_swipe, pen_swipe }) do
        local before = #reader.events
        T.eq(swipe(500, 100, 400, "west"), "paging_swipe")
        T.eq(Canvas.current(), nil)
        T.eq(reader.events[before + 1].name, "GotoViewRel")
        reader:handleEvent(Event:new("GotoPage", 3))
    end
    T.eq(pen_swipe(500, 100, 400, "west", "multiswipe"), "multiswipe", "a bent pen stroke: the gestures plugin's")
    T.eq(Canvas.current(), nil)
end)

T.case("the menu entry and the action open it with the canvas on the right at the reader's scale", function()
    local renders = #doc.draws
    local entry = plugin:book_menu_items()[1]
    T.eq(entry.text, "Draw on this page", "first in the Draw book menu")
    entry.callback()
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and c.pages, "a page canvas")
    T.eq(c.note.page.n, 3)
    T.eq(c.note.page.w, 600, "the page as wide as the screen's short side")
    T.eq(c.note.page.of, 10)
    T.near(c.view.scale, 0.75, 1e-12)
    T.near((c.view:to_screen(600, 0)), 200, 1e-9, "the page's right edge at a third of the screen")
    T.near(select(2, c.view:to_screen(0, 0)), 20, 1e-9, "its top where the reader shows it")
    T.eq(#doc.draws, renders + 1, "the page rendered once")
    T.near(doc.draws[#doc.draws].zoom, 1.5, 1e-9, "at the reader's zoom")
    T.truthy(Env.input.stylus_callback, "the canvas has the pen")
    close(c)
    T.eq(Env.input.stylus_callback, nil, "the pen is the reader's again")
    T.eq(page_files(), 0, "a page only looked at leaves no file")
    T.truthy(plugin:onKoboDrawPageNotes(), "the action")
    Env.tick()
    c = Canvas.current()
    T.truthy(c and c.pages)
    close(c)
end)

T.case("with Bars on the right the canvas opens on the left", function()
    settings:set("bars_right", true)
    local c = open_at(3)
    T.near((c.view:to_screen(0, 0)), 400, 1e-9, "the page's left edge at two thirds")
    close(c)
    settings:set("bars_right", false)
end)

T.case("write, turn: the note is on disk with its ink, the next page shows at the same view, one render", function()
    lefts = {}
    local c = open_at(3)
    T.eq(c.sync, nil, "nothing told to the hub before ink")
    Env.stroke({ 300, 300, 380, 320, 460, 300 })
    T.eq(c.sync, plugin.shared.sync, "the hub hears of the note once it has ink")
    local id = c.note.id
    local view = { c.view.x, c.view.y, c.view.scale }
    local renders = #doc.draws
    local modes = {}
    local set_dirty = Env.UIManager.setDirty
    Env.UIManager.setDirty = function(self, w, mode, ...)
        if w == c then
            modes[#modes + 1] = mode
        end
        return set_dirty(self, w, mode, ...)
    end
    key("RPgFwd")
    Env.UIManager.setDirty = set_dirty
    T.eq(c.note.page.n, 4, "the next page")
    local saved = store:load(id)
    T.truthy(saved, "the first page's note is on disk")
    T.eq(saved and #saved.elements, 1, "with its stroke")
    T.same({ c.view.x, c.view.y, c.view.scale }, view, "the same view")
    T.eq(#doc.draws, renders + 1, "one page render")
    T.eq(doc.draws[#doc.draws].page, 4)
    T.same(modes, { "partial" }, "one refresh of the canvas, without a flash")
    T.eq(lefts[1] and lefts[1].n, 3, "the reader heard page 3 was left")
    T.truthy(not ink_at(c, 380, 320), "page 4 shows no ink")
    T.truthy(plugin.shared.sync.active_id ~= c.note.id, "the hub was not told of page 4")
    -- A pan on page 4 changes its view, which asks for a save.
    c:onTouch()
    Env.advance(0.1)
    c:onPan(nil, { relative = { x = -40, y = 0 } })
    c:onPanRelease()
    Env.advance(3)
    Env.tick()
    -- Back: the ink shows again.
    key("RPgBack")
    T.eq(c.note.page.n, 3)
    T.eq(c.note.id, id)
    T.eq(#c.note.elements, 1)
    T.truthy(ink_at(c, 340, 320), "the stroke shows again, 40 pixels left as the pan left the view")
    T.eq(store:find_page(book, 4), nil, "page 4, left without ink, has no file")
    T.truthy(not c.note:can_undo(), "the undo history went with the turn")
    T.eq(c.sync, plugin.shared.sync, "a note on disk is told to the hub")
    close(c)
    -- A PDF page needs no picture of its own: the Mac links the PDF.
    for __ = 1, 3 do
        Env.advance(PageNotes.PICTURE_WAIT)
        Env.tick()
    end
    T.eq(store:load(id).page.picture, nil, "no picture of a PDF page")
    T.eq(store:page_picture(store:load(id)), nil)
end)

T.case("a held page key turns one page; nothing past the last page", function()
    reader.view.state.page = 10
    plugin:onKoboDrawPageNotes()
    Env.tick()
    local c = Canvas.current()
    T.eq(c.note.page.n, 10)
    key("RPgFwd")
    T.eq(c.note.page.n, 10, "no page after the last")
    key("RPgBack")
    T.eq(c.note.page.n, 9)
    key("RPgBack", true)
    key("RPgBack", true)
    T.eq(c.note.page.n, 9, "repeats of a held key do nothing")
    close(c)
    reader.view.state.page = 3
end)

T.case("closing puts the reader on the last page shown, then tells it the page was left", function()
    lefts = {}
    reader:handleEvent(Event:new("GotoPage", 3))
    plugin:onKoboDrawPageNotes()
    Env.tick()
    local c = Canvas.current()
    key("RPgFwd")
    key("RPgFwd")
    T.eq(reader:getCurrentPage(), 3, "the reader stays while the canvas turns")
    close(c)
    T.eq(reader:getCurrentPage(), 5)
    T.eq(lefts[#lefts].n, 5)
    T.eq(lefts[#lefts].reader_at, 5, "after the reader went there")
    -- Closed on the page it opened on: the reader does not move.
    local events = #reader.events
    plugin:onKoboDrawPageNotes()
    Env.tick()
    close(Canvas.current())
    for i = events + 1, #reader.events do
        T.truthy(reader.events[i].name ~= "GotoPage", "no GotoPage")
    end
end)

T.case("a save that fails keeps the canvas on its page and says so", function()
    reader:handleEvent(Event:new("GotoPage", 3))
    plugin:onKoboDrawPageNotes()
    Env.tick()
    local c = Canvas.current()
    Env.stroke({ 300, 500, 400, 520 })
    local real = store.save
    store.save = function() return false, "disk full" end
    key("RPgFwd")
    T.eq(c.note.page.n, 3, "still on the page")
    T.eq(#c.note.elements, 2, "its ink still there")
    T.truthy(has_text("Saving the note failed."), "the owner is told")
    Env.dismiss("info")
    store.save = real
    key("RPgFwd")
    T.eq(c.note.page.n, 4)
    T.eq(#store:load(store:find_page(book, 3)).elements, 2, "saved once it can be")
    close(c)
end)

T.case("a page note deleted from Notes in this book while its canvas is open is not written back", function()
    plugin:onKoboDrawPageNotes()
    Env.tick()
    local c = Canvas.current()
    local id = c.note.id
    Env.stroke({ 300, 600, 400, 620 })
    NotesBrowser.delete_notes(store, settings, { id })
    Env.tick()
    T.eq(Canvas.current(), nil, "the canvas closed")
    Env.advance(5)
    Env.tick()
    T.truthy(not store:exists(id), "the note stays deleted")
end)

-- The Book button: the third cell of the corner column, under the two
-- toggles (Toolbar.CELL is 76), and a point on its white square clear of
-- its icon.
local BOOK_X, BOOK_Y = 38, 2 * 76 + 38
local BACKING_X, BACKING_Y = 12, 2 * 76 + 12

-- A finger tap at a screen point, away from the pen.
local function finger_tap(c, x, y)
    Env.advance(0.5)
    c:onTouch()
    c:onTap(nil, { pos = { x = x, y = y } })
    Env.tick()
end

-- Opens the canvas beside the reader's page n.
T.case("the Book button: a finger tap saves, closes and leaves the reader on the page shown", function()
    lefts = {}
    local c = open_at(3)
    T.eq(c.toolbar:hit(BOOK_X, BOOK_Y, c.state), "book", "under the two toggles")
    key("RPgFwd")
    Env.stroke({ 300, 300, 380, 320, 460, 300 })
    T.eq(c.note.page.n, 4)
    local id = c.note.id
    finger_tap(c, BOOK_X, BOOK_Y)
    T.eq(Canvas.current(), nil, "the canvas closed")
    T.eq(reader:getCurrentPage(), 4, "back in the reader on the page shown")
    T.eq(lefts[#lefts].n, 4, "told the page was left")
    T.eq(#store:load(id).elements, 1, "the stroke saved")
    T.eq(store:find_page(book, 4), id)
    T.eq(Env.input.stylus_callback, nil, "the pen is the reader's again")
    Env.check_errors()
end)

T.case("the Book button: a pen tap does the same, from the open top bar and the open side bar too", function()
    for _, bars in ipairs({ {}, { top_open = true }, { side_open = true }, { top_open = true, side_open = true } }) do
        local c = open_at(5)
        c.state.top_open, c.state.side_open = bars.top_open or false, bars.side_open or false
        c:full_repaint("partial")
        local count = #c.note.elements
        Env.stroke({ 300, 500, 380, 520 })
        local id = c.note.id
        Env.advance(0.5)
        Env.pen_tap(BOOK_X, BOOK_Y)
        T.eq(Canvas.current(), nil, "the canvas closed")
        T.eq(reader:getCurrentPage(), 5)
        T.eq(#store:load(id).elements, count + 1, "the stroke saved")
        if bars.side_open then
            T.eq(c.toolbar.side_cells[1].y, 3 * 76, "the side bar starts under the Book button")
        end
    end
    Env.check_errors()
end)

T.case("the pen leaves no ink under the Book button and presses nothing when it slides off", function()
    local c = open_at(3)
    local count = #c.note.elements
    -- A stroke from the page across the button: it is in the note, but the
    -- button is painted again over it.
    Env.stroke({ 200, BACKING_Y, 100, BACKING_Y, 30, BACKING_Y, 2, BACKING_Y })
    T.eq(#c.note.elements, count + 1, "the stroke is in the note")
    T.truthy(PageReader.ink_at(c, 100, BACKING_Y), "ink on the page")
    T.falsy(PageReader.ink_at(c, BACKING_X, BACKING_Y), "none on the button's white square")
    -- The eraser and the lasso treat what lies under it as hidden.
    T.falsy(c:in_ink_area(BOOK_X, BOOK_Y), "hidden under the button")
    T.falsy(c:in_ink_area(BACKING_X, 3 * 76 - 2), "to its lower edge")
    T.truthy(c:in_ink_area(BACKING_X, 3 * 76 + 10), "the page below it")
    -- A pen that goes down on the button and lifts on the page draws
    -- nothing and presses nothing.
    Env.stroke({ BOOK_X, BOOK_Y, 200, 300, 300, 400 })
    T.eq(#c.note.elements, count + 1, "no stroke from the button")
    T.eq(Canvas.current(), c, "still open")
    close(c)
end)

T.case("with Lock on the Book button still answers a finger tap", function()
    local c = open_at(3)
    c:on_button("lock")
    T.truthy(c.state.pan_lock)
    finger_tap(c, 300, 400)
    T.eq(Canvas.current(), c, "a tap on the page does nothing")
    finger_tap(c, BOOK_X, BOOK_Y)
    T.eq(Canvas.current(), nil, "the Book button closes the canvas")
    c = open_at(3)
    c:on_button("lock")
    T.falsy(c.state.pan_lock)
    close(c)
end)

T.case("zoom reset: back to the zoom the canvas opened with, after zooming, a page turn and Turn", function()
    local c = open_at(3)
    local opened = c.view.scale
    T.near(opened, 0.75, 1e-12, "the reader's scale")
    T.eq(c:start_scale(), opened)
    c:on_button("side")
    -- A pinch and a pan, then the button with a finger.
    c:onTouch()
    c:onSpread(nil, { span = 180, start_span = 100, start_pos = { x = 300, y = 400 }, pos = { x = 300, y = 400 } })
    Env.advance(1)
    c:onTouch()
    Env.advance(0.1)
    c:onPan(nil, { relative = { x = -60, y = 40 } })
    c:onPanRelease()
    Env.advance(1)
    T.truthy(c.view.scale > opened * 1.5, "zoomed in")
    local mx, my = c.view:to_canvas(c.sw / 2, c.sh / 2)
    local r = c.toolbar:side_cell_rect("zoom_reset")
    finger_tap(c, r[1] + r[3] / 2, r[2] + r[4] / 2)
    Env.advance(1)
    T.eq(c.view.scale, opened)
    local nx, ny = c.view:to_canvas(c.sw / 2, c.sh / 2)
    T.near(nx, mx, 1e-9, "the middle of the screen stays")
    T.near(ny, my, 1e-9)
    -- A page turn keeps the view; the opening zoom holds on the next page.
    c:on_button("zoom_in")
    key("RPgFwd")
    T.eq(c.note.page.n, 4)
    c:on_button("zoom_out")
    c:on_button("zoom_out")
    c:on_button("zoom_reset")
    T.eq(c.view.scale, opened, "on the next page")
    -- Turn keeps it too.
    c:on_button("rotate")
    c:on_button("zoom_in")
    c:on_button("zoom_reset")
    T.eq(c.view.scale, opened, "sideways")
    c:on_button("rotate")
    c:on_button("side")
    Env.advance(1)
    Env.tick()
    Env.shows_full_render(c, "after zoom reset")
    close(c)
end)

T.case("the pen draws in a normal note afterwards, and is the reader's again after it", function()
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and not c.pages)
    T.eq(c.toolbar:corner_cells(), 2, "no Book button in a note that is not beside a page")
    T.eq(c.toolbar:hit(BOOK_X, BOOK_Y, c.state), nil)
    Env.stroke({ 100, 300, 200, 320 })
    T.eq(#c.note.elements, 1, "the stroke is in the note")
    close(c)
    T.eq(Env.input.stylus_callback, nil)
end)

Env.check_errors()
Env.done = true
os.exit(T.report() and 0 or 1)
