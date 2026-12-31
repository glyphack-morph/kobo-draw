--[[
Smoke test of Pen writes on the page (page_ink.lua, a test version): the
real main.lua, page_notes.lua, page_overlay.lua and page_ink.lua over the
stand-ins of tests/smoke_env.lua, with the fake reader of
tests/page_reader.lua (a PDF page at zoom 1.5) shown as the only window
and pen samples through the stylus callback as KOReader's input loop
sends them.

With the setting on (the default) a pen stroke on the page is kept from
KOReader, drawn at once into the screen and refreshed fast, put into the
page's note in page units and saved once the pen is away; the reader's
repaint shows exactly the stored ink; a finger gesture while the pen
writes is dropped; the eraser end erases; a page turn, closing the book,
sleep and turning the setting off save a stroke in progress first; a
change from the hub meanwhile is kept with the stroke; Draw on this page
shows the same ink. Nothing changes without a stroke. A dialog over the
reader, the pen key that pans and a flowing book in scroll mode leave the
pen to KOReader; with the key held a sideways swipe opens the canvas. Off,
the pen swipe opens the canvas as before. Run on its own:

  luajit tests/smoke_page_ink.lua
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_page_ink.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Blitbuffer = require("ffi/blitbuffer")
local Canvas = require("kobodraw.canvas_widget")
local Event = require("ui/event")
local Ink = require("kobodraw.ink")
local Messages = require("kobodraw.messages")
local PageNotes = require("kobodraw.page_notes")
local PageOverlay = require("kobodraw.page_overlay")
local PagePoint = require("kobodraw.page_point")
local PageReader = dofile(tests_dir .. "/page_reader.lua")

local UIManager = Env.UIManager
local Screen = Env.Screen

local book_file = Env.data_dir .. "/Mechanics.pdf"
io.open(book_file, "wb"):close()

-- The reader: page 3 at zoom 1.5, its top left corner at (75, 20), 450 by
-- 630 pixels (page_reader.lua); its paint is white, then the view modules
-- (readerview.lua's paintTo), so the overlay's ink is all there is.
local function new_reader(o)
    local reader = PageReader.new_reader(Env, o)
    local view = reader.view
    view.view_modules = {}
    function view:registerViewModule(name, widget)
        widget.view = self
        widget.ui = reader
        self.view_modules[name] = widget
    end
    function reader:paintTo(bb, x, y)
        bb:fill(Blitbuffer.COLOR_WHITE)
        for _, m in pairs(view.view_modules) do
            m:paintTo(bb, x, y)
        end
    end
    return reader
end

local reader = new_reader{ file = book_file, page = 3, title = "Mechanics" }
Env.ReaderUI.instance = reader
local plugin = KoboDraw:new{ ui = reader }
local store, settings = plugin.shared.store, plugin.shared.settings
settings:set("page_notes", "page")
local book = plugin:open_book()
UIManager:show(reader)
plugin:onReaderReady()
local overlay = PageOverlay.of(reader)

-- What the reader was asked to repaint, and what the hub was told.
local dirty = {}
local set_dirty = UIManager.setDirty
function UIManager:setDirty(widget, refreshtype, region)
    if widget == reader then
        local mode, rect, dither = refreshtype, region, nil
        if type(refreshtype) == "function" then
            mode, rect, dither = refreshtype()
        end
        dirty[#dirty + 1] = { mode = mode, region = rect, dither = dither }
    end
    return set_dirty(self, widget, refreshtype, region)
end
local told_hub = {}
local sync = plugin.shared.sync
function sync:send_saved(id)
    told_hub[#told_hub + 1] = id
end

local PLACE = { page = 3, zoom = 1.5, ox = 75, oy = 20, x = 75, y = 20, w = 450, h = 630 }

local function dark(bb, x, y)
    local c = bb:getPixel(x, y):getColorRGB32()
    return c.r < 0x80 and c.g < 0x80 and c.b < 0x80
end

local function files()
    local n = 0
    for _ in pairs(store:book_pages(book)) do
        n = n + 1
    end
    return n
end

-- A stroke along points { x, y, ... }, the pen held down (no lift).
local function draw(points)
    local taken = Env.pen_down(points[1], points[2])
    for i = 3, #points, 2 do
        taken = Env.pen_move(points[i], points[i + 1]) and taken
    end
    return taken
end

local function lift(x, y)
    local taken = Env.pen_up(x, y)
    Env.tick()
    return taken
end

-- The reader's repaint into a fresh buffer, for comparing with the screen.
local function fresh_paint()
    local bb = Blitbuffer.new(600, 800, Blitbuffer.TYPE_BBRGB32)
    reader:paintTo(bb, 0, 0)
    return bb
end

T.case("the setting is on by default: the reader's pen callback is in, no swipe zone keeps the plain pen", function()
    T.truthy(settings:get("pen_on_page"))
    T.truthy(PageNotes.ink_on(plugin))
    T.truthy(Env.input.stylus_callback, "a stylus callback")
    T.truthy(overlay, "the overlay")
end)

T.case("nothing changes without a stroke: hover, nothing written, nothing repainted, no hold", function()
    local refreshes = #Screen.refreshes
    T.eq(Env.pen_sample(300, 300, 0), false, "hover is KOReader's")
    Env.advance(3)
    T.eq(files(), 0)
    T.eq(#dirty, 0)
    T.eq(#Screen.refreshes, refreshes)
    T.eq(next(overlay.held), nil)
end)

local first_id
T.case("a pen stroke on the page: kept from KOReader, drawn at once, saved in page units once the pen is away", function()
    local refreshes = #Screen.refreshes
    T.eq(Env.hooks.InputEvent, nil)
    T.truthy(draw({ 200, 300, 260, 320, 320, 300, 380, 310 }), "kept from KOReader")
    T.eq(Env.hooks.InputEvent, 1, "but its timers count it as a use of the tablet")
    T.truthy(dark(Screen.bb, 290, 310), "the live ink is in the screen buffer")
    T.truthy(#Screen.refreshes > refreshes, "refreshed while the pen moves")
    T.eq(Screen.refreshes[#Screen.refreshes].kind, "Fast", "with the live ink refresh (DU by default)")
    T.truthy(lift(380, 310))
    T.eq(files(), 0, "nothing written while the pen is near")
    local held = overlay.held[PageOverlay.held_key(nil, 3)]
    T.truthy(held and held.note, "the overlay paints the held note")
    T.eq(#held.note.elements, 1)
    Env.advance(3)
    T.eq(files(), 1, "saved once the pen was away")
    first_id = store:find_page(book, 3)
    local note = store:load(first_id)
    T.eq(note.page.n, 3)
    T.eq(note.page.w, 600)
    T.eq(#note.elements, 1)
    local el = note.elements[1]
    local px, py = PagePoint.view(PLACE, 300, note.page):to_canvas(200, 300)
    T.near(el.x, px, 0.01, "the first point in page units")
    T.near(el.y, py, 0.01)
    T.eq(el.strokeColor, settings:get("color"), "the pen colour of the settings")
    T.eq(el.strokeWidth, settings:get("width"))
    T.eq(#el.points, 4)
    T.same(told_hub, { first_id }, "the hub hears of it")
    T.eq(next(overlay.held), nil, "the overlay let go")
end)

T.case("after the clean refresh delay the reader repaints the stroke's rect: exactly the stored ink, no ghost", function()
    T.truthy(#dirty >= 1, "a repaint was asked for")
    local d = dirty[#dirty]
    T.eq(d.mode, "ui")
    T.truthy(d.region.x <= 200 and d.region.x + d.region.w >= 380, "over the stroke")
    local fresh = fresh_paint()
    T.eq(Env.differing(Screen.bb, fresh, 0, 0, 600, 800), 0, "the screen is the reader's paint")
    T.truthy(dark(Screen.bb, 290, 310), "with the stroke")
    fresh:free()
    dirty = {}
end)

-- Fingers as KOReader's gesture detector has them: `contacts` are those
-- that rest on the screen, by slot. land() is a finger coming down, lift_off()
-- one leaving with the gesture `ges` (nil for none), gesture() any other.
-- Each says whether the reader got the gesture.
local contacts = {}
Env.input.gesture_detector = { active_contacts = contacts }
local function gesture(ges, at)
    local before = #reader.events
    reader:handleEvent(Event:new("Gesture", { ges = ges, pos = { x = 500, y = 700 }, time = at or Env.clock }))
    return #reader.events > before
end
local function land(slot)
    contacts[slot] = { initial_tev = { timev = Env.clock } }
    return gesture("touch")
end
local function lift_off(slot, ges)
    contacts[slot] = nil
    return gesture(ges)
end
local function finger_taps()
    land(0)
    Env.advance(0.05)
    return lift_off(0, "tap")
end

T.case("a finger gesture while the pen writes, or just after it lifted, is dropped; later it reaches the reader", function()
    draw({ 100, 500, 140, 520 })
    T.falsy(finger_taps(), "dropped while the pen writes")
    lift(140, 520)
    Env.advance(0.1)
    T.falsy(finger_taps(), "dropped just after")
    Env.advance(1.5)
    T.truthy(finger_taps(), "a finger later reaches the reader")
    Env.advance(3)
    T.eq(#store:load(first_id).elements, 2, "the second stroke went into the same note")
end)

-- A stroke that leaves no ink behind, so the cases after these count on
-- the same strokes: the eraser end on an empty part of the page.
local function pen_works()
    Env.pen_tool = 2
    draw({ 420, 100, 440, 100 })
    lift(440, 100)
    Env.pen_tool = 1
end

T.case("without a palm a finger is heard as soon as the pen was away for a moment", function()
    pen_works()
    Env.advance(0.4)
    T.truthy(finger_taps())
    Env.advance(3)
end)

T.case("a palm that rests on after the pen left is dropped when it lifts at last, the next finger is not", function()
    T.truthy(land(0), "the hand came first: nobody knows yet")
    Env.advance(0.6)
    pen_works()
    Env.advance(2)
    T.falsy(lift_off(0, "hold_release"), "the hand that wrote")
    T.truthy(finger_taps(), "a finger")
    Env.advance(3)
end)

T.case("a palm that rolls over the screen as it leaves turns no page", function()
    land(0)
    pen_works()
    Env.advance(2)
    T.falsy(land(1), "another part of the hand comes down")
    Env.advance(0.05)
    T.falsy(lift_off(1, "tap"))
    T.falsy(lift_off(0, "swipe"))
    T.truthy(finger_taps(), "a finger")
    Env.advance(3)
end)

T.case("a hand that moves on to the next word is still the palm", function()
    land(0)
    pen_works()
    Env.advance(0.1)
    T.falsy(lift_off(0, "pan_release"))
    Env.advance(0.6)
    T.falsy(finger_taps(), "the hand lands before the pen does")
    Env.advance(1.2)
    T.truthy(finger_taps(), "a finger")
    Env.advance(3)
end)

T.case("a palm under a pen that only hovers selects no word", function()
    T.truthy(land(0))
    Env.advance(0.3)
    Env.pen_sample(300, 300, 0)
    Env.advance(0.2)
    T.falsy(gesture("hold"))
    Env.advance(2)
    T.falsy(lift_off(0, "hold_release"))
    T.truthy(finger_taps(), "a finger")
    Env.advance(3)
end)

T.case("a hand left on the screen long after the pen is a finger again", function()
    land(0)
    pen_works()
    Env.advance(11)
    T.truthy(gesture("pan"))
    lift_off(0, "pan_release")
end)

T.case("two fingers that land in one go long after the pen reach the reader", function()
    pen_works()
    Env.advance(2)
    contacts[0] = { initial_tev = { timev = Env.clock } }
    contacts[1] = { initial_tev = { timev = Env.clock } }
    T.truthy(gesture("touch"))
    T.truthy(gesture("touch"))
    T.truthy(gesture("two_finger_pan"))
    contacts[0], contacts[1] = nil, nil
    Env.advance(3)
end)

T.case("what the pen does with the key that pans held is KOReader's, also over a resting palm", function()
    land(0)
    pen_works()
    Env.advance(0.4)
    Env.input.stylus_highlighter_active = true
    T.eq(settings:get("pan_button"), "btn332", "the key that pans")
    T.falsy(Env.pen_down(300, 300), "left to KOReader")
    contacts[4] = { initial_tev = { timev = Env.clock } }
    T.truthy(gesture("touch"))
    T.falsy(Env.pen_move(340, 300))
    T.truthy(gesture("pan"))
    T.falsy(Env.pen_up(340, 300))
    local lifted = Env.clock
    Env.input.stylus_highlighter_active = false
    -- The slow tablet: the pen is seen again before the swipe is handled.
    Env.advance(0.05)
    Env.pen_sample(340, 300, 0)
    contacts[4] = nil
    T.truthy(gesture("swipe", lifted))
    T.falsy(lift_off(0, "hold_release"), "the hand still is the palm")
    Env.advance(3)
    Env.advance(3)
end)

T.case("a word the palm selected before the pen came is let go once the stroke is done", function()
    local hl = reader.highlight
    local real_clear, cleared, timer = hl.clear, 0, 0
    hl.hold_pos = { page = 3, x = 1, y = 1 }
    hl.clear = function(self) cleared, self.hold_pos = cleared + 1, nil end
    hl._resetHoldTimer = function(__, clear) timer = timer + (clear and 1 or 0) end
    land(0)
    draw({ 100, 500, 140, 520 })
    T.eq(cleared, 0, "nothing is painted under the pen")
    lift(140, 520)
    Env.advance(3)
    T.eq(cleared, 1)
    T.eq(timer, 1, "nor does a long hold come")
    T.falsy(lift_off(0, "hold_release"), "and no dictionary opens")
    hl.clear, hl._resetHoldTimer = real_clear, nil
    Env.pen_tool = 2
    draw({ 120, 490, 120, 530 })
    lift(120, 530)
    Env.pen_tool = 1
    Env.advance(3)
    T.eq(#store:load(first_id).elements, 1, "erased again with the short stroke before it")
    draw({ 100, 500, 140, 520 })
    lift(140, 520)
    Env.advance(3)
end)

T.case("the eraser end erases the strokes it touches", function()
    Env.pen_tool = 2
    T.truthy(draw({ 120, 490, 120, 530 }), "kept from KOReader")
    lift(120, 530)
    Env.pen_tool = 1
    T.eq(#overlay.held[PageOverlay.held_key(nil, 3)].note.elements, 1, "the short stroke is gone, the long one stays")
    Env.advance(3)
    T.eq(#store:load(first_id).elements, 1)
end)

T.case("the eraser end touching nothing holds nothing and writes nothing", function()
    local saved = #told_hub
    Env.pen_tool = 2
    draw({ 420, 100, 440, 100 })
    lift(440, 100)
    Env.pen_tool = 1
    T.eq(next(overlay.held), nil)
    Env.advance(3)
    T.eq(#told_hub, saved, "nothing saved")
end)

T.case("a page turn while the pen writes saves the stroke first; the rest of that contact is not a new stroke", function()
    draw({ 200, 600, 300, 620 })
    plugin:onPageUpdate(4)
    T.eq(#store:load(first_id).elements, 2, "on disk at once")
    T.truthy(Env.pen_move(320, 630), "the rest of the contact stays away from KOReader")
    lift(320, 630)
    T.eq(next(overlay.held), nil, "no second stroke")
end)

T.case("sleep and turning the setting off save a stroke in progress", function()
    draw({ 200, 640, 300, 650 })
    plugin:onSuspend()
    T.eq(io.open(store:changes_path(first_id), "rb"), nil, "the note file is whole: the note is closed again")
    T.eq(#store:load(first_id).elements, 3)
    lift(300, 650)
    draw({ 200, 560, 300, 570 })
    plugin:toggle_page_ink()
    T.eq(#store:load(first_id).elements, 4, "saved before the ink went out")
    T.falsy(PageNotes.ink_on(plugin))
    lift(300, 570)
    plugin:toggle_page_ink()
    T.truthy(PageNotes.ink_on(plugin))
end)

T.case("a change from the hub to a held note keeps both the hub's change and the stroke", function()
    draw({ 150, 200, 250, 210 })
    lift(250, 210)
    local disk = store:load(first_id)
    local n = #disk.elements
    T.truthy(store:apply_remote(first_id, { { t = "delete", note = first_id, ids = { disk.elements[1].id } } }),
        "the hub deleted the first stroke")
    T.truthy(overlay:held_stale(3), "the held note knows")
    -- The Mac's clock is ahead.
    local mac = store:load(first_id)
    mac.updated = mac.updated + 500
    store:save(mac)
    Env.advance(3)
    local after = store:load(first_id)
    T.eq(after.updated, mac.updated + 1, "newer than the hub's copy, so the stroke is sent")
    T.eq(#after.elements, n, "the hub's deletion and the new stroke: one less, one more")
    T.eq(after.by_id[disk.elements[1].id], nil, "the hub's deletion kept")
end)

T.case("a page note deleted on the Mac: ink not saved yet keeps it; once gone the pen starts a new note", function()
    local id = store:find_page(book, 3)
    local function mac_deletes()
        return #store.deleted:take({ { id = id, updated = os.time() + 1000, at = 1 } }, "a Mac")
    end
    reader:paintTo(Screen.bb, 0, 0)
    T.truthy(overlay.shown[3] and overlay.shown[3].id == id, "the reader shows it")
    draw({ 200, 400, 260, 420 })
    lift(260, 420)
    T.eq(mac_deletes(), 0, "the pen's note is held")
    -- The notes list saves it first, so a Delete there has it all.
    local count = #overlay.held[PageOverlay.held_key(nil, 3)].note.elements
    plugin:show_browser()
    T.eq(#store:load(id).elements, count, "saved before the list shows")
    UIManager:close(Env.top())
    Env.tick()

    local all = 0
    local real = UIManager.setDirty
    function UIManager:setDirty(widget, ...)
        all = all + (widget == "all" and 1 or 0)
        return real(self, widget, ...)
    end
    T.truthy(overlay.shown[3])
    T.eq(mac_deletes(), 1)
    UIManager.setDirty = real
    T.eq(all, 1, "the page is painted again without it")
    T.eq(overlay.shown[3], nil)
    draw({ 200, 500, 260, 520 })
    lift(260, 520)
    Env.advance(3)
    T.falsy(store:exists(id), "not written back")
    local new = store:find_page(book, 3)
    T.truthy(new and new ~= id)
    T.eq(#store:load(new).elements, 1)
    -- For the cases after this one.
    store.deleted:put({ new })
    T.truthy(store.deleted:restore({ id }))
end)

T.case("Draw on this page right after a stroke shows the same ink, editable there", function()
    draw({ 150, 250, 250, 260 })
    lift(250, 260)
    local held = #overlay.held[PageOverlay.held_key(nil, 3)].note.elements
    plugin:onKoboDrawPageNotes()
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and c.pages, "a page canvas")
    T.eq(c.note.id, first_id)
    T.eq(#c.note.elements, held, "the stroke is in the canvas")
    PageReader.close(c)
    T.eq(Env.input.stylus_callback ~= nil, true, "the reader's callback is back")
    T.truthy(draw({ 100, 100, 120, 120 }), "and the pen writes on the page again")
    lift(120, 120)
    Env.advance(3)
end)

T.case("a dialog over the reader: the pen is KOReader's", function()
    local dialog = { modal = true, handleEvent = function() end }
    UIManager:show(dialog)
    T.eq(Env.pen_down(300, 300), false)
    T.eq(Env.pen_move(320, 300), false, "the whole contact")
    Env.pen_up(320, 300)
    UIManager:close(dialog)
    Env.tick()
    T.eq(next(overlay.held), nil)
end)

T.case("off the page, the pen is KOReader's", function()
    T.eq(Env.pen_down(20, 700), false, "left of the page")
    Env.pen_up(20, 700)
end)

T.case("with the pen key that pans held the pen is KOReader's, and a sideways swipe with it opens the canvas", function()
    Env.input.stylus_highlighter_active = true
    T.eq(Env.pen_down(500, 400), false)
    Env.pen_move(300, 400)
    Env.pen_up(100, 400)
    Env.input.stylus_highlighter_active = false
    local kept = reader:gesture{ ges = "swipe", direction = "west", time = Env.clock,
        pos = { x = 500, y = 400 }, end_pos = { x = 100, y = 400 } }
    Env.tick()
    T.eq(kept, PageNotes.ZONE)
    local c = Canvas.current()
    T.truthy(c and c.pages, "the page canvas opened")
    PageReader.close(c)
    -- Without the key the stroke is ink: a swipe the detector made of
    -- some other contact lifting in that frame opens nothing.
    draw({ 500, 450, 100, 450 })
    lift(100, 450)
    T.eq(reader:gesture{ ges = "swipe", direction = "west", time = Env.clock,
        pos = { x = 500, y = 450 }, end_pos = { x = 100, y = 450 } }, "paging_swipe")
    T.eq(Canvas.current(), nil)
    Env.tick()
    Env.advance(3)
end)

T.case("the Draw book menu entry shows the state and turns it off: the pen swipe opens the canvas as before", function()
    local entry = plugin:book_menu_items()[3]
    T.eq(entry.text, "Pen writes on the page")
    T.truthy(entry.checked_func())
    entry.callback()
    T.falsy(entry.checked_func())
    T.falsy(PageNotes.ink_on(plugin))
    Env.pen_down(500, 400)
    Env.pen_move(300, 400)
    Env.pen_up(100, 400)
    local kept = reader:gesture{ ges = "swipe", direction = "west", time = Env.clock,
        pos = { x = 500, y = 400 }, end_pos = { x = 100, y = 400 } }
    Env.tick()
    T.eq(kept, PageNotes.ZONE)
    PageReader.close(Canvas.current())
    T.truthy(plugin:onKoboDrawPageInk(), "the Dispatcher action turns it on again")
    T.truthy(settings:get("pen_on_page"))
    T.truthy(PageNotes.ink_on(plugin))
end)

T.case("a save that fails keeps the stroke on the page, says so once and tries again", function()
    local before = #store:load(first_id).elements
    local save = store.save
    store.save = function() return nil, "disk full" end
    draw({ 200, 380, 300, 390 })
    lift(300, 390)
    Env.advance(5)
    T.truthy(PageReader.has_text(Messages.page_ink_not_saved("disk full")), "said")
    T.truthy(overlay.held[PageOverlay.held_key(nil, 3)], "still painted from memory")
    Env.dismiss("info")
    local shown = #Env.widgets
    Env.advance(5)
    T.eq(#Env.widgets_of("info", shown + 1), 0, "said once")
    store.save = save
    Env.advance(3)
    T.eq(#store:load(first_id).elements, before + 1, "saved once it can be")
    T.eq(next(overlay.held), nil)
end)

-- The raw sequences KOReader's input gives on a Kobo (pen_input.lua): its
-- slot keeps a tool it rewrote while a pen key was held, keeps the contact
-- id of a hover it does not drop, and routes a finger in its pen slot.
local function elements()
    local h = overlay.held[PageOverlay.held_key(nil, 3)]
    return h and #h.note.elements or #store:load(first_id).elements
end

T.case("after the key that erases was held once (slot.tool left as the eraser) the tip writes, and slot.tool is the pen again", function()
    local before = elements()
    Env.slot_tool = 2
    local seen
    local callback = Env.input.stylus_callback
    Env.input.stylus_callback = function(input, slot)
        local r = callback(input, slot)
        seen = slot.tool
        return r
    end
    T.truthy(draw({ 100, 150, 160, 150 }), "kept")
    lift(160, 150)
    Env.input.stylus_callback = callback
    Env.slot_tool = nil
    T.eq(seen, 1, "slot.tool put back to the pen")
    T.eq(elements(), before + 1, "a stroke, not an erasure")
    Env.advance(3)
end)

T.case("a hover KOReader does not drop (slot.tool left as the highlighter, a contact id) writes nothing", function()
    local before, saved = elements(), #told_hub
    Env.slot_tool, Env.hover_id = 3, true
    T.eq(Env.pen_sample(300, 200, 0), false, "hover is KOReader's")
    T.eq(Env.pen_move(340, 210, 0), false)
    Env.pen_up(340, 210)
    Env.slot_tool, Env.hover_id = nil, nil
    Env.tick()
    T.eq(next(overlay.held), nil, "nothing held")
    Env.advance(3)
    T.eq(elements(), before)
    T.eq(#told_hub, saved)
end)

T.case("the eraser end hovering erases nothing along its path", function()
    local before = elements()
    Env.pen_tool, Env.hover_id = 2, true
    Env.pen_sample(90, 145, 0)
    Env.pen_move(170, 155, 0)
    Env.pen_up(170, 155)
    Env.pen_tool, Env.hover_id = 1, nil
    Env.tick()
    Env.advance(3)
    T.eq(elements(), before, "the stroke under the hover stays")
end)

T.case("a finger (or palm) in KOReader's pen slot is not the pen", function()
    local before = elements()
    Env.pen_tool = 0
    T.eq(Env.pen_down(300, 250), false)
    T.eq(Env.pen_move(340, 260), false)
    Env.pen_up(340, 260)
    Env.pen_tool = 1
    Env.tick()
    Env.advance(3)
    T.eq(elements(), before)
end)

T.case("a contact left to KOReader whose lift never came: the next contact is decided anew", function()
    T.eq(Env.pen_down(20, 700), false, "off the page")
    Env.pen_id = Env.pen_id + 1
    T.truthy(draw({ 200, 100, 260, 100 }), "a new contact on the page is ink")
    lift(260, 100)
    Env.advance(3)
end)

T.case("a toast over the reader: the pen still writes under it", function()
    local toast = { toast = true, handleEvent = function() end }
    UIManager:show(toast)
    local before = elements()
    T.truthy(draw({ 200, 120, 260, 120 }), "kept")
    lift(260, 120)
    UIManager:close(toast)
    Env.tick()
    T.eq(elements(), before + 1)
    Env.advance(3)
end)

T.case("after the overlay failed the pen is KOReader's: no ink that would never show", function()
    overlay.failed = true
    T.eq(Env.pen_down(300, 300), false)
    Env.pen_up(300, 300)
    overlay.failed = false
    Env.tick()
    T.eq(next(overlay.held), nil)
end)

T.case("a reflowed PDF: said once, the pen is KOReader's", function()
    reader.document.configurable = { text_wrap = 1 }
    T.eq(Env.pen_down(300, 300), false)
    Env.pen_up(300, 300)
    Env.tick()
    T.truthy(PageReader.has_text(Messages.page_ink_unready()), "said")
    Env.dismiss("info")
    -- The words lie elsewhere now: the page's ink is not painted over them.
    local reflowed = fresh_paint()
    reader.document.configurable = nil
    local whole = fresh_paint()
    local white = Blitbuffer.new(600, 800, whole:getType())
    white:fill(Blitbuffer.COLOR_WHITE)
    T.truthy(Env.differing(whole, white, 0, 0, 600, 800) > 0, "ink on the page")
    T.eq(Env.differing(reflowed, white, 0, 0, 600, 800), 0, "ink over the reflowed page")
    T.truthy(draw({ 200, 130, 260, 130 }), "not reflowed: ink again")
    lift(260, 130)
    Env.advance(3)
end)

T.case("an error in the pen code gives the rest of that contact to KOReader, logged once", function()
    local PageInk = require("kobodraw.page_ink")
    local move = PageInk.pen_move
    PageInk.pen_move = function() error("broken") end
    local errors = #Env.errors
    T.truthy(Env.pen_down(200, 140), "the touch was ink")
    T.eq(Env.pen_move(220, 140), false, "the failing sample is KOReader's")
    T.eq(Env.pen_move(240, 140), false, "and the rest of the contact")
    Env.pen_up(240, 140)
    PageInk.pen_move = move
    T.eq(#Env.errors, errors + 1, "logged once")
    table.remove(Env.errors)
    T.truthy(draw({ 200, 140, 260, 140 }), "the next contact is ink again")
    lift(260, 140)
    Env.advance(3)
end)

T.case("closing the book saves a stroke in progress and takes the callback out", function()
    local before = #store:load(first_id).elements
    draw({ 200, 400, 300, 420 })
    plugin:onCloseDocument()
    T.eq(#store:load(first_id).elements, before + 1)
    T.eq(Env.input.stylus_callback, nil)
    Env.pen_up(300, 420)
    UIManager:close(reader)
end)

T.case("a flowing book in scroll mode: said once, the pen is KOReader's, nothing written", function()
    local epub = Env.data_dir .. "/Novel.epub"
    io.open(epub, "wb"):close()
    local r = new_reader{ file = epub, page = 3, title = "Novel", epub = true }
    Env.ReaderUI.instance = r
    local p = KoboDraw:new{ ui = r }
    UIManager:show(r)
    p:onReaderReady()
    PageReader.scroll(r, 3200)
    T.eq(Env.pen_down(300, 300), false)
    Env.pen_up(300, 300)
    Env.tick()
    T.truthy(PageReader.has_text(Messages.page_ink_unready(true)), "said")
    Env.dismiss("info")
    local infos = #Env.widgets_of("info")
    T.eq(Env.pen_down(300, 300), false)
    Env.pen_up(300, 300)
    Env.tick()
    T.eq(#Env.widgets_of("info"), infos, "said once")
    PageReader.scroll(r, nil)
    T.truthy(draw({ 100, 300, 200, 300 }), "in page mode the pen writes")
    lift(200, 300)
    p:onCloseDocument()
    local pages = store:book_pages(p:open_book(), require("kobodraw.flowing_page").layout(r.document))
    T.truthy(pages[3], "the page note of the flowing page")
end)

T.case("a flowing book: a new note all erased, then another font size, then the same page number: the stroke is kept", function()
    -- Page 5: the books of the fake reader are one book to the store.
    local epub = Env.data_dir .. "/Poems.epub"
    io.open(epub, "wb"):close()
    local r = new_reader{ file = epub, page = 5, title = "Poems", epub = true }
    Env.ReaderUI.instance = r
    local p = KoboDraw:new{ ui = r }
    UIManager:show(r)
    p:onReaderReady()
    local FlowingPage = require("kobodraw.flowing_page")
    local old = FlowingPage.layout(r.document)
    T.truthy(draw({ 100, 300, 200, 300 }), "written")
    lift(200, 300)
    Env.pen_tool = 2
    T.truthy(draw({ 100, 300, 200, 300 }), "erased")
    lift(200, 300)
    Env.pen_tool = 1
    r.document.size = r.document.size + 4
    local new = FlowingPage.layout(r.document)
    T.truthy(new ~= old, "another layout")
    T.truthy(draw({ 100, 400, 200, 400 }), "written on page 5 of the new layout")
    lift(200, 400)
    Env.advance(3)
    local book = p:open_book()
    local pages = store:book_pages(book, new)
    T.truthy(pages[5], "the note of page 5 of the new layout is on disk")
    T.eq(#store:load(pages[5].id).elements, 1, "with the stroke")
    T.eq(store:book_pages(book, old)[5].empty, true, "the note of the old layout stays, empty")
    local o = PageOverlay.of(r)
    T.eq(next(o.held), nil, "nothing held any more")
    T.truthy(draw({ 100, 500, 200, 500 }), "and the next stroke there")
    lift(200, 500)
    p:onCloseDocument()
    T.eq(#store:load(pages[5].id).elements, 2, "kept too")
    UIManager:close(r)
end)

T.case("notes sent before sleep or for another plugin: ink not saved yet is saved first; a stroke in progress is not cut", function()
    local handlers, slept_with = UIManager.event_handlers, nil
    local on_disk
    handlers.Suspend = function() slept_with = on_disk or "nothing sent" end
    local file = Env.data_dir .. "/Send.pdf"
    io.open(file, "wb"):close()
    local r = new_reader{ file = file, page = 3, title = "Send", md5 = "md5send" }
    Env.ReaderUI.instance = r
    local p = KoboDraw:new{ ui = r }
    UIManager:show(r)
    p:onReaderReady()
    local SyncClient = require("kobodraw.sync")
    local shared = p.shared
    local net, push, wifi = shared.net, SyncClient.sync, Env.NetworkMgr.wifi
    shared.net = { socket = net.socket, ssl = {} }
    shared.macs:add{ fingerprint = string.rep("ab", 32), token = "t", hub = "Studio", host = "192.168.1.20" }
    Env.NetworkMgr.wifi = true
    SyncClient.sync = function()
        local page = store:book_pages(p:open_book())[3]
        on_disk = page and #store:load(page.id).elements
        return { ok = true, sent = 1, total = 1, mac = { hub = "Studio" } }
    end
    local function ask()
        local answer
        p:onKoboDrawSendNotes(function(result) answer = result end)
        return answer
    end
    T.truthy(draw({ 100, 300, 200, 300 }), "written")
    T.eq(ask().reason, "busy", "the pen is down")
    T.eq(on_disk, nil, "nothing sent")
    lift(200, 300)
    T.eq(next(store:book_pages(p:open_book())), nil, "not on disk yet")
    T.same(ask(), { ok = true, sent = 1 })
    T.eq(on_disk, 1, "saved before the notes went")
    shared.settings:set("send_before_sleep", true)
    on_disk = nil
    T.truthy(draw({ 100, 400, 200, 400 }), "written")
    handlers.Suspend()
    T.eq(slept_with, "nothing sent", "the pen is down")
    lift(200, 400)
    handlers.Suspend()
    T.eq(slept_with, 2, "saved and sent before the device sleeps")
    shared.settings:set("send_before_sleep", false)
    SyncClient.sync, shared.net, Env.NetworkMgr.wifi = push, net, wifi
    p:onCloseDocument()
    UIManager:close(r)
end)

T.case("the note of a page gets the link of its book: a new one at once, one from before with its next save", function()
    local file = Env.data_dir .. "/Linked.pdf"
    io.open(file, "wb"):close()
    local function open_with(identifiers)
        local r = new_reader{ file = file, page = 3, title = "Linked", md5 = "md5linked", identifiers = identifiers }
        Env.ReaderUI.instance = r
        local p = KoboDraw:new{ ui = r }
        UIManager:show(r)
        p:onReaderReady()
        return p, r
    end
    local function write(y)
        T.truthy(draw({ 100, y, 200, y }), "written")
        lift(200, y)
        Env.advance(3)
    end
    local function shut(p, r)
        p:onCloseDocument()
        UIManager:close(r)
    end
    local p, r = open_with(nil)
    write(300)
    local id = store:book_pages(p:open_book())[3].id
    T.eq(store:load(id).book.link, nil)
    shut(p, r)
    p, r = open_with("ISBN:978 123\nsomeapp:https://ex.org/a?b=1")
    T.eq(p:open_book().link, "https://ex.org/a?b=1")
    T.eq(store:load(id).book.link, nil, "opening the book writes nothing")
    local before = store:load(id).updated
    Env.advance(2)
    write(340)
    local note = store:load(id)
    T.eq(note.book.link, "https://ex.org/a?b=1")
    T.eq(#note.elements, 2, "both strokes")
    T.truthy(note.updated > before, "newer, so the hub gets it")
    T.truthy(store:encode(note):find('"link":"https://ex.org/a?b=1"', 1, true)
        or store:encode(note):find('"link":"https:\\/\\/ex.org\\/a?b=1"', 1, true), "in what goes to the hub")
    r.page, r.paging.current_page = 4, 4
    shut(p, r)
end)

T.case("a flowing book: a saved page gets its picture and anchor; background work waits for the pen; an outside write is kept", function()
    -- Page 7: the books of the fake reader are one book to the store.
    local epub = Env.data_dir .. "/Gallery.epub"
    io.open(epub, "wb"):close()
    local r = new_reader{ file = epub, page = 7, title = "Gallery", epub = true }
    Env.ReaderUI.instance = r
    local p = KoboDraw:new{ ui = r }
    UIManager:show(r)
    p:onReaderReady()
    local FlowingPage = require("kobodraw.flowing_page")
    local layout = FlowingPage.layout(r.document)
    local book = p:open_book()
    T.truthy(draw({ 100, 300, 200, 300 }), "written")
    lift(200, 300)
    T.eq(PageNotes.pen_busy(), "ink", "the pen holds a note")
    T.eq(select(2, p.highlight_pages:ready()), "ink", "the pages with highlights wait")
    Env.advance(2.5)
    local id = store:book_pages(book, layout)[7].id
    -- The reader shows the note as saved: its anchor came with the stroke,
    -- its picture comes later.
    T.truthy(store:load(id).page.anchor, "the anchor with the first save")
    T.eq(store:load(id).page.picture, nil, "the picture not yet")
    r:paintTo(Screen.bb, 0, 0)
    Env.advance(PageNotes.PICTURE_WAIT + 1)
    local note = store:load(id)
    T.truthy(note.page.picture and store:has_file(id, note.page.picture), "the picture of its page")
    T.truthy(note.page.anchor, "and its anchor still")
    T.eq(PageNotes.pen_busy(), nil)
    -- A stroke now goes into the note as filled in, not the copy the
    -- reader showed before.
    local picture = note.page.picture
    T.truthy(draw({ 100, 350, 200, 350 }), "written")
    lift(200, 350)
    Env.advance(2.5)
    note = store:load(id)
    T.eq(#note.elements, 2, "saved")
    T.truthy(note.page.anchor, "the anchor stays")
    T.eq(note.page.picture, picture, "the picture stays")
    Env.advance(PageNotes.PICTURE_WAIT + 1)
    -- While the pen holds the note, a picture that is gone waits.
    os.remove(store:page_picture(note))
    T.truthy(draw({ 100, 400, 200, 400 }), "written again")
    lift(200, 400)
    PageNotes.wake(p)
    Env.advance(PageNotes.PICTURE_WAIT + 0.1)
    T.falsy(store:has_file(id, store:load(id).page.picture), "not while the pen holds the note")
    -- Someone else writes the note meanwhile (the pages with highlights):
    -- the held copy is stale, the save keeps that write and the stroke.
    local other = store:load(id)
    other:apply(Ink.change({}, { require("kobodraw.excalidraw").box("outside", "rectangle", "#1e1e1e", 2, 10, 10, 50, 50, 1, 1) }))
    T.truthy(p.highlight_pages:save(other))
    Env.advance(3)
    note = store:load(id)
    T.truthy(note.by_id.outside, "the outside write is kept")
    T.eq(#note.elements, 4, "with the strokes")
    T.truthy(note.page.anchor, "and the anchor")
    Env.advance(PageNotes.PICTURE_WAIT + 1)
    T.truthy(store:has_file(id, store:load(id).page.picture), "the picture once the pen let go")
    p:onCloseDocument()
    UIManager:close(r)
end)

T.case("a flowing book: the first stroke gives the note its anchor with the first save, also when the font size changes inside the save delay", function()
    -- Page 9: the books of the fake reader are one book to the store.
    local epub = Env.data_dir .. "/Letters.epub"
    io.open(epub, "wb"):close()
    local r = new_reader{ file = epub, page = 9, title = "Letters", epub = true }
    Env.ReaderUI.instance = r
    local p = KoboDraw:new{ ui = r }
    UIManager:show(r)
    p:onReaderReady()
    local FlowingPage = require("kobodraw.flowing_page")
    local doc = r.document
    local old = FlowingPage.layout(doc)
    local book = p:open_book()
    T.truthy(draw({ 100, 300, 200, 300 }), "written")
    lift(200, 300)
    T.eq(store:book_pages(book, old)[9], nil, "not on disk yet")
    -- The font size changes; the reader tells of the page it shows then.
    doc.size = 16
    p:onPageUpdate(9)
    local listed = store:book_pages(book, old)[9]
    T.truthy(listed, "on disk in the old layout")
    local note = store:load(listed.id)
    T.eq(#note.elements, 1)
    T.eq(note.page.anchor and note.page.anchor.from, "/body/w[264]", "where page 9 started")
    T.eq(note.page.anchor.chapter, "Chapter One")
    T.falsy(doc.selected, "crengine keeps no selection")
    local new = FlowingPage.layout(doc)
    local moved = PageOverlay.moved(doc, new, store:page_notes(book))
    T.eq(moved[15] and moved[15][1].id, listed.id, "placed on the page that holds its text now")
    local found
    for __, it in ipairs(PageOverlay.page_items(p:page_notes_opts())) do
        found = found or it.text == "p. 15 (written in another layout)"
    end
    T.truthy(found, "and listed there")
    -- Each note's anchor is of its own layout.
    T.truthy(draw({ 100, 300, 200, 300 }), "written in the new layout")
    lift(200, 300)
    doc.size = 12
    p:onPageUpdate(9)
    note = store:load(store:book_pages(book, new)[9].id)
    T.eq(note.page.anchor.from, "/body/w[144]", "where page 9 of the new layout starts")
    p:onCloseDocument()
    UIManager:close(r)
end)

T.case("a flowing book: a stroke carries the word it was drawn at as soon as it is in the note; a margin, an underline, a page without words", function()
    -- Page 10: the books of the fake reader are one book to the store.
    local epub = Env.data_dir .. "/Words.epub"
    io.open(epub, "wb"):close()
    local r = new_reader{ file = epub, page = 10, title = "Words", epub = true }
    r.document.words_flow = true
    Env.ReaderUI.instance = r
    local p = KoboDraw:new{ ui = r }
    UIManager:show(r)
    p:onReaderReady()
    local FlowingPage = require("kobodraw.flowing_page")
    local WordAnchor = require("kobodraw.word_anchor")
    local doc = r.document
    local layout = FlowingPage.layout(doc)
    local key = PageOverlay.held_key(layout, 10)
    local n = 0
    -- Draws and gives the anchor of the new stroke, before any save.
    local function drawn(points)
        T.truthy(draw(points), "written")
        lift(points[#points - 1], points[#points])
        n = n + 1
        local els = PageOverlay.of(r).held[key].note.elements
        T.eq(#els, n)
        local a = WordAnchor.of(els[n])
        T.truthy(a, "an anchor")
        T.falsy(WordAnchor.stale(els[n], a))
        return a, els[n]
    end
    -- Page 10 draws lines of two words, 20..60 and 70..570, 12 high every
    -- 24 pixels from 30 on.
    local a, el = drawn({ 25, 72, 66, 72, 66, 96, 25, 96, 25, 72 })
    T.eq(store:book_pages(p:open_book(), layout)[10], nil, "nothing on disk yet")
    T.eq(a.from, "/s[12]/p[10]/l[3]/w[1].0")
    T.eq(a.to, "/s[12]/p[10]/l[3]/w[1].1")
    T.same({ a.box[1], a.box[2], a.box[3], a.box[4] }, { 20, 78, 40, 12 }, "the word's box")
    T.eq(a.side, false)
    T.eq(el.customData.kobodraw, true, "the mark of the plugin stays")
    a = drawn({ 4, 300, 14, 312 })
    T.eq(a.side, "left", "in the margin")
    T.eq(a.from, "/s[12]/p[10]/l[12]/w[1].0", "beside its line")
    -- The rest of that remark goes with it, though it reaches the next line.
    a = drawn({ 4, 320, 14, 330 })
    T.eq(a.side, "left")
    T.eq(a.from, "/s[12]/p[10]/l[12]/w[1].0", "one word for one remark")
    -- Line 5 is at 126..138, line 6 at 150..162.
    a = drawn({ 100, 152, 200, 152, 300, 152 })
    T.eq(a.from, "/s[12]/p[10]/l[5]/w[2].0", "a flat stroke at the top of a word underlines the one above")
    a = drawn({ 100, 132, 200, 132, 300, 132 })
    T.eq(a.from, "/s[12]/p[10]/l[5]/w[2].0", "through a word: that word")
    doc.no_words = true
    a = drawn({ 200, 500, 240, 540 })
    T.eq(a.page, true, "a page that is a picture")
    doc.no_words = nil
    T.eq(doc._document.page, 1, "crengine is back where it was")
    T.falsy(doc.selected, "and keeps no selection")
    Env.advance(3)
    local listed = store:book_pages(p:open_book(), layout)[10]
    T.same({ listed.placed, listed.loose }, { 6, 0 })
    -- crengine fails: the stroke is kept, without a word.
    local cre, real = doc._document, doc._document.getTextFromPositions
    cre.getTextFromPositions = function() error("no text") end
    T.truthy(draw({ 200, 600, 240, 640 }), "written")
    lift(240, 640)
    local note = PageOverlay.of(r).held[key].note
    T.eq(#note.elements, 7, "in the note")
    T.eq(WordAnchor.of(note.elements[7]), nil)
    note = nil
    require("kobodraw.page_notes").flush_ink(p)
    T.eq(store:book_pages(p:open_book(), layout)[10].loose, 1, "asked for again another time")
    cre.getTextFromPositions = real
    Env.advance(3)
    note = store:load(listed.id)
    T.eq(#note.elements, 7)
    T.truthy(WordAnchor.of(note.elements[7]), "which is as its picture is made")
    p:onCloseDocument()
    UIManager:close(r)
end)

T.case("a flowing book: ink that could not be saved shows at its word after a font change, also in a reader made anew, and is saved once it can be", function()
    local epub = Env.data_dir .. "/Unsaved.epub"
    io.open(epub, "wb"):close()
    local FlowingPage = require("kobodraw.flowing_page")
    local function open()
        local r = new_reader{ file = epub, page = 14, title = "Unsaved", epub = true }
        r.document.words_flow = true
        Env.ReaderUI.instance = r
        local p = KoboDraw:new{ ui = r }
        UIManager:show(r)
        p:onReaderReady()
        return r, p
    end
    local function shown(r)
        local count = 0
        for n = 1, 30 do
            r:handleEvent(require("ui/event"):new("GotoPage", n))
            r:paintTo(Screen.bb, 0, 0)
            local placed = PageOverlay.of(r).placed
            count = count + (placed and placed.entry and #placed.entry.note.elements or 0)
        end
        return count
    end
    local r, p = open()
    local layout, book = FlowingPage.layout(r.document), p:open_book()
    for __, id in ipairs(store:book_page_ids(book)) do store:delete(id) end
    local save = store.save
    store.save = function() return nil, "disk full" end
    T.truthy(draw({ 100, 204, 200, 206 }), "written")
    lift(200, 206)
    Env.advance(3)
    Env.dismiss("info")
    r.document.size = 16
    T.eq(shown(r), 1, "in the same reader")
    -- KOReader laid the book out again and makes the reader anew.
    p:onCloseDocument()
    p:onCloseWidget()
    UIManager:close(r)
    local r2, p2 = open()
    r2.document.size = 16
    T.eq(shown(r2), 1, "in the new reader")
    Env.dismiss("info")
    -- The disk has room again.
    store.save = save
    p2:onCloseDocument()
    local listed = store:book_pages(book, layout)[14]
    T.truthy(listed, "saved as the book closed")
    T.eq(#store:load(listed.id).elements, 1)
    T.truthy(store:load(listed.id).page.anchor)
    T.eq(next(p2.shared.unsaved), nil)
    UIManager:close(r2)
end)

T.case("ink that could not be saved as the book closed is saved later, into the note as it is then, or by the next reader of the book", function()
    local epub = Env.data_dir .. "/Later.epub"
    io.open(epub, "wb"):close()
    local FlowingPage = require("kobodraw.flowing_page")
    local function open()
        local r = new_reader{ file = epub, page = 14, title = "Later", epub = true }
        Env.ReaderUI.instance = r
        local p = KoboDraw:new{ ui = r }
        UIManager:show(r)
        p:onReaderReady()
        return r, p
    end
    local r, p = open()
    local layout, book = FlowingPage.layout(r.document), p:open_book()
    for __, id in ipairs(store:book_page_ids(book)) do store:delete(id) end
    local function ids()
        local listed = store:book_pages(book, layout)[14]
        return listed and #store:load(listed.id).elements or 0, listed and listed.id
    end
    T.truthy(draw({ 100, 204, 200, 206 }), "written")
    lift(200, 206)
    Env.advance(3)
    T.eq((ids()), 1)
    local save = store.save
    local function fail() store.save = function() return nil, "disk full" end end
    local function shut(reader, plugin)
        plugin:onCloseDocument()
        plugin:onCloseWidget()
        UIManager:close(reader)
        Env.dismiss("info")
    end
    fail()
    draw({ 100, 304, 200, 306 })
    lift(200, 306)
    shut(r, p)
    T.eq((ids()), 1)
    T.truthy(PageNotes.holds(select(2, ids())), "a deletion on the Mac waits for it")
    store.save = save
    local other = store:load(select(2, ids()))
    other:apply(Ink.change({}, { require("kobodraw.excalidraw").box("mac", "rectangle", "#1e1e1e", 2, 10, 10, 50, 50, 1, 1) }))
    assert(store:save(other))
    Env.advance(require("kobodraw.page_ink").RETRY + 1)
    T.eq((ids()), 3, "with no book open")
    T.falsy(PageNotes.holds(select(2, ids())))
    -- Opened again while it still fails: painted, and saved by that reader.
    r, p = open()
    fail()
    draw({ 100, 404, 200, 406 })
    lift(200, 406)
    shut(r, p)
    r, p = open()
    r:paintTo(Screen.bb, 0, 0)
    local held = PageOverlay.of(r).held[PageOverlay.held_key(layout, 14)]
    T.eq(held and #held.note.elements, 4, "still on the page")
    store.save = save
    Env.advance(4)
    T.eq((ids()), 4)
    T.eq(next(PageOverlay.of(r).held), nil)
    shut(r, p)
end)

Env.check_errors()
T.case("parentheses around words of the page: a KOReader highlight, and the two strokes leave the note", function()
    local function run(kind, marks, h, text)
        local file = Env.data_dir .. "/Parens." .. kind
        io.open(file, "wb"):close()
        local r = new_reader{ file = file, page = 3, title = "Parens " .. kind, epub = kind == "epub" }
        r.annotation.annotations = {}
        Env.ReaderUI.instance = r
        local p = KoboDraw:new{ ui = r }
        UIManager:show(r)
        p:onReaderReady()
        local layout = require("kobodraw.flowing_page").layout(r.document)
        local function pen(pts)
            draw(pts)
            lift(pts[#pts - 1], pts[#pts])
        end
        local function mark(i)
            pen(T.paren(marks[i][1], marks[i][2], marks[i][3], h))
        end
        local function ink()
            Env.advance(3)
            local listed = store:book_pages(p:open_book(), layout)[3]
            local n = 0
            for _, el in ipairs(listed and store:load(listed.id).elements or {}) do
                if el.type == "freedraw" then n = n + 1 end
            end
            return n
        end
        local list = r.annotation.annotations
        mark(1)
        T.eq(#list, 0, kind .. ": one alone makes nothing")
        T.eq(ink(), 1, kind .. ": and stays")
        -- The first is saved by now: the second finds it in the stored note.
        mark(2)
        T.eq(#list, 1, kind .. ": a highlight")
        T.eq(list[1].text, text)
        T.eq(ink(), 0, kind .. ": both strokes left the note")
        -- Both before the first save, the ) first; the words have it already.
        mark(2)
        mark(1)
        T.eq(#list, 1, kind .. ": no second one")
        T.eq(ink(), 2, kind .. ": the ink stays")
        table.remove(list)
        -- KOReader does not keep it: the ink stays.
        local save = r.highlight.saveHighlight
        r.highlight.saveHighlight = function() error("not kept") end
        mark(1)
        r.highlight.saveHighlight = save
        T.eq(#list, 0)
        T.eq(ink(), 3, kind .. ": not kept, so the ink stays")
        settings:set("paren_highlights", false)
        mark(1)
        settings:set("paren_highlights", true)
        T.eq(#list, 0, kind .. ": off")
        T.eq(ink(), 4)
        mark(2)
        T.eq(#list, 1, kind .. ": on again")
        T.eq(ink(), 3)
        -- Two bars around words.
        for _, m in ipairs(marks) do
            pen({ m[2], m[3] - h / 2 + 24, m[2], m[3] + 24, m[2], m[3] + h / 2 + 24 })
        end
        T.eq(#list, 1, kind .. ": bars do nothing")
        T.eq(ink(), 5)
        p:onCloseDocument()
        p:onCloseWidget()
        UIManager:close(r)
        Env.check_errors()
    end
    -- Page 3, line 7 at y 174..186, line 8 at 198..210: word 1 at 20..32,
    -- word 2 at 42..570.
    run("epub", { { "(", 14, 180 }, { ")", 37, 204 } }, 16, "p3l7w1 p3l7w2 p3l8w1")
    -- Line 2 (page y 90..100), its words at 90..140 and 160..210, on the
    -- screen at zoom 1.5 from (75, 20).
    run("pdf", { { "(", 75 + 85 * 1.5, 20 + 95 * 1.5 }, { ")", 75 + 215 * 1.5, 20 + 95 * 1.5 } }, 20, "2.1 2.2")
end)

Env.done = true
os.exit(T.report() and 0 or 1)
