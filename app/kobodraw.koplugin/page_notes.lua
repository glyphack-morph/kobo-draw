--[[
Notes beside a page, from the reader: a sideways pen swipe over a page
(with the setting "Pen swipe opens the canvas", on by default), the "Draw
on this page" entry of the Draw book menu or its Dispatcher action opens
the note (book.lua) of the page in the canvas, with the document page
under its ink (page_backdrop.lua), at the reader's scale and height, slid
aside so the empty canvas shows beside it. In the canvas the page keys
turn pages (canvas_pages.lua).

Which side the canvas takes. A swipe drags the page: a swipe to the left
pulls it left and the canvas shows on the right, a swipe to the right on
the left (SWIPE_SIDE). The menu entry and the action, which have no
direction, put it on the side away from the bars (PageNotes.side).
PageNotes.open takes the side it is given, else PageNotes.side.

A flowing book (flowing_page.lua) has a note of each page of each layout:
the notes of the layout shown open and turn here. In scroll mode and with
two pages side by side the pen swipe is left to the reader, and the menu
entry and the action say what to switch and offer the free sheet or a picture of the page (ask_instead); while
KOReader lays the book out again they say to wait. A note of another
layout opens from Notes in this book (open_other) on the picture of
its page that was kept when it was written: after the canvas closed,
or when the owner sends the notes with it open, the page of each note left that is on disk
and has no picture yet, of each note the pages with highlights wrote
(highlight_pages.lua) and of each note without one when its layout shows
(fill_lacking), is drawn in grey into the note's pictures folder
and its page block names it (Store:fill_page; about 75 ms on this
machine). That is a change of the note, sent to the hub with the
picture's bytes, and the Mac's file of the book shows the picture under
the page's ink. Pages still waiting are done at once before notes are sent,
also those of an open canvas (KoboDraw:finish_pages), and when the book
closes (fill_now), and when the Mac was connected as the
canvas closed, what was made after it goes there too (send_after). A note
that has none opens on white and says why.

Its place in the text. The page block gets an anchor (book.lua): the
xpointers of the page's start and end, its text and its chapter
(Pages:anchor_of, the one place that makes it), which hold in every
layout. It is written while the layout surely still shows: with the first
save of what the pen wrote on the page (page_ink.lua), and as the canvas
closes, before the pictures, which wait (Pages:fill_anchors). Each
element gets the word it lies at (word_anchor.lua) as the pen lifts from
the page, or as the canvas closes, and one that was moved since gets a
new one then. A note made before gets both the first time its own layout
shows again (fill_lacking, from the reader's paint, one note per
PICTURE_WAIT and never while a canvas is open). In another layout such a
note is placed at the page that holds its start (PageOverlay.moved): the
reader shows a grey flag there and its ink at the words it was drawn at
(placed_ink.lua), Notes in this book lists
it at that page, and Draw on this page there first asks whether to open
the page's own note of this layout or the old note on its picture
(ask_moved).

One note per book. With all pages on one canvas (the default) the page
canvas is the book canvas: the book's own note lies above page 1 as a
free sheet (canvas_column.lua), so the Free sheet of Notes in this book,
a drawing of a highlight, the notes list and Open last note open the same
canvas as "Draw on this page", at the sheet (open_sheet). Where the column
cannot show (one page at a time, a flowing book in scroll mode, two
pages side by side or being laid out again) the sheet opens alone, as
the ordinary note it is. Nothing is moved or rewritten: the book's note
and its page notes stay the files they were. From the notes list a book
whose sheet is empty opens at the page written on last instead
(open_written), so ink on pages is never met with an empty sheet; where
that page cannot show, a message says where the ink is.

Which swipe was the pen's. KOReader passes every pen contact to a stylus
callback just before its gesture detector sees it
(vendor/koreader/frontend/device/input.lua: routeStylusEvents, called at
SYN_REPORT after every slot of the frame got the frame's time as timev).
The observer installed here keeps no contact from the detector itself
(only the ink written on the page does, below); it notes when the pen
goes down and the time of the frame in which it lifts.
A one finger swipe is reported in the frame its contact lifts, with that
frame's timev as its time (gesturedetector.lua, Contact:handleSwipe). So
a swipe is the pen's exactly when its time is the time of the pen's last
lift. A finger swipe lifts in a frame of its own. A palm resting on the
screen while the pen swipes makes two contacts, which the detector
reports as a two finger gesture, not as a swipe: the canvas then does not
open and KOReader does what it does with that gesture.

The swipe zones cover the whole screen and run before every other swipe
zone of the reader and of the gestures plugin (OVERRIDES): a pen swipe that
goes left or right overall opens the canvas, anything else goes on to them.
A pen stroke that bends on the way (up, then left) is a multiswipe to the
detector, reported like a swipe with its overall direction, so the same
rule decides it. The observer and the zones go in when the reader is
ready and out when it closes, and in or out at once when the setting is
turned on or off (PageNotes.attach, PageNotes.detach); with the setting
off there are neither, and the pen in the reader is KOReader's. While a
canvas holds the pen, the observer goes under it (the canvas hands the
pen back to what it found when it closes). The file manager's instance of
the plugin never installs it, and a KOReader without stylus callbacks gets
neither the observer nor the zones.

Pen writes on the page (page_ink.lua, a test version, on by default).
The same callback asks the ink first, for every pen sample: what the
ink keeps, KOReader never sees. With it on, a sideways pen swipe opens
the canvas only when the pen key that pans in the canvas was held during
the contact (the ink leaves such a contact to KOReader, and the observer
notes the key at its lift); a plain pen stroke is ink. The callback goes
in when either setting is on, the zones only with the swipe setting.
This file decides who has the pen in the reader (PageNotes.attach).
]]

local ButtonDialog = require("ui/widget/buttondialog")
local Device = require("device")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")

local Book = require("kobodraw.book")
local BookUI = require("kobodraw.book_ui")
local Canvas = require("kobodraw.canvas_widget")
local FlowingPage = require("kobodraw.flowing_page")
local Geometry = require("kobodraw.geometry")
local ImageFiles = require("kobodraw.image_files")
local Ink = require("kobodraw.ink")
local Messages = require("kobodraw.messages")
local PageBackdrop = require("kobodraw.page_backdrop")
local PageOverlay = require("kobodraw.page_overlay")
local PageInk = require("kobodraw.page_ink")
local PagePoint = require("kobodraw.page_point")
local PenInput = require("kobodraw.pen_input")
local PlacedInk = require("kobodraw.placed_ink")
local Pairing = require("kobodraw.pairing")
local Paper = require("kobodraw.paper")
local SyncNow = require("kobodraw.sync_now")
local WordAnchor = require("kobodraw.word_anchor")
local util = require("util")
local T = require("ffi/util").template

local min = math.min

local PageNotes = {}

-- The pages of a book as a page canvas turns them (below).
local Pages

-- The share of the screen width the page keeps: with the canvas on the
-- right, the page's right edge is at this share of the width; with the
-- canvas on the left, the page's left edge is at 1 minus it.
PageNotes.SLIDE = 1 / 3

-- Which side of the screen the empty canvas takes: the one away from the
-- bars, so they sit over the page and not over the space to write in
-- (right, or left with the bars on the right for the left hand).
function PageNotes.side(settings)
    return settings:get("bars_right") and "left" or "right"
end

PageNotes.ZONE = "kobodraw_pen_swipe"
-- Every other swipe zone of the reader: readerpaging, readerrolling,
-- readerlink, readerconfig, readermenu, and the gestures plugin's edge and
-- diagonal swipes and its multiswipe zone, whose id is the gesture's name
-- (plugins/gestures.koplugin/main.lua, setupGesture). An id no zone has is
-- left alone.
PageNotes.OVERRIDES = {
    "paging_swipe", "rolling_swipe", "swipe_link",
    "readerconfigmenu_swipe", "readerconfigmenu_ext_swipe", "readermenu_swipe", "readermenu_ext_swipe",
    "one_finger_swipe_left_edge_down", "one_finger_swipe_left_edge_up",
    "one_finger_swipe_right_edge_down", "one_finger_swipe_right_edge_up",
    "one_finger_swipe_top_edge_right", "one_finger_swipe_top_edge_left",
    "one_finger_swipe_bottom_edge_right", "one_finger_swipe_bottom_edge_left",
    "short_diagonal_swipe", "multiswipe",
}

-- Where the canvas goes for a swipe: a swipe to the left drags the page
-- left and shows the canvas on the right.
local SWIPE_SIDE = { west = "right", east = "left" }

local function tell(text)
    UIManager:show(InfoMessage:new{ text = text })
end

-- Pure parts.

-- The view of a page note whose page shows at `place` (PageOverlay.places)
-- in the reader, native_w wide in the document and page.w in the note:
-- the reader's scale and height, the page slid aside so the canvas is on
-- `side` ("right" or "left") of a screen screen_w wide.
function PageNotes.view_for(place, native_w, page, screen_w, side)
    local s = place.zoom * native_w / page.w
    local x
    if side == "left" then
        x = -screen_w * (1 - PageNotes.SLIDE) / s
    else
        x = page.w - screen_w * PageNotes.SLIDE / s
    end
    return Geometry.Viewport.new(x, -place.oy / s, s)
end

-- Of the pages the reader shows (PageOverlay.places), page `n` when it is
-- given and shows, else the one at screen height y, else the nearest; nil
-- when none shows.
function PageNotes.place_at(places, y, n)
    local best, gap
    for __, p in ipairs(places) do
        if n and p.page == n then
            return p
        end
        local d = 0
        if y < p.y then
            d = p.y - y
        elseif y >= p.y + p.h then
            d = y - (p.y + p.h) + 1
        end
        if not gap or d < gap then
            best, gap = p, d
        end
    end
    return best
end

-- Whether a swipe was made with the pen: the side the canvas goes to
-- ("right" or "left") or nil, and why, for the log. lift is the time of
-- the frame the pen last lifted in, or nil.
function PageNotes.pen_swipe(ges, lift)
    if lift == nil or ges.time ~= lift then
        return nil, "no pen lifted in the frame that ended it"
    end
    local side = SWIPE_SIDE[ges.direction]
    if not side then
        return nil, "made with the pen, but not sideways"
    end
    return side, "the pen lifted in the frame that ended it"
end

-- The observer.

-- The reader's plugin instance it serves, the callback it found
-- installed, whether the swipe zones are in (swipe) and the ink written
-- on the page (ink, page_ink.lua) when that setting is on; whether the
-- pen touches, when it last lifted, and whether the pen key that pans was
-- held in the contact (key) and in the one that lifted last (lift_key).
local watch = { plugin = nil, previous = nil, swipe = false, ink = nil, down = false, lift = nil,
    key = false, lift_key = false }

-- The reader's one stylus callback: the ink on the page takes what it
-- writes with; the rest goes on to the swipe rule and to KOReader.
local function observe(input, slot)
    local ink = watch.ink
    if ink and ink:sample(input, slot) then
        return true
    end
    if slot.id ~= -1 then
        watch.down = true
        if ink and PenInput.button_mode(ink.settings:get("pan_button"), input, slot.slot or 0) == "pan" then
            watch.key = true
        end
    elseif watch.down then
        watch.down = false
        watch.lift, watch.lift_key, watch.key = slot.timev, watch.key, false
    end
    local previous = watch.previous
    if previous then
        return previous(input, slot)
    end
    return false
end

local function install()
    local input = Device.input
    local canvas = Canvas.current()
    if canvas then
        if canvas.previous_stylus_callback ~= observe then
            watch.previous = canvas.previous_stylus_callback
            canvas.previous_stylus_callback = observe
        end
    elseif input.stylus_callback ~= observe then
        watch.previous = input.stylus_callback
        input:registerStylusCallback(observe)
    end
end

local function uninstall()
    local input = Device.input
    local canvas = Canvas.current()
    if canvas and canvas.previous_stylus_callback == observe then
        canvas.previous_stylus_callback = watch.previous
    elseif input.stylus_callback == observe then
        if watch.previous then
            input:registerStylusCallback(watch.previous)
        else
            input:unregisterStylusCallback()
        end
    end
    watch.previous, watch.down, watch.lift, watch.key, watch.lift_key = nil, false, nil, false, false
end

-- A swipe in the reader: opens the page canvas for a sideways pen swipe
-- and returns true; false lets the reader's own zones have it.
function PageNotes.on_swipe(plugin, ges)
    local side, why = PageNotes.pen_swipe(ges, watch.lift)
    -- While the pen writes on the page, only a swipe made with the pen
    -- key that pans held opens the canvas: the ink left it to KOReader.
    if watch.ink and side and not watch.lift_key then
        side, why = nil, "the pen writes on the page; a swipe opens the canvas only with the pen key held"
    end
    if plugin.shared.settings:get("debug_log") then
        logger.info("kobodraw:", ges.ges, ges.direction, side and "opens the page canvas:" or "left to the reader:", why)
    end
    if not side or (FlowingPage.is(plugin.ui.document) and FlowingPage.unready(plugin.ui) == "mode") then
        return false
    end
    watch.lift = nil
    -- The detector sent the swipe's pans to the reader first, and in
    -- continuous mode a pan that starts up or down scrolls the page and
    -- leaves the reader waiting for the pan's end. Every module that keeps
    -- a swipe tells the reader so, which puts the page back
    -- (vendor/koreader/frontend/apps/reader/modules/readerpaging.lua,
    -- onHandledAsSwipe; readermenu.lua): before the page canvas reads where
    -- the page is.
    plugin.ui:handleEvent(Event:new("HandledAsSwipe"))
    PageNotes.open(plugin, { side = side, y = ges.pos and ges.pos.y })
    return true
end

-- The two zones, by id and gesture.
local function zones(plugin)
    local list = {}
    for _, kind in ipairs({ "swipe", "multiswipe" }) do
        table.insert(list, {
            id = PageNotes.ZONE .. (kind == "swipe" and "" or "_multi"),
            ges = kind,
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
            overrides = PageNotes.OVERRIDES,
            handler = function(ges) return PageNotes.on_swipe(plugin, ges) end,
        })
    end
    return list
end

-- Installs the reader's stylus callback in the plugin's reader, with the
-- swipe zones when the setting "Pen swipe opens the canvas" is on and the
-- ink written on the page when "Pen writes on the page" is on; nothing
-- when both are off or KOReader has no stylus callbacks. The one place
-- that decides who has the pen in the reader. Installing twice does
-- nothing more.
function PageNotes.attach(plugin)
    local ui = plugin.ui
    local settings = plugin.shared.settings
    local swipe, ink = settings:get("pen_swipe") and true or false, settings:get("pen_on_page") and true or false
    if not ink and ui and ui.document then
        PageInk.show_unsaved(plugin)
    end
    if watch.plugin == plugin or not (swipe or ink) then
        return
    end
    if not (ui and (ui.paging or ui.rolling) and ui.document and ui.registerTouchZones
            and Device.input.registerStylusCallback) then
        return
    end
    if watch.plugin then
        PageNotes.detach(watch.plugin)
    end
    watch.plugin, watch.swipe = plugin, swipe
    if ink then
        watch.ink = PageInk.new{
            plugin = plugin,
            page_note = function(n, layout)
                local book = plugin:open_book()
                if not book then
                    return nil
                end
                local pages = Pages.new(plugin, book)
                pages.layout = layout
                return pages:note(n, true)
            end,
            page_anchor = FlowingPage.is(ui.document) and function(n)
                return Pages.anchor_of({ ui = ui }, n)
            end or nil,
            -- A note the pen wrote is on disk: as after the canvas closed
            -- (Pages:closed), a flowing book's page gets its picture (and
            -- its anchor, when the save had none), and the pages with
            -- highlights are brought up to date.
            saved = function(n, layout)
                local book = plugin:open_book()
                if book and layout and layout == FlowingPage.layout(ui.document) then
                    Pages.new(plugin, book):fill_pages({ n })
                end
                if plugin.highlight_pages then
                    plugin.highlight_pages:soon()
                end
            end,
        }
        watch.ink:attach()
    end
    install()
    if swipe then
        ui:registerTouchZones(zones(plugin))
    end
end

-- Takes the callback, the zones and the ink out of the plugin's reader:
-- when it closes its document, or a setting changes. The ink saves what
-- was written first.
function PageNotes.detach(plugin)
    if watch.plugin ~= plugin then
        return
    end
    if watch.ink then
        watch.ink:detach()
        watch.ink = nil
    end
    watch.plugin = nil
    uninstall()
    local ui = plugin.ui
    if watch.swipe and ui and ui.unRegisterTouchZones then
        ui:unRegisterTouchZones(zones(plugin))
    end
    watch.swipe = false
end

-- Saves what the pen wrote on the page of the plugin's reader now, a
-- stroke in progress included: before a page turn shows another page,
-- before the device sleeps and before a canvas opens.
function PageNotes.flush_ink(plugin)
    if watch.plugin == plugin and watch.ink then
        watch.ink:flush()
    end
    -- Ink a save failed for that no reader holds any more.
    if next(plugin.shared.unsaved or {}) then
        PageInk.retry(plugin.shared)
    end
end

-- True while the pen draws a stroke on the page of the plugin's reader.
function PageNotes.stroke_down(plugin)
    return PageNotes.ink_on(plugin) and watch.ink.pen.down
end

-- True while the pen writes on the page in the plugin's reader.
function PageNotes.ink_on(plugin)
    return watch.plugin == plugin and watch.ink ~= nil
end

-- Whether the pen holds notes of the open book now: "canvas" while a
-- canvas is open, "ink" while the pen writes on the page or is near or a
-- note it wrote waits to be saved (PageInk:busy), else nil. Work on the
-- book's notes in the background (pictures and anchors, the pages with
-- highlights) waits while it is not nil. `asked`: the owner waits for that
-- work (notes are sent), so a pen that is only near does not count, nor
-- does a canvas on the pages the reader shows (Pages:held gives its
-- notes). The one place that says so.
function PageNotes.pen_busy(asked)
    local canvas = Canvas.current()
    local pages = canvas and canvas.pages
    if canvas and not (asked and pages and not canvas.pen.down and pages.ui.document
            and FlowingPage.layout(pages.ui.document) == pages.layout) then
        return "canvas"
    end
    if watch.ink and watch.ink:busy(asked) then
        return "ink"
    end
    return nil
end

-- True while the note `id` is in memory and may be written from there: the
-- open canvas has it, or the pen wrote it on the page. A deletion made on
-- the Mac leaves it then (deleted_notes.lua).
function PageNotes.holds(id)
    local canvas = Canvas.current()
    if canvas and canvas:live_note(id) then
        return true
    end
    for __, h in pairs(watch.ink and watch.ink.held or {}) do
        if h.note.id == id then
            return true
        end
    end
    return PageInk.waits(id)
end

-- The pages of a book, as a page canvas turns them.

Pages = {}
Pages.__index = Pages
PageNotes.Pages = Pages

-- layout: the layout shown (FlowingPage.layout), nil for fixed pages.
-- left_pages: the pages the canvas left, for their pictures and anchors.
-- reached: the pages ink from elsewhere reached (note_reached).
-- placed_cache: the notes of other layouts read last (placed).
function Pages.new(plugin, book)
    local ui = plugin.ui
    return setmetatable({ plugin = plugin, ui = ui, store = plugin.shared.store, book = book,
        of = ui.document:getPageCount(), first = nil, layout = FlowingPage.layout(ui.document), left_pages = {},
        reached = {}, placed_cache = {} }, Pages)
end

-- The index entry { id, empty, picture } of the note of page n, or nil.
function Pages:listed(n)
    return self.store:book_pages(self.book, self.layout)[n]
end

-- The note of page n in the memory of the open canvas, when that shows
-- these pages; nil otherwise. It may hold more than the disk, or not be on
-- disk yet (a page with only highlights), so who changes a page's note
-- asks here first: a second copy, or a second note of the page, would
-- overwrite the canvas's or be overwritten by it.
function Pages:held(n)
    local canvas = Canvas.current()
    local pages = canvas and canvas.pages
    if pages and pages.ui == self.ui and pages.layout == self.layout then
        return canvas:held_page_note(n)
    end
    return nil
end

-- The note of page n: the one the canvas holds, the stored one, or a new
-- one that is not on disk until it gets ink. nil when it cannot be read or
-- made, and the owner is told. `listed` asks the store's index only (a
-- page turn); otherwise the notes folder is listed first, so a note copied
-- in shows.
function Pages:note(n, listed)
    local held = self:held(n)
    if held then
        return held
    end
    local store = self.store
    local id
    if listed then
        local p = self:listed(n)
        id = p and p.id
    else
        id = store:find_page(self.book, n, self.layout)
    end
    if id then
        local note, err, kind = store:load(id, self.book)
        if not note then
            logger.warn("kobodraw: cannot open the note of page", n, id, err)
            tell(Messages.note_unreadable(kind, err, store:path(id)))
        end
        return note
    end
    local note, err = store:new_page(os.time(), self.book, self:page_block(n))
    if not note then
        tell(Messages.note_not_made(err))
    end
    return note
end

-- The page block of a new note of page n, the one place that decides the
-- size of a new page note: a flowing book's page is the view
-- (flowing_page.lua); a fixed page is as wide as the screen's short side.
function Pages:page_block(n)
    local w, h
    if self.layout then
        local size = FlowingPage.size()
        w, h = size.w, size.h
    else
        local screen = Device.screen
        w = min(screen:getWidth(), screen:getHeight())
        h = PageBackdrop.height(self.ui.document, n, w)
    end
    return { n = n, w = w, h = h, of = self.of, layout = self.layout }
end

-- A new note of `book` that is not on disk until it is saved: named after
-- the title, with the page pattern of the settings, first showing the
-- area above y = 0, which the drawings of highlights (cards) below it
-- leave free. nil and why not when no free id was found. The one place
-- a book's own note is made.
function PageNotes.new_book_note(shared, book)
    local note, err = shared.store:new_book(os.time(), book)
    if not note then
        return nil, err
    end
    note.view = Geometry.Viewport.new(0, -Device.screen:getHeight(), 1)
    Paper.set(note, shared.settings:get("paper"))
    return note
end

-- The book's own note, for the free sheet of the book canvas: the stored
-- one, its book block brought up to date with the book open (a moved
-- file), or a new one that is not on disk until it gets ink. A note of
-- the book that cannot be read is still its note: nil and { kind, err,
-- path } then, and no second one is made. nil, nil when none could be
-- made (the owner is told).
function Pages:sheet()
    local store = self.store
    local id = store:find_book(self.book)
    if not id then
        local note, err = PageNotes.new_book_note(self.plugin.shared, self.book)
        if not note then
            tell(Messages.note_not_made(err))
        end
        return note
    end
    local note, err, kind = store:load(id)
    if not note then
        logger.warn("kobodraw: cannot read the note of the book", id, err)
        return nil, { kind = kind or "invalid", err = err, path = store:path(id) }
    end
    if note.book and not util.tableEquals(note.book, self.book) then
        note.book = self.book
        store:save(note)
    end
    return note
end

-- The ink of other layouts that lies on page n of this one, as a note in
-- memory (PlacedInk.note), or nil: none, a book with fixed pages, or
-- crengine failed. The notes read for it are kept for the next pages.
function Pages:placed(n)
    local document, layout = self.ui.document, self.layout
    if not (layout and document) or FlowingPage.unready(self.ui) or FlowingPage.layout(document) ~= layout then
        return nil
    end
    local list = PlacedInk.candidates(document, layout, self.store:page_notes(self.book), n)
    local ok, note = pcall(PlacedInk.note, document, layout, self.store, self.book, n, list, self.placed_cache,
        self.plugin.shared.settings:get("debug_log"))
    if not ok then
        logger.warn("kobodraw: the ink of other layouts on page", n, "is not shown:", note)
        return nil
    end
    return note
end

-- The document page under a page note's ink.
function Pages:backdrop(note)
    return PageBackdrop.new{ document = self.ui.document, page = note.page.n, w = note.page.w, h = note.page.h }
end

-- The canvas left page n, whose note may have changed. The free sheet (0)
-- is no page of the reader.
function Pages:left(n)
    if n < 1 then
        return
    end
    self.left_pages[n] = true
    self.plugin:page_left(self.book, n)
end

-- Ink of another page or of the free sheet reaches onto page n in the
-- canvas (Canvas:note_reach). `ink` names it when it is the free sheet's.
function Pages:note_reached(n, ink)
    local r = self.reached[n] or {}
    self.reached[n] = r
    r[#r + 1] = ink
end

-- Gives each page ink from elsewhere reached a note when it has none, so
-- its picture goes to the Mac, which shows the page for that ink: ink of
-- another page it sees itself, and ink of the free sheet, which lies
-- elsewhere at the next opening, by its name in the page block (reached,
-- see book.lua).
function Pages:mark_reached()
    for n, inks in pairs(self.reached) do
        local listed = self:listed(n)
        local note = (not listed or inks[1]) and self:note(n, true)
        if note then
            local names, had = {}, {}
            for name in (note.page.reached or ""):gmatch("%S+") do
                names[#names + 1], had[name] = name, true
            end
            local changed = not listed
            for __, name in ipairs(inks) do
                if not had[name] then
                    names[#names + 1], had[name], changed = name, true, true
                end
            end
            local text = table.concat(names, " ")
            if changed and #text <= Book.REACHED_MAX then
                note.page.reached = names[1] and text or nil
                note:touch(os.time())
                local ok, err = self.store:save(note)
                if ok then
                    self.plugin.shared.sync:send_saved(note.id)
                else
                    logger.warn("kobodraw: the note of page", n, "that ink reaches was not saved:", err)
                end
            end
        end
        self:left(n)
    end
    self.reached = {}
end

-- The canvas closed on page n: the reader goes there when the canvas
-- turned to it, then hears that the page was left. Closed on the free
-- sheet (0), the reader stays where it is. The pages left get their place
-- in the text at once, their pictures after that, one at a time, and the
-- pages with highlights are brought up to date (highlight_pages.lua).
function Pages:closed(n)
    local ui = self.ui
    if n >= 1 and n ~= self.first and ui.document and ui:getCurrentPage() ~= n then
        BookUI.go_to({ page = n, file = ui.document.file }, self.book)
    end
    self:left(n)
    self:mark_reached()
    if self.layout then
        local todo = {}
        for m in pairs(self.left_pages) do
            todo[#todo + 1] = m
        end
        table.sort(todo)
        self:fill_anchors(todo)
        self:fill_pages(todo)
    end
    if self.plugin.highlight_pages then
        self.plugin.highlight_pages:soon()
    end
    PageNotes.send_after(self.plugin)
end

-- The longest the reader waits for the places in the text of the pages a
-- canvas left, in seconds (fill_anchors).
PageNotes.ANCHOR_BUDGET = 0.3
-- How long after the canvas closed the first picture is written, and
-- between two, in seconds: the reader shows first, and a tap or a key
-- gets in between two. The same for the anchors of the notes of a layout
-- shown again (fill_lacking).
PageNotes.PICTURE_WAIT = 1
-- How long after the canvas closed, in seconds, what was made after it goes
-- to the Mac (send_after); looked at again after as long while pages wait.
PageNotes.SEND_WAIT = 3

-- The pages waiting to be filled in, { pages, n } each, in one queue for
-- every caller, so that at most one is done per PICTURE_WAIT.
local queue = {}

-- Fills in the first page of the queue that can be done now. An entry
-- whose reader no longer shows its book in its layout is dropped; while
-- the pen holds notes (PageNotes.pen_busy: a canvas open, the pen writing
-- on the page; `asked` as there), nothing is done. Returns true when a
-- page was done.
local function fill_next(asked)
    while queue[1] do
        local e = queue[1]
        local ui = e.pages.ui
        if ui.document and not FlowingPage.unready(ui) and FlowingPage.layout(ui.document) == e.pages.layout then
            if PageNotes.pen_busy(asked) then
                return false
            end
            table.remove(queue, 1)
            e.pages:fill_page(e.n)
            return true
        end
        table.remove(queue, 1)
    end
    return false
end

-- Fills in one page and comes back after PICTURE_WAIT while any is left.
local function next_page()
    fill_next()
    if queue[1] then
        UIManager:scheduleIn(PageNotes.PICTURE_WAIT, next_page)
    end
end

-- Fills in the pages waiting at once, for about `budget` seconds: before
-- notes are sent, and before the book closes, when what is left would be
-- dropped (its layout showing again brings it back, fill_lacking).
function PageNotes.fill_now(budget)
    local t0 = time.now()
    while fill_next(true) and time.to_s(time.now() - t0) < budget do end
end

-- The canvas closed: when the Mac was connected, the pictures and pages
-- made after it, which came too late for that connection, are sent as
-- before sleep, once no page waits. A canvas opened meanwhile sends them
-- itself.
local waiting
local function send_waiting()
    local plugin = waiting
    if queue[1] or PageNotes.pen_busy() == "ink" then
        UIManager:scheduleIn(PageNotes.SEND_WAIT, send_waiting)
        return
    end
    waiting = nil
    local sync = plugin.shared.sync
    local unsent = sync.unsent
    sync.was_ready, sync.unsent = false, false
    if unsent and not Canvas.current() then
        plugin:send_quietly{ limit = SyncNow.SLEEP_LIMIT }
    end
end

function PageNotes.send_after(plugin)
    if plugin.shared.sync.was_ready then
        waiting = plugin
        UIManager:unschedule(send_waiting)
        UIManager:scheduleIn(PageNotes.SEND_WAIT, send_waiting)
    end
end

-- Gives the notes of the pages in `todo` that are on disk what their page
-- block lacks (fill_page), one per PICTURE_WAIT, while the reader still
-- shows this book in this layout. While the pen holds notes
-- (PageNotes.pen_busy) it waits. A page already waiting is not added
-- twice; the next page is done PICTURE_WAIT after the last call.
function Pages:fill_pages(todo)
    for __, n in ipairs(todo) do
        local there
        for __, e in ipairs(queue) do
            if e.n == n and e.pages.layout == self.layout and e.pages.ui == self.ui then
                there = true
                break
            end
        end
        if not there then
            queue[#queue + 1] = { pages = self, n = n }
        end
    end
    if queue[1] then
        UIManager:unschedule(next_page)
        UIManager:scheduleIn(PageNotes.PICTURE_WAIT, next_page)
    end
end

-- True when the note of a page, listed as `p`, lacks the picture of its
-- page.
function Pages:lacks_picture(p)
    return not (p.picture and self.store:has_file(p.id, p.picture))
end

-- Where page n of the layout shown is in the text, with the page's text
-- and chapter (FlowingPage.anchor); nil when crengine cannot say. The one
-- place the anchor of a page block is made.
function Pages:anchor_of(n)
    local anchor = FlowingPage.anchor(self.ui.document, n)
    if anchor then
        anchor.chapter = BookUI.chapter(self.ui, anchor.from)
    end
    return anchor
end

-- True when ink of the page note listed as `p` has no word of the text yet,
-- or moved away from it, or the index cannot tell (Store:_load_index).
local function lacks_words(p)
    if p.loose == nil and p.placed == nil then
        return not p.empty
    end
    return (p.loose or 0) > 0
end

-- Gives the notes of the pages in `todo` that have ink and no place in the
-- text, or ink without its word, theirs at once (fill_page without the
-- picture), for at most ANCHOR_BUDGET: a font size changed right after the
-- canvas closed would leave them without. What is left waits with the
-- pictures.
function Pages:fill_anchors(todo)
    local ui = self.ui
    if not ui.document or FlowingPage.unready(ui) or FlowingPage.layout(ui.document) ~= self.layout then
        return
    end
    local t0 = time.now()
    for __, n in ipairs(todo) do
        local p = self:listed(n)
        if p and not p.empty and (not p.anchor or lacks_words(p)) then
            self:fill_page(n, { picture = false })
            if time.to_s(time.now() - t0) >= PageNotes.ANCHOR_BUDGET then
                return
            end
        end
    end
end

-- Gives the loose elements of a note just loaded, whose layout shows, the
-- word each lies at (FlowingPage.anchor_elements), not as an undo step.
-- True when it changed any.
function Pages:anchor_words(note)
    local anchors = FlowingPage.anchor_elements(self.ui.document, note)
    if not next(anchors) then
        return false
    end
    local old, new, at = {}, {}, {}
    for i, el in ipairs(note.elements) do
        if anchors[el] then
            old[#old + 1], new[#new + 1], at[#at + 1] = el, WordAnchor.with(el, anchors[el]), i
        end
    end
    note:apply_quiet(Ink.change(old, new, true, at))
    return true
end

-- Gives the note of page n, shown in its own layout, where its page is in
-- the text (anchor_of) and the picture of its page, where it has none yet
-- (Store:fill_page), and each element the word it lies at, where it has
-- none or was moved (anchor_words), all in one save. A note that lacks
-- nothing, by the store's index, is not read. A picture that cannot be
-- written is left out. opts (optional): picture = false leaves the picture
-- for later.
function Pages:fill_page(n, opts)
    local p = self:listed(n)
    if not p then
        return
    end
    local document = self.ui.document
    local add = {}
    if not p.anchor then
        add.anchor = self:anchor_of(n)
    end
    if not (opts and opts.picture == false) and self:lacks_picture(p) then
        add.picture = { id = ImageFiles.new_id(Pairing.random_bytes),
            write = function(path) return FlowingPage.write_picture(document, n, path) end }
    end
    -- A note the open canvas holds keeps its undo history and gets its
    -- words once the canvas closed.
    local held = self:held(n)
    local words = not held and lacks_words(p)
    if not (add.anchor or add.picture or words) then
        return
    end
    local note = held or self.store:load(p.id, self.book)
    if not note then
        return
    end
    if words then
        add.words = self:anchor_words(note)
        if not (add.words or add.anchor or add.picture) then
            self.store:refresh_summary(note)
            return
        end
    end
    local changed, err, send = self.store:fill_page(note, add, os.time())
    if changed then
        if send then
            self.plugin.shared.sync:send_saved(note.id)
        end
        -- What the reader holds of the page is now older than the file.
        self.plugin:page_left(self.book, n)
    end
    if err then
        logger.warn("kobodraw: the page block of page", n, "was not filled in:", err)
    end
end

-- The notes of the pages of the layout the reader shows that have no
-- anchor or no picture yet, or ink without its word, get them
-- (Pages:fill_page), as after a canvas closed: when the reader shows
-- `layout` of the open book (page_overlay.lua tells it once per layout and
-- reader), and before notes are sent (`layout`
-- nil: the one shown). A picture is missing when the book closed or the
-- tablet went off before it was written, or while the canvas is open.
function PageNotes.fill_lacking(plugin, layout)
    local book = plugin:open_book()
    local shown = book and FlowingPage.layout(plugin.ui.document)
    layout = layout or shown
    if not shown or shown ~= layout then
        return
    end
    local pages = Pages.new(plugin, book)
    local todo = {}
    for n, p in pairs(pages.store:book_pages(book, layout)) do
        if not p.anchor or lacks_words(p) or pages:lacks_picture(p) then
            todo[#todo + 1] = n
        end
    end
    if todo[1] then
        table.sort(todo)
        pages:fill_pages(todo)
    end
end

-- How long the message of tell_unplaced shows, in seconds.
PageNotes.UNPLACED_WAIT = 10

local function tell_not_placed(count)
    UIManager:nextTick(function()
        UIManager:show(InfoMessage:new{ text = Messages.ink_not_placed(count), timeout = PageNotes.UNPLACED_WAIT })
    end)
end

-- How many things in the note of another layout listed as `p` have no place
-- in the layout shown: math.huge for all of them, when its ink is from before
-- Draw kept the words or the text does not hold its page.
local function unplaced(document, layout, p)
    if p.empty then
        return 0
    end
    if not (p.unplaced and p.anchor and FlowingPage.anchor_page(document, layout, p.anchor)) then
        return math.huge
    end
    return p.unplaced
end

-- The reader shows the open book in `layout` (page_overlay.lua tells it):
-- when it showed another one before in this session, so the font or the like
-- was just changed, and notes of other layouts hold anything that cannot
-- show in this one (unplaced), a message says that it is kept and where. Never as a book is opened. The layout shown last is kept in
-- plugin.shared, which outlives the reader KOReader makes anew when it laid
-- the book out again.
function PageNotes.tell_unplaced(plugin, layout)
    local book = plugin:open_book()
    if not (book and layout) then
        return
    end
    local shown = plugin.shared.layouts_shown or {}
    plugin.shared.layouts_shown = shown
    local key = book.id or book.file
    local before = shown[key]
    shown[key] = layout
    local count, known = 0, {}
    for other, pages in pairs(plugin.shared.store:page_notes(book)) do
        if other ~= layout then
            for __, p in pairs(pages) do
                local n = unplaced(plugin.ui.document, layout, p)
                known[p.id] = n
                if n > 0 then
                    count = count + 1
                end
            end
        end
    end
    plugin.shared.unplaced_known = known
    if before and before ~= layout and count > 0 then
        tell_not_placed(count)
    end
end

-- The note `id` of the open book changed while its layout was not the one
-- shown: in the canvas on the picture of its page (open_other), or by the
-- hub. When it now holds more that cannot show in this layout than was known
-- (tell_unplaced), the owner is told, for changes of the hub (`hub`) once per
-- note until the layout changes, as they come one by one.
function PageNotes.tell_gained(plugin, id, hub)
    local known = plugin.shared.unplaced_known
    local book = plugin:open_book()
    if not (known and book and plugin.ui.document) then
        return
    end
    local layout = FlowingPage.layout(plugin.ui.document)
    if not layout or layout ~= (plugin.shared.layouts_shown or {})[book.id or book.file] then
        return
    end
    for other, pages in pairs(plugin.shared.store:page_notes(book)) do
        for __, p in pairs(pages) do
            if p.id == id and other ~= layout then
                local n = unplaced(plugin.ui.document, layout, p)
                local more = n > (known[id] or 0)
                known[id] = more and hub and math.huge or math.max(n, known[id] == math.huge and n or 0)
                if more then
                    tell_not_placed(1)
                end
                return
            end
        end
    end
end

-- Opens the canvas beside the page the reader shows in the middle of the
-- screen. how (optional): sheet (open at the free sheet instead: the
-- canvas is placed for that page first, so the sheet shows at the zoom
-- the page would, then jumps there), asked (the owner already chose the
-- page's own note over notes of another layout lying there, ask_moved), card (the id of a drawing of a
-- highlight in the sheet, whose card screen opens), stamp_ref (the
-- reader's place, for the page stamp of the sheet's first new element),
-- side (where the canvas goes, "right" or "left": a pen swipe's; else
-- PageNotes.side), y (open the page at this screen height instead, the
-- one a pen swipe started on), page (open this page, which the reader
-- shows), whole (the page lies where the reader shows it, not slid aside).
function PageNotes.open(plugin, how)
    how = how or {}
    local ui = plugin.ui
    local unready = FlowingPage.is(ui.document) and FlowingPage.unready(ui)
    if unready == "mode" then
        PageNotes.ask_instead(plugin)
        return
    elseif unready then
        tell(Messages.page_notes_rendering())
        return
    end
    local book = plugin:open_book()
    if not book then
        return
    end
    -- A page canvas under KOReader's menu closes first, so the reader
    -- shows the page it showed last.
    local open = Canvas.current()
    if open then
        UIManager:close(open)
    end
    PageNotes.flush_ink(plugin)
    local screen = Device.screen
    local place = PageNotes.place_at(PageOverlay.places(ui.view, 0, 0), how.y or screen:getHeight() / 2, how.page)
    if not place then
        return
    end
    if not (how.sheet or how.asked) then
        local layout = FlowingPage.layout(ui.document)
        local moved = layout and PageOverlay.moved(ui.document, layout, plugin.shared.store:page_notes(book))[place.page]
        if moved then
            PageNotes.ask_moved(plugin, moved, how)
            return
        end
    end
    local pages = Pages.new(plugin, book)
    local note = pages:note(place.page)
    if not note then
        return
    end
    pages.first = place.page
    pages.at_sheet = how.sheet
    local native_w = PageBackdrop.size(ui.document, place.page).w
    note.view:set(how.whole and PagePoint.view(place, native_w, note.page)
        or PageNotes.view_for(place, native_w, note.page, screen:getWidth(),
            how.side or PageNotes.side(plugin.shared.settings)))
    plugin:open_note(note.id, { note = note, backdrop = pages:backdrop(note), pages = pages, from_book = true,
        card = how.card, stamp_ref = how.stamp_ref })
end

-- Draw on this page on a page where notes written in another layout now
-- lie (PageOverlay.moved, the notes with ink): a window offers the page's
-- note of this layout as always, or one of them on the picture of its
-- page (open_other), or Cancel. how as for open.
function PageNotes.ask_moved(plugin, moved, how)
    local dialog
    local function pick(action)
        return function()
            UIManager:close(dialog)
            if action then action() end
        end
    end
    local buttons = { { { text = _("Draw on this page"), callback = pick(function()
        PageNotes.open(plugin, { card = how.card, stamp_ref = how.stamp_ref, side = how.side, y = how.y, asked = true })
    end) } } }
    for __, m in ipairs(moved) do
        buttons[#buttons + 1] = { { text = T(_("Note of p. %1 in the other layout"), m.n),
            callback = pick(function() PageNotes.open_other(plugin, m.id) end) } }
    end
    buttons[#buttons + 1] = { { text = _("Cancel"), callback = pick(nil) } }
    dialog = ButtonDialog:new{ title = Messages.page_notes_moved(), title_align = "center", modal = true,
        buttons = buttons }
    UIManager:show(dialog)
end

-- Draw on this page in a reading mode where the page cannot show (scroll
-- mode, two pages side by side): says why and offers the free sheet
-- alone or a picture of the page instead. Modal, so it shows above a
-- canvas when asked for from the menu over one; each choice closes that
-- canvas itself (open_note, picture_of_page).
function PageNotes.ask_instead(plugin)
    local dialog
    local function pick(action)
        return function()
            UIManager:close(dialog)
            if action then action() end
        end
    end
    dialog = ButtonDialog:new{
        title = Messages.page_notes_mode(),
        title_align = "center",
        modal = true,
        buttons = {
            {
                { text = _("Free sheet"), callback = pick(function() plugin:open_book_note() end) },
                { text = _("Picture of this page"), callback = pick(function() plugin:picture_of_page() end) },
            },
            { { text = _("Cancel"), callback = pick(nil) } },
        },
    }
    UIManager:show(dialog)
end

-- True when the book canvas, with the free sheet above page 1, can show
-- in this reader now: all pages on one canvas, a reader view that places
-- pages, and a flowing book in page mode with one page on the screen,
-- laid out.
function PageNotes.can_show_book(plugin)
    local ui = plugin.ui
    return plugin.shared.settings:get("page_notes") == "column" and ui.view ~= nil
        and not (FlowingPage.is(ui.document) and FlowingPage.unready(ui))
end

-- Opens the book's note in the reader's book: the book canvas at its free
-- sheet where it can show (can_show_book), otherwise the sheet alone as
-- the ordinary note it is (plugin:open_book_note_alone). how as for open.
-- from_list: opened from the notes list, which shows the pages written on
-- when the sheet is empty (open_written). The one place that decides how
-- the book's note opens.
function PageNotes.open_sheet(plugin, how)
    how = how or {}
    local why
    if how.from_list then
        local opened
        opened, why = PageNotes.open_written(plugin)
        if opened then
            return
        end
    end
    if PageNotes.can_show_book(plugin) then
        PageNotes.open(plugin, { sheet = true, card = how.card, stamp_ref = how.stamp_ref })
    else
        plugin:open_book_note_alone(how)
    end
    if why then
        tell(why)
    end
end

-- The page notes of `book` that hold ink, of every layout, the one written
-- on last first: { id, n, layout ("" for fixed pages), placed, written }.
-- Filling in a picture, a place or the highlights is no writing (Note:written).
-- A note the index knows no time for, from before it had one, was written on
-- at the latest when it last changed: it is read when that puts it first.
local function written_pages(store, book)
    local out = {}
    for layout, pages in pairs(store:page_notes(book)) do
        for n, p in pairs(pages) do
            if not p.empty then
                out[#out + 1] = { id = p.id, n = n, layout = layout, placed = p.placed,
                    written = p.written or (p.updated or 0) * 1000 + 999, known = p.written ~= nil }
            end
        end
    end
    local function later(a, b)
        if a.written ~= b.written then
            return a.written > b.written
        end
        return a.id > b.id
    end
    table.sort(out, later)
    while out[1] and not out[1].known do
        local e = out[1]
        local note = store:load(e.id, book)
        e.known, e.written = true, note and note:written() or e.written
        if note then
            store:refresh_summary(note)
        end
        table.sort(out, later)
    end
    return out
end

-- The notes list opened the book in the reader: when its free sheet is
-- empty and pages have ink, the canvas opens at the page written on last,
-- the whole page on the screen, and the reader goes there first (KOReader's
-- Back returns). Ink of another layout shows at the page that holds its
-- words now (PlacedInk). When it has none there, and with One page at a
-- time, whose canvas does not show it, its own note opens on the picture of
-- its page: the owner always sees the ink. Returns
-- true when it opened something, else false and, when there is ink the
-- owner would not see, the text that says where it is.
function PageNotes.open_written(plugin)
    local ui, store = plugin.ui, plugin.shared.store
    local book = plugin:open_book()
    if not (book and ui.view) then
        return false
    end
    PageNotes.flush_ink(plugin)
    local own = store:find_book(book)
    local sheet = own and store:summary(own)
    if own and not (sheet and sheet.empty) then
        return false
    end
    local list = written_pages(store, book)
    if not list[1] then
        return false
    end
    local document = ui.document
    local unready = FlowingPage.is(document) and FlowingPage.unready(ui)
    if unready then
        return false, unready == "rendering" and Messages.book_pages_rendering() or Messages.book_pages_mode()
    end
    local layout = FlowingPage.layout(document)
    local column = plugin.shared.settings:get("page_notes") == "column"
    local e, at = list[1], nil
    if e.layout == (layout or "") then
        at = e.n
    elseif column and (e.placed or 0) > 0 then
        at = PlacedInk.last_page(document, layout, store, book, e.id)
    end
    if not at then
        PageNotes.open_other(plugin, e.id, { whole = true })
        return true
    end
    if ui:getCurrentPage() ~= at then
        BookUI.go_to({ page = at, file = document.file }, book)
    end
    UIManager:nextTick(function()
        PageNotes.open(plugin, { asked = true, page = at, whole = true })
    end)
    return true
end

-- Opens the note `id` of a page of a flowing book made with another
-- layout (Notes in this book): on the picture of its page, or on white
-- when it has none, and the owner is told why, placed as PageNotes.open
-- places a page, or with how.whole the whole page on the screen. Its page
-- is no page of the book as shown, so the page keys do not turn it.
function PageNotes.open_other(plugin, id, how)
    PageNotes.flush_ink(plugin)
    local store = plugin.shared.store
    local note, err, kind = store:load(id, plugin:open_book())
    if not (note and note.page) then
        tell(Messages.note_unreadable(kind, err, store:path(id)))
        return
    end
    local path = store:page_picture(note)
    local backdrop
    if path then
        backdrop = PageBackdrop.new{ picture = path, w = note.page.w, h = note.page.h }
    end
    note.view:set(how and how.whole and Geometry.Viewport.new(0, 0, 1)
        or PageNotes.view_for({ zoom = 1, oy = 0 }, note.page.w, note.page, Device.screen:getWidth(),
            PageNotes.side(plugin.shared.settings)))
    plugin:open_note(id, { note = note, backdrop = backdrop, from_book = true, on_closed = function()
        plugin:page_left(note.book, note.page.n)
        PageNotes.tell_gained(plugin, id)
    end })
    if not backdrop then
        tell(Messages.no_page_picture())
    end
end

return PageNotes
