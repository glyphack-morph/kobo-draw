--[[
Smoke test of notes beside a page opened from the reader (page_notes.lua)
and of turning pages in the page canvas (canvas_pages.lua): the real
main.lua and canvas_widget.lua over the stand-ins of tests/smoke_env.lua,
with the fake reader of smoke_book.lua given what page_notes.lua reads of
KoboDraw's reader:
  - a ReaderView stand-in with state, visible_area and page_scroll
    (vendor/koreader/frontend/apps/reader/modules/readerview.lua, as
    smoke_page_overlay.lua has it),
  - the document of tests/fake_document.lua with getPageCount,
  - touch zones as InputContainer:registerTouchZones orders them
    (ui/widget/container/inputcontainer.lua: a zone runs before the ids
    in its overrides) and onGesture walks them (line 266: the first
    handler that returns true keeps the gesture), with readerpaging's
    "paging_swipe" zone (readerpaging.lua, line 131) turning the page.
A pen swipe is the pen's samples through the stylus callback, as
input.lua's routeStylusEvents passes them, then the swipe the gesture
detector reports for it: its time is the time of the frame the contact
lifted in (gesturedetector.lua, Contact:handleSwipe at line 907). A
finger swipe has no pen samples.

Also the pure parts of page_notes.lua: the placement and the pen rule.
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
local Messages = require("kobodraw.messages")
local NotesBrowser = require("kobodraw.notes_browser")
local PageNotes = require("kobodraw.page_notes")
local FakeDocument = dofile(tests_dir .. "/fake_document.lua")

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

T.case("the pen rule: a sideways swipe ending in the frame the pen lifted in", function()
    T.eq((PageNotes.pen_swipe({ direction = "west", time = 5 }, 5)), "right", "to the left: canvas on the right")
    T.eq((PageNotes.pen_swipe({ direction = "east", time = 5 }, 5)), "left")
    local side, why = PageNotes.pen_swipe({ direction = "west", time = 6 }, 5)
    T.eq(side, nil, "another frame: a finger")
    T.truthy(why:find("no pen"), why)
    T.eq((PageNotes.pen_swipe({ direction = "west", time = 5 }, nil)), nil, "no pen lift seen")
    side, why = PageNotes.pen_swipe({ direction = "north", time = 5 }, 5)
    T.eq(side, nil, "up or down stays KOReader's")
    T.truthy(why:find("not sideways"), why)
    T.eq((PageNotes.pen_swipe({ direction = "northwest", time = 5 }, 5)), nil, "a diagonal stays KOReader's")
end)

-- The reader.

local book_file = Env.data_dir .. "/Mechanics.pdf"
io.open(book_file, "wb"):close()

local function new_reader(o)
    local reader = Env.new_reader(o)
    if reader.paging then
        local doc = FakeDocument.new{ pages = 10 }
        for k, v in pairs(doc) do
            reader.document[k] = v
        end
        function reader.document:getPageCount() return self.pages end
        reader.document.getNativePageDimensions = doc.getNativePageDimensions
    end
    -- The page at zoom 1.5: 450 by 630 pixels, 75 from the left and 20
    -- from the top (ReaderView's state and visible_area).
    reader.view = {
        page_scroll = false, page_gap = { height = 8 }, page_states = {},
        state = { page = o.page or 3, zoom = 1.5, offset = { x = 75, y = 20 }, rotation = 0 },
        visible_area = { x = 0, y = 0, w = 450, h = 630 },
    }
    -- registerTouchZones: a zone runs before the zones it overrides.
    reader.zones = {}
    function reader:registerTouchZones(list)
        for _, z in ipairs(list) do
            local at = #self.zones + 1
            for i, other in ipairs(self.zones) do
                for _, id in ipairs(z.overrides or {}) do
                    if other.id == id and i < at then
                        at = i
                    end
                end
            end
            table.insert(self.zones, at, z)
        end
    end
    -- readerpaging.lua: in continuous mode a pan that starts up or down
    -- scrolls the page (onPan, line 405) before the detector knows the
    -- contact is a swipe; a module that keeps the swipe sends
    -- HandledAsSwipe, which puts the page back (onHandledAsSwipe, line
    -- 525). pan_scroll(dy) is such a pan.
    function reader:pan_scroll(dy)
        self.panned_from = self.panned_from or self.view.state.offset.y
        self.view.state.offset.y = self.view.state.offset.y - dy
    end
    local handle = reader.handleEvent
    function reader:handleEvent(ev)
        if ev.name == "HandledAsSwipe" and self.panned_from then
            self.view.state.offset.y, self.panned_from = self.panned_from, nil
        end
        return handle(self, ev)
    end
    -- readerpaging's swipe zone: a swipe to the left turns forward; the
    -- gestures plugin's multiswipe zone (plugins/gestures.koplugin,
    -- setupGesture) keeps every multiswipe.
    reader:registerTouchZones({ {
        id = "paging_swipe", ges = "swipe",
        handler = function(ges)
            reader:handleEvent(Event:new("GotoViewRel", ges.direction == "west" and 1 or -1))
            return true
        end,
    }, {
        id = "multiswipe", ges = "multiswipe",
        handler = function() return true end,
    } })
    -- onGesture: the first zone whose handler returns true keeps it.
    function reader:gesture(ges)
        for _, z in ipairs(self.zones) do
            if z.ges == ges.ges and z.handler(ges) then
                return z.id
            end
        end
    end
    return reader
end

local reader = new_reader{ file = book_file, page = 3, title = "Mechanics" }
Env.ReaderUI.instance = reader
local doc = reader.document
local plugin = KoboDraw:new{ ui = reader }
local store, settings = plugin.shared.store, plugin.shared.settings
local book = plugin:open_book()
plugin:onReaderReady()
local observer = Env.input.stylus_callback

-- What the canvas told the reader about pages it left, and the reader's
-- page at that moment.
local lefts = {}
local real_page_left = plugin.page_left
function plugin:page_left(b, n)
    lefts[#lefts + 1] = { n = n, reader_at = reader:getCurrentPage() }
    return real_page_left(self, b, n)
end

-- A swipe made with the pen from (x1, y) to (x2, y): the pen's samples,
-- then the gesture with the time of the frame the pen lifted in. kind is
-- "swipe" or "multiswipe" (a stroke that bent on the way).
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

local function close(c)
    c:onClose()
    Env.tick()
    Env.check_errors()
end

local function key(name, repeated)
    Env.UIManager:sendEvent(Event:new(repeated and "KeyRepeat" or "KeyPress", Env.key(name)))
    Env.tick()
    Env.check_errors()
end

local function info_texts()
    local out = {}
    for _, w in ipairs(Env.widgets_of("info")) do
        out[#out + 1] = w.text
    end
    return out
end

local function has_text(text)
    for _, t in ipairs(info_texts()) do
        if t == text then
            return true
        end
    end
    return false
end

-- Black pixels in the canvas buffer around a screen point.
local function ink_at(c, x, y)
    for dy = -2, 2 do
        for dx = -2, 2 do
            local p = c.canvas_bb:getPixel(x + dx, y + dy):getColorRGB32()
            if p.r < 80 and p.g < 80 and p.b < 80 then
                return true
            end
        end
    end
    return false
end

local function page_files()
    local n = 0
    for _ in pairs(store:book_pages(book)) do
        n = n + 1
    end
    return n
end

T.case("the observer is in the reader's pen callback and the swipe zone runs first", function()
    T.truthy(observer, "installed at ReaderReady")
    local ids = {}
    for _, z in ipairs(reader.zones) do
        ids[#ids + 1] = z.id
    end
    T.eq(table.concat(ids, " "), PageNotes.ZONE .. " " .. PageNotes.ZONE .. "_multi paging_swipe multiswipe")
end)

T.case("a finger swipe turns the page and opens nothing", function()
    local before = #reader.events
    T.eq(finger_swipe(500, 100, 400, "west"), "paging_swipe")
    T.eq(Canvas.current(), nil)
    T.eq(reader.events[before + 1].name, "GotoViewRel")
end)

T.case("a pen swipe to the left opens the canvas on the right at the reader's scale", function()
    local renders = #doc.draws
    T.eq(pen_swipe(500, 100, 400, "west"), PageNotes.ZONE)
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
    T.truthy(Env.input.stylus_callback ~= observer, "the canvas has the pen")
    close(c)
    T.eq(Env.input.stylus_callback, observer, "the observer is back")
    T.eq(page_files(), 0, "a page only looked at leaves no file")
end)

T.case("a pen swipe whose first pans scrolled the reader: the page is put back before the canvas reads it", function()
    reader:pan_scroll(70)
    T.eq(pen_swipe(500, 100, 400, "west"), PageNotes.ZONE)
    local c = Canvas.current()
    T.truthy(c and c.pages, "a page canvas")
    T.eq(reader.panned_from, nil, "the reader heard that the swipe was kept")
    T.near(select(2, c.view:to_screen(0, 0)), 20, 1e-9, "the page's top where the reader showed it before the pen")
    close(c)
end)

T.case("a pen swipe to the right opens the canvas on the left", function()
    pen_swipe(100, 500, 400, "east")
    local c = Canvas.current()
    T.near((c.view:to_screen(0, 0)), 400, 1e-9, "the page's left edge at two thirds")
    close(c)
end)

T.case("a pen stroke that bent on the way opens the canvas when it went sideways overall", function()
    T.eq(pen_swipe(500, 100, 400, "west", "multiswipe"), PageNotes.ZONE .. "_multi")
    local c = Canvas.current()
    T.truthy(c and c.pages, "a page canvas")
    T.near((c.view:to_screen(600, 0)), 200, 1e-9, "on the right, as for a swipe")
    close(c)
    T.eq(pen_swipe(300, 300, 400, "north", "multiswipe"), "multiswipe", "up overall: the gestures plugin's")
    T.eq(finger_swipe(500, 100, 400, "west", "multiswipe"), "multiswipe", "a finger's: the gestures plugin's")
    T.eq(Canvas.current(), nil)
end)

T.case("a pen swipe up or down stays KOReader's", function()
    T.eq(pen_swipe(300, 300, 400, "north"), "paging_swipe", "the reader's zone has it")
    T.eq(Canvas.current(), nil)
end)

T.case("debug logging: one line per swipe with its direction and why", function()
    local logger = require("logger")
    local lines = {}
    local real = logger.info
    logger.info = function(...) lines[#lines + 1] = table.concat({ ... }, " ") end
    settings:set("debug_log", true)
    finger_swipe(500, 100, 400, "west")
    settings:set("debug_log", false)
    logger.info = real
    T.eq(#lines, 1)
    T.truthy(lines[1]:find("west", 1, true) and lines[1]:find("no pen", 1, true), lines[1])
end)

T.case("the menu entry and the action open it with the canvas on the right", function()
    local entry
    for _, item in ipairs(plugin:book_menu_items()) do
        if item.text == "Notes beside this page" then
            entry = item
        end
    end
    T.truthy(entry, "in the Draw book menu")
    entry.callback()
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and c.pages)
    T.near((c.view:to_screen(600, 0)), 200, 1e-9)
    close(c)
    T.truthy(plugin:onKoboDrawPageNotes(), "the action")
    Env.tick()
    c = Canvas.current()
    T.truthy(c and c.pages)
    close(c)
end)

T.case("a reflowable book says that only fixed pages have them, and gets no pen swipe", function()
    local epub = new_reader{ file = Env.data_dir .. "/novel.epub", epub = true }
    local p = KoboDraw:new{ ui = epub }
    local zones = #epub.zones
    p:onReaderReady()
    T.eq(#epub.zones, zones, "no swipe zone")
    T.eq(Env.input.stylus_callback, observer, "the pen callback stays as it was")
    T.truthy(p:onKoboDrawPageNotes())
    Env.tick()
    T.eq(Canvas.current(), nil)
    T.truthy(has_text(Messages.fixed_pages_only()), "the action says why")
    Env.dismiss("info")
    for _, item in ipairs(p:book_menu_items()) do
        if item.text == "Notes beside this page" then
            item.callback()
        end
    end
    Env.tick()
    T.truthy(has_text(Messages.fixed_pages_only()), "the menu entry says why")
    Env.dismiss("info")
end)

T.case("write, turn: the note is on disk with its ink, the next page shows at the same view, one render", function()
    lefts = {}
    pen_swipe(500, 100, 400, "west")
    local c = Canvas.current()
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

T.case("a page note deleted from Pages with notes while its canvas is open is not written back", function()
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

T.case("the pen draws in a normal note afterwards, and the observer is back after it", function()
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and not c.pages)
    Env.stroke({ 100, 300, 200, 320 })
    T.eq(#c.note.elements, 1, "the stroke is in the note")
    close(c)
    T.eq(Env.input.stylus_callback, observer)
end)

T.case("closing the book takes the observer out; without stylus callbacks nothing is installed", function()
    plugin:onCloseDocument()
    T.eq(Env.input.stylus_callback, nil)
    local register = Env.input.registerStylusCallback
    Env.input.registerStylusCallback = nil
    local r = new_reader{ file = book_file, page = 3 }
    local p = KoboDraw:new{ ui = r }
    local zones = #r.zones
    p:onReaderReady()
    T.eq(#r.zones, zones, "no swipe zone")
    T.eq(r:gesture{ ges = "swipe", direction = "west", time = Env.clock }, "paging_swipe")
    Env.input.registerStylusCallback = register
end)

Env.check_errors()
Env.done = true
os.exit(T.report() and 0 or 1)
