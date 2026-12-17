--[[
Smoke test of page notes in the reader (page_overlay.lua): the real
main.lua over the stand-ins of tests/smoke_env.lua, with the fake reader
of smoke_book.lua given a ReaderView stand-in that has the fields the
overlay reads (vendor/koreader/frontend/apps/reader/modules/readerview.lua:
state, visible_area, page_scroll, page_states, page_gap; registerViewModule
at line 167 and the view module loop of paintTo at line 258) and a
document with getNativePageDimensions (document.lua, line 139). Also the
pure functions of the module (placement, transform, flag decision).
Run on its own:

  luajit tests/smoke_page_overlay.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_page_overlay.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Ink = require("kobodraw.ink")
local PageOverlay = require("kobodraw.page_overlay")
local X = require("kobodraw.excalidraw")
local Blitbuffer = Env.Blitbuffer

-- Pure functions.

T.case("a single page is placed as getSinglePageRect places it", function()
    local view = { state = { page = 3, zoom = 2, offset = { x = 10, y = 20 }, rotation = 0 },
        visible_area = { x = 100, y = 50, w = 500, h = 700 } }
    local places = PageOverlay.places(view, 0, 0)
    T.eq(#places, 1)
    local p = places[1]
    T.same(p, { page = 3, zoom = 2, ox = -90, oy = -30, x = 10, y = 20, w = 500, h = 700 })
    -- A native point (px, py) at x + offset.x + px * zoom - visible_area.x.
    local view_t, x, y, w, h = PageOverlay.layout(p, 1000, { w = 500, h = 700 })
    T.eq(view_t.scale, 4, "zoom * native width / page width")
    local sx, sy = view_t:to_screen(25, 10)
    T.near(sx, 10 + 50 * 2 - 100, 1e-9)
    T.near(sy, 20 + 20 * 2 - 50, 1e-9)
    T.same({ x, y, w, h }, { 10, 20, 500, 700 }, "the page fills the area shown")
    -- Turned pages are left alone.
    view.state.rotation = 90
    T.eq(#PageOverlay.places(view, 0, 0), 0)
end)

T.case("a small page is clipped to its own rect; nothing when it is scrolled away", function()
    local place = { page = 1, zoom = 0.5, ox = 150, oy = 100, x = 150, y = 100, w = 300, h = 400 }
    local view, x, y, w, h = PageOverlay.layout(place, 600, { w = 1200, h = 1500 })
    T.eq(view.scale, 0.25)
    T.same({ x, y, w, h }, { 150, 100, 300, 375 }, "the note's page is shorter than the area")
    T.eq(PageOverlay.layout({ page = 1, zoom = 1, ox = 0, oy = -2000, x = 0, y = 0, w = 600, h = 800 }, 600,
        { w = 600, h = 800 }), nil)
end)

T.case("continuous mode places each page below the ones before it", function()
    local view = { page_scroll = true, page_gap = { height = 8 }, page_states = {
        { page = 3, zoom = 1, offset = { x = 0, y = 0 }, rotation = 0, visible_area = { x = 0, y = 600, w = 600, h = 200 } },
        { page = 4, zoom = 1, offset = { x = 0, y = 0 }, rotation = 0, visible_area = { x = 0, y = 0, w = 600, h = 592 } },
    } }
    local places = PageOverlay.places(view, 0, 0)
    T.eq(#places, 2)
    T.eq(places[1].oy, -600)
    T.eq(places[2].y, 208)
    T.eq(places[2].oy, 208)
end)

T.case("flags: ink beside the page on either side", function()
    local note = Ink.new_note{ id = "n", clock = function() return 1 end }
    local page = { n = 1, w = 600, h = 800 }
    T.same({ PageOverlay.sides(note, page) }, { false, false })
    note:apply(Ink.change({}, { X.box("on", "rectangle", "#1e1e1e", 2, 10, 10, 60, 60, 1, 1) }))
    T.same({ PageOverlay.sides(note, page) }, { false, false })
    note:apply(Ink.change({}, { X.box("l", "rectangle", "#1e1e1e", 2, -80, 10, -30, 60, 2, 1) }))
    T.same({ PageOverlay.sides(note, page) }, { true, false })
    note:apply(Ink.change({}, { X.box("r", "rectangle", "#1e1e1e", 2, 580, 10, 630, 60, 3, 1) }))
    T.same({ PageOverlay.sides(note, page) }, { true, true })
    local x, y, w, h = PageOverlay.flag_rect("left", 10, 20, 500, 20, 10)
    T.same({ x, y, w, h }, { 10, 60, 20, 60 })
    x, y = PageOverlay.flag_rect("right", 10, 20, 500, -300, 10)
    T.same({ x, y }, { 490, 60 }, "a page scrolled up: below the top of the area")
end)

-- The reader.

local book_file = Env.data_dir .. "/Mechanics.pdf"
io.open(book_file, "wb"):close()
local reader = Env.new_reader{ file = book_file, page = 3, title = "Mechanics" }
Env.ReaderUI.instance = reader
local native_calls = 0
local NATIVE = { w = 1200, h = 1600 }
function reader.document.getNativePageDimensions(_, n)
    native_calls = native_calls + 1
    if reader.native_fails then
        error("no page " .. n)
    end
    return { w = NATIVE.w, h = NATIVE.h }
end
local view = {
    view_modules = {},
    page_scroll = false,
    page_gap = { height = 8 },
    page_states = {},
    state = { page = 3, zoom = 0.5, offset = { x = 0, y = 0 }, rotation = 0 },
    visible_area = { x = 0, y = 0, w = 600, h = 800 },
}
-- readerview.lua line 167.
function view:registerViewModule(name, widget)
    widget.view = self
    widget.ui = reader
    self.view_modules[name] = widget
end
reader.view = view

local plugin = KoboDraw:new{ ui = reader }
local store = plugin.shared.store
local book = plugin:open_book()
local overlay = view.view_modules[PageOverlay.NAME]
T.truthy(overlay, "registered as a view module")

local PAGE_GREY = Blitbuffer.ColorRGB32(0xCC, 0xCC, 0xCC, 0xFF)
local bb = Blitbuffer.new(600, 800, Blitbuffer.TYPE_BBRGB32)

-- The reader's paint: the page (grey here), then the view modules
-- (readerview.lua line 258).
local function paint()
    bb:fill(PAGE_GREY)
    for _, m in pairs(view.view_modules) do
        m:paintTo(bb, 0, 0)
    end
end

local function pixel(x, y)
    local c = bb:getPixel(x, y):getColorRGB32()
    return c.r, c.g, c.b
end

local function is_grey(x, y)
    local r, g, b = pixel(x, y)
    return r == 0xCC and g == 0xCC and b == 0xCC
end

local function is_ink(x, y)
    local r, g, b = pixel(x, y)
    return r < 0x40 and g < 0x40 and b < 0x40
end

local function is_flag(x, y)
    local r, g, b = pixel(x, y)
    return r == 0x19 and g == 0x71 and b == 0xc2
end

-- Counts note loads and index lookups.
local loads, lookups = 0, 0
local load, book_pages = store.load, store.book_pages
store.load = function(self, id) loads = loads + 1; return load(self, id) end
store.book_pages = function(self, b) lookups = lookups + 1; return book_pages(self, b) end

local function box(id, x, y, w, h)
    return X.box(id, "rectangle", "#1e1e1e", 2, x, y, x + w, y + h, 1, 1)
end

-- Page 3: a 600 wide note page on a 1200 wide native page, a square on
-- the page at 100..200 and one beside it on the left.
local p3 = assert(store:new_page(os.time(), book, { n = 3, w = 600, h = 800 }))
p3:apply(Ink.change({}, { box("on", 100, 100, 100, 100), box("left", -60, 300, 40, 40) }))
assert(store:save(p3))

T.case("ink shows on the page at the right place for two zooms, the page around it untouched", function()
    -- Zoom 0.5: note units are screen pixels.
    paint()
    T.truthy(is_ink(100, 150), "left edge of the square")
    T.truthy(is_ink(200, 150), "right edge")
    T.truthy(is_grey(150, 150), "inside the square: the page")
    T.truthy(is_grey(300, 500), "elsewhere: the page")
    T.truthy(is_flag(3, 60), "a flag on the left")
    T.falsy(is_flag(596, 60), "none on the right")
    -- Zoom 1, panned to (100, 50): scale 2, the square at 100..300, 150..350.
    view.state.zoom = 1
    view.visible_area = { x = 100, y = 50, w = 600, h = 800 }
    PageOverlay.changed(book, 3)
    paint()
    T.truthy(is_ink(100, 250), "left edge after zoom and pan")
    T.truthy(is_ink(300, 250), "right edge")
    T.truthy(is_ink(200, 150), "top edge")
    T.truthy(is_grey(200, 250), "inside")
    T.truthy(is_grey(60, 250), "left of the square")
    -- A small page in the middle: zoom 0.25 with offsets, scale 0.5,
    -- the page at 150..450, 100..500.
    view.state.zoom = 0.25
    view.state.offset = { x = 150, y = 100 }
    view.visible_area = { x = 0, y = 0, w = 300, h = 400 }
    paint()
    T.truthy(is_ink(200, 175), "the square at 200..250")
    T.truthy(is_grey(225, 175), "inside")
    T.truthy(is_grey(130, 260), "ink beside the page is not painted beside it")
    T.truthy(is_flag(152, 160), "the flag at the page's left edge, near its top")
    T.truthy(is_grey(140, 160), "not outside the page")
    Env.check_errors()
end)

T.case("a second paint reads no file; a page without a note costs one lookup", function()
    paint()
    loads, lookups, native_calls = 0, 0, 0
    paint()
    T.eq(loads, 0, "the note is held")
    T.eq(lookups, 1)
    view.state.page = 5
    paint()
    T.eq(loads, 0, "no note, no load")
    T.eq(lookups, 2, "one lookup per paint")
    T.eq(native_calls, 1, "the page size was only asked for page 3")
    T.same(overlay.shown, {}, "page 3 is let go")
    for x = 0, 599, 7 do
        for y = 0, 799, 7 do
            assert(is_grey(x, y), "page 5 is untouched")
        end
    end
    view.state.page = 3
    paint()
    T.eq(loads, 1, "page 3 is read again when it shows again")
end)

T.case("changed() makes new ink show; the right flag comes with it", function()
    view.state.zoom = 0.5
    view.state.offset = { x = 0, y = 0 }
    view.visible_area = { x = 0, y = 0, w = 600, h = 800 }
    paint()
    T.truthy(is_grey(400, 450))
    -- The page canvas writes and saves.
    local note = assert(store:load(p3.id))
    note:apply(Ink.change({}, { box("new", 380, 400, 100, 100), box("right", 640, 300, 40, 40) }))
    assert(store:save(note))
    paint()
    T.truthy(is_grey(380, 450), "the held note until changed()")
    PageOverlay.changed(book, 3)
    paint()
    T.truthy(is_ink(380, 450), "the new square")
    T.truthy(is_flag(597, 60), "a flag on the right")
    Env.check_errors()
end)

T.case("continuous mode: every page shown gets its ink", function()
    local p4 = assert(store:new_page(os.time() + 1, book, { n = 4, w = 600, h = 800 }))
    p4:apply(Ink.change({}, { box("p4", 100, 100, 100, 100) }))
    assert(store:save(p4))
    view.page_scroll = true
    view.page_states = {
        { page = 3, zoom = 0.5, offset = { x = 0, y = 0 }, rotation = 0, visible_area = { x = 0, y = 400, w = 600, h = 400 } },
        { page = 4, zoom = 0.5, offset = { x = 0, y = 0 }, rotation = 0, visible_area = { x = 0, y = 0, w = 600, h = 392 } },
    }
    paint()
    T.truthy(is_ink(380, 50), "page 3's new square, scrolled up by 400")
    T.truthy(is_ink(100, 408 + 150), "page 4's square below the gap")
    T.truthy(is_grey(100, 150), "page 3's first square is scrolled away")
    view.page_scroll = false
    Env.check_errors()
end)

T.case("a page note that cannot be read: no ink, both flags", function()
    local p9 = assert(store:new_page(os.time() + 2, book, { n = 9, w = 600, h = 800 }))
    p9:apply(Ink.change({}, { box("p9", 100, 100, 100, 100) }))
    assert(store:save(p9))
    store:list()
    local f = assert(io.open(store:path(p9.id), "wb"))
    f:write("{ cut")
    f:close()
    view.state.page = 9
    paint()
    T.truthy(is_grey(100, 150), "no ink")
    T.truthy(is_flag(3, 60), "left flag")
    T.truthy(is_flag(597, 60), "right flag")
    store:delete(p9.id)
    view.state.page = 3
    Env.check_errors()
end)

T.case("Pages with notes: in page order, tap goes to the page, hold deletes after one question", function()
    local empty = assert(store:new_page(os.time() + 3, book, { n = 7, w = 600, h = 800 }))
    assert(store:save(empty))
    local entry
    for _, item in ipairs(plugin:book_menu_items()) do
        if item.text == "Pages with notes" then
            entry = item
        end
    end
    T.truthy(entry, "in the book menu")
    local items = entry.sub_item_table_func()
    local texts = {}
    for i, item in ipairs(items) do
        texts[i] = item.text
    end
    T.same(texts, { "p. 3", "p. 4", "p. 7 (empty)" })
    items[3].callback()
    T.eq(reader.page, 7, "went to page 7")
    local menu = { item_table = items, updates = 0 }
    function menu:updateItems() self.updates = self.updates + 1 end
    items[1].hold_callback(menu, items[1])
    Env.tick()
    T.eq(Env.top().kind, "confirm")
    T.truthy(Env.top().text:find("Mechanics p. 3", 1, true), "the question names the page")
    T.truthy(store:find_page(book, 3), "nothing deleted before the answer")
    Env.press("Delete")
    T.eq(store:find_page(book, 3), nil, "deleted")
    T.eq(#menu.item_table, 2)
    T.eq(menu.updates, 1)
    view.state.page = 3
    paint()
    T.truthy(is_grey(100, 150), "the reader shows no ink there any more")
    Env.check_errors()
end)

T.case("a failure inside the paint never breaks the reader", function()
    view.state.page = 4
    reader.native_fails = true
    paint()
    T.truthy(overlay.failed)
    reader.native_fails = false
    paint()
    T.truthy(is_grey(100, 150), "nothing painted after a failure")
    Env.check_errors()
end)

T.case("a reflowable book gets no overlay and the list says why", function()
    local epub = Env.new_reader{ epub = true }
    epub.view = { view_modules = {}, registerViewModule = view.registerViewModule }
    local p = KoboDraw:new{ ui = epub }
    T.eq(next(epub.view.view_modules), nil)
    local items = PageOverlay.menu_items(p:page_notes_opts())
    T.eq(#items, 1)
    T.eq(items[1].enabled, false)
end)

T.case("cost of a page with 300 strokes", function()
    local p20 = assert(store:new_page(os.time() + 4, book, { n = 20, w = 600, h = 800 }))
    local els = {}
    math.randomseed(3)
    for i = 1, 300 do
        local xs, ys, ps = {}, {}, {}
        local x0, y0 = math.random(20, 560), math.random(20, 760)
        for k = 1, 30 do
            xs[k], ys[k], ps[k] = x0 + k * 1.5, y0 + math.sin(k / 3) * 8, 0.5
        end
        els[i] = X.freedraw("s" .. i, "#1e1e1e", 2, xs, ys, ps, i, 1)
    end
    p20:apply(Ink.change({}, els))
    assert(store:save(p20))
    overlay.failed = false
    view.state = { page = 20, zoom = 0.5, offset = { x = 0, y = 0 }, rotation = 0 }
    view.visible_area = { x = 0, y = 0, w = 600, h = 800 }
    -- Timed as the device runs it, with the JIT on (the last case, so no
    -- pixel comparison depends on it).
    jit.on()
    local n = 20
    local t0 = os.clock()
    for _ = 1, n do
        overlay:load(p20.id).images:free()
    end
    local load_ms = (os.clock() - t0) * 1000 / n
    paint()
    t0 = os.clock()
    for _ = 1, n do
        for _, m in pairs(view.view_modules) do
            m:paintTo(bb, 0, 0)
        end
    end
    local ms = (os.clock() - t0) * 1000 / n
    print(string.format("  (300 strokes of 30 points: load %.1f ms, paint %.1f ms here)", load_ms, ms))
    T.falsy(overlay.failed)
    jit.off()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
