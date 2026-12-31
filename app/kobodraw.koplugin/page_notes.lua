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
the notes of the layout shown open and turn here. From scroll mode the canvas
opens with the lines where the reader shows them and closes to that very
place, or to the start of the page it was moved to (open_place, Pages:follow). With
two pages side by side the pen swipe is left to the reader, and the menu
entry and the action say what to switch and offer the free sheet or a picture of the page (ask_instead); while
KOReader lays the book out again they say to wait. A note of another
layout opens from Notes in this book (open_other) on the picture or the
lines of its page kept with it; one that has neither opens on white and
says why.

What a page note of a flowing book has: where its page is in the text (the
anchor: the xpointers of the page's start and end, its text and its
chapter, which hold in every layout; Pages:anchor_of, the one place that
makes it), what shows its page: the lines of a page that is nothing but
text (page_lines.lua), else its picture, drawn in grey into the note's
pictures folder, and for each element the word it lies at
(word_anchor.lua). The Mac shows the lines or the picture under the page's
ink in the book's file. A new note
gets its anchor as it is made (Pages:page_block) and ink of the pen on the
page its word as the pen lifts (page_ink.lua). Everything else is read
from the notes: Pages:lacks says what one lacks, and a worker (step) gives
the notes of the layout the reader shows what they lack, one per
PICTURE_WAIT while the pen is away, the one written on last first, in one
save (Pages:fill_page; about 75 ms on this machine), which goes to the hub
like any change. It does so also with a canvas open: a note the canvas
holds is filled in there and gets its words once the canvas let go of it.

The worker keeps no list, so nothing can fall out of one: a page note
saved by anyone (Store.on_save), a page the canvas left, a page turn, a
layout or view mode that shows only wake it (PageNotes.wake), and it finds
whatever lacks something then. A note it could not fill in is left alone
until it is saved again or its layout shows again. Before notes are sent
(KoboDraw:finish_pages) and when the book closes the same is done at once
for a short time, and as a canvas closes the words alone (fill_now). The
Mac gets what was made whenever it was (SyncClient:send_saved).

In another layout a note is placed at the page that holds its start
(PageOverlay.moved): the reader shows a grey flag there and its ink at the
words it was drawn at (placed_ink.lua), Notes in this book lists it at
that page, and Draw on this page there first asks whether to open the
page's own note of this layout or the old note on its picture (ask_moved).

One note per book. With all pages on one canvas (the default) the page
canvas is the book canvas: the book's own note lies above page 1 as a
free sheet (canvas_column.lua), so the Free sheet of Notes in this book,
a drawing of a highlight, the notes list and Open last note open the same
canvas as "Draw on this page", at the sheet (open_sheet). Where the column
cannot show (one page at a time, a flowing book with two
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
local PageLines = require("kobodraw.page_lines")
local PageOverlay = require("kobodraw.page_overlay")
local PageInk = require("kobodraw.page_ink")
local PagePoint = require("kobodraw.page_point")
local PenInput = require("kobodraw.pen_input")
local PlacedInk = require("kobodraw.placed_ink")
local Pairing = require("kobodraw.pairing")
local Paper = require("kobodraw.paper")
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
                return pages:note(n)
            end,
            -- As after the canvas closed (Pages:closed).
            saved = function()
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

-- Whether the pen is at work now: "canvas" while it writes or is near on
-- the open canvas, or fingers move that (Canvas:busy), "ink" while it writes
-- on the page or is near or a note it wrote waits to be saved
-- (PageInk:busy), else nil. Work on the book's notes in the background
-- (what page notes lack, the pages with highlights) waits while it is not
-- nil. `asked`: the owner waits for that work (notes are sent), so a pen
-- that is only near does not count. The one place that says so.
function PageNotes.pen_busy(asked)
    local canvas = Canvas.current()
    if canvas and canvas:busy(asked) then
        return "canvas"
    end
    if watch.ink and watch.ink:busy(asked) then
        return "ink"
    end
    return nil
end

-- True while the pen writes or is near, on the open canvas or on the page:
-- the sync goes on after it. That passes by itself, also while the screen
-- waits for a sync, which what else pen_busy counts does not.
function PageNotes.pen_near()
    local canvas = Canvas.current()
    return canvas ~= nil and canvas:pen_near() or watch.ink ~= nil and watch.ink:pen_near()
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
-- reached: the pages ink from elsewhere reached (note_reached).
-- placed_cache: the notes of other layouts read last (placed).
function Pages.new(plugin, book)
    local ui = plugin.ui
    return setmetatable({ plugin = plugin, ui = ui, store = plugin.shared.store, book = book,
        of = ui.document:getPageCount(), first = nil, layout = FlowingPage.layout(ui.document), reached = {},
        placed_cache = {} }, Pages)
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
-- made, and the owner is told.
function Pages:note(n)
    local held = self:held(n)
    if held then
        return held
    end
    local store = self.store
    local id = store:find_page(self.book, n, self.layout)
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
-- (flowing_page.lua); a fixed page is as wide as the screen's short side. A
-- flowing book's page gets its place in the text here (anchor_of), while
-- its layout surely shows.
function Pages:page_block(n)
    local w, h, anchor
    if self.layout then
        local size = FlowingPage.size()
        w, h = size.w, size.h
        if FlowingPage.layout(self.ui.document) == self.layout and not FlowingPage.unready(self.ui) then
            anchor = self:anchor_of(n)
        end
    else
        local screen = Device.screen
        w = min(screen:getWidth(), screen:getHeight())
        h = PageBackdrop.height(self.ui.document, n, w)
    end
    return { n = n, w = w, h = h, of = self.of, layout = self.layout, anchor = anchor }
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

-- The page pattern of the book's canvas, one for all its pages and the free
-- sheet, so it does not end where a page's band does. KOReader keeps it with
-- the book's settings; until one is picked it is that of new notes.
PageNotes.PAPER_KEY = "kobodraw_paper"
function Pages:paper()
    return self.ui.doc_settings:readSetting(PageNotes.PAPER_KEY) or self.plugin.shared.settings:get("paper")
end

function Pages:set_paper(kind)
    self.ui.doc_settings:saveSetting(PageNotes.PAPER_KEY, kind)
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
    return PageBackdrop.new{ document = self.ui.document, page = note.page.n, w = note.page.w, h = note.page.h,
        settings = self.plugin.shared.settings }
end

-- The canvas left page n, whose note may have changed and can get the words
-- of its ink now. The free sheet (0) is no page of the reader.
function Pages:left(n)
    if n < 1 then
        return
    end
    self.plugin:page_left(self.book, n)
    PageNotes.wake(self.plugin)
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
        local note = (not listed or inks[1]) and self:note(n)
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

-- The canvas shows page n: the reader goes there when the canvas turned to
-- it. On the free sheet (0) the reader stays where it is. Called as the
-- canvas closes and whenever KOReader saves (Canvas:onFlushSettings), so the
-- place read to in the canvas is kept however KOReader ends. In scroll mode
-- it goes to the page's first line, and back on the page the canvas opened
-- on to the very place the reader was at (from), while it still scrolls: the
-- view mode can change under the canvas, in KOReader's menu.
function Pages:follow(n)
    local ui = self.ui
    if n < 1 or n == self.first or not ui.document then
        return
    end
    local from = FlowingPage.scrolls(ui.document) and self.from
    if from and n == from.n then
        ui.rolling:_gotoPos(from.pos)
        ui.rolling.xpointer = ui.document:getXPointer()
    elseif from or ui:getCurrentPage() ~= n then
        BookUI.go_to({ page = n, file = ui.document.file }, self.book)
    else
        return
    end
    self.first = n
end

-- The canvas closed on page n: the reader follows it there (follow), then
-- hears that the page was left. The ink of the pages gets its
-- words at once, for at most ANCHOR_BUDGET: a font size changed right after
-- would leave it without. Pictures come one at a time (step), and the pages
-- with highlights are brought up to date (highlight_pages.lua).
function Pages:closed(n)
    self:follow(n)
    self:left(n)
    self:mark_reached()
    PageNotes.fill_now(self.plugin, PageNotes.ANCHOR_BUDGET, { picture = false })
    if self.plugin.highlight_pages then
        self.plugin.highlight_pages:soon()
    end
end

-- The longest the reader waits for the words of the ink as a canvas
-- closes, in seconds (Pages:closed).
PageNotes.ANCHOR_BUDGET = 0.3
-- How long after it was woken the worker fills in the first page, and
-- between two, in seconds: what the owner does goes first, and a tap, a key
-- or a stroke gets in between two.
PageNotes.PICTURE_WAIT = 1

-- The pages of the open book as the plugin's reader shows them, or nil: a
-- book with fixed pages, or one whose pages cannot show now.
local function shown_pages(plugin)
    local book, ui = plugin:open_book(), plugin.ui
    if not (book and FlowingPage.is(ui.document)) or FlowingPage.unready(ui) then
        return nil
    end
    return Pages.new(plugin, book)
end

-- The notes a step could not give what they lack, by id: left alone until
-- they are saved again or their layout shows again (PageNotes.wake).
local skipped = {}

-- The page to fill in next, { n, id }, and its pages; nil when none lacks
-- anything it can get.
local function next_lacking(plugin)
    local pages = shown_pages(plugin)
    for __, e in ipairs(pages and pages:lacking() or {}) do
        if not skipped[e.id] then
            return e, pages
        end
    end
    return nil
end

local woken, step

local function step_later()
    UIManager:unschedule(step)
    UIManager:scheduleIn(PageNotes.PICTURE_WAIT, step)
end

-- The worker: fills in one page while the pen is away and comes back while
-- any lacks something. It keeps no list of what to do: the notes say it.
function step()
    if PageNotes.pen_busy() then
        return step_later()
    end
    local e, pages = next_lacking(woken)
    if e then
        pages:fill_page(e.n)
        local p = pages:listed(e.n)
        skipped[e.id] = p and pages:lacks(p) or nil
        step_later()
    end
end

-- Page notes of the plugin's open book may lack something: the worker looks
-- in a moment. `again`: the id of a note just saved, or true when a layout
-- shows, for the notes it left alone.
function PageNotes.wake(plugin, again)
    if again == true then
        skipped = {}
    elseif again then
        skipped[again] = nil
    end
    woken = plugin
    step_later()
end

-- Does the worker's pages at once, for about `budget` seconds: before notes
-- are sent, before the book closes, and as a canvas closes (opts as in
-- Pages:lacks). What is left waits for the worker.
function PageNotes.fill_now(plugin, budget, opts)
    local pages = not PageNotes.pen_busy(true) and shown_pages(plugin)
    local t0 = time.now()
    for __, e in ipairs(pages and pages:lacking(opts) or {}) do
        pages:fill_page(e.n, opts)
        if time.to_s(time.now() - t0) >= budget then
            return
        end
    end
end

-- True when the note of a page, listed as `p`, lacks what shows its page:
-- its lines or its picture.
function Pages:lacks_picture(p)
    return not (p.lines or p.picture and self.store:has_file(p.id, p.picture))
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
-- or moved away from it, or the index cannot tell (Store:load_index).
local function lacks_words(p)
    if p.loose == nil and p.placed == nil then
        return not p.empty
    end
    return (p.loose or 0) > 0
end

-- The note `id` in the memory of the open canvas, or nil.
local function live(id)
    local canvas = Canvas.current()
    return canvas and canvas:live_note(id)
end

-- What the note of a page of the layout shown, listed as `p`, lacks: its
-- place in the text, the lines or the picture of its page, or the words of its ink. A
-- note the open canvas holds keeps its undo history and gets its words once
-- the canvas let go of it. opts (optional): picture = false leaves the
-- picture out. The one place that says so.
function Pages:lacks(p, opts)
    local picture = not (opts and opts.picture == false) and self:lacks_picture(p)
    local words = lacks_words(p) and not live(p.id)
    return (not p.anchor or picture or words) and { anchor = not p.anchor, picture = picture, words = words } or nil
end

-- When the note listed as `p` was written on, in milliseconds; from when it
-- was changed where the index does not know.
local function written_at(p)
    return p.written or (p.updated or 0) * 1000 + 999
end

-- The pages of this layout whose notes lack something (lacks), as { n, id },
-- the one written on last first.
function Pages:lacking(opts)
    local out = {}
    for n, p in pairs(self.store:book_pages(self.book, self.layout)) do
        if self:lacks(p, opts) then
            out[#out + 1] = { n = n, id = p.id, written = written_at(p) }
        end
    end
    table.sort(out, function(a, b)
        if a.written ~= b.written then
            return a.written > b.written
        end
        return a.n < b.n
    end)
    return out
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

-- Gives the note of page n, shown in its own layout, what it lacks (lacks,
-- opts as there), all in one save (Store:fill_page): where its page is in
-- the text (anchor_of), the lines of its page or else its picture, and each
-- element the word it lies at (anchor_words). The note in the open canvas is changed there
-- and saved with all the ink it holds, so nothing the pen wrote is lost and
-- the canvas's own next save writes the same note. A note that lacks
-- nothing, by the store's index, is not read. A picture that cannot be
-- written is left out.
function Pages:fill_page(n, opts)
    local p = self:listed(n)
    local lacks = p and self:lacks(p, opts)
    if not lacks then
        return
    end
    local document = self.ui.document
    local add = { anchor = lacks.anchor and self:anchor_of(n) or nil }
    if lacks.picture then
        add.picture = { id = ImageFiles.new_id(Pairing.random_bytes),
            write = function(path) return FlowingPage.write_picture(document, n, path) end,
            lines = function() return PageLines.of(document, n) end }
    end
    if not next(add) and not lacks.words then
        return
    end
    local note = live(p.id) or self.store:load(p.id, self.book)
    if not note then
        return
    end
    if lacks.words then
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

-- Where the page the canvas opens beside lies on the reader's screen, as
-- PageOverlay.places gives it: the page in the middle of the screen, or as
-- `how` says (open). In scroll mode the column opens at the page at the top
-- of the screen instead, as the pages after it follow there.
local function open_place(plugin, how)
    local ui, middle = plugin.ui, Device.screen:getHeight() / 2
    if FlowingPage.scrolls(ui.document) then
        local column = plugin.shared.settings:get("page_notes") == "column"
        local n, y = FlowingPage.place_at(ui.document, column and 0 or middle)
        return { page = how.page or n, zoom = 1, ox = 0, oy = how.whole and 0 or y }
    end
    return PageNotes.place_at(PageOverlay.places(ui.view, 0, 0), how.y or middle, how.page)
end

-- Opens the canvas beside the page the reader shows in the middle of the
-- screen (open_place). how (optional): sheet (open at the free sheet instead: the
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
    local place = open_place(plugin, how)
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
        or PageNotes.view_for(place, native_w, note.page, Device.screen:getWidth(),
            how.side or PageNotes.side(plugin.shared.settings)))
    plugin:open_note(note.id, { note = note, backdrop = pages:backdrop(note), pages = pages, from_book = true,
        card = how.card, stamp_ref = how.stamp_ref })
    if FlowingPage.scrolls(ui.document) then
        -- The page in the middle of the canvas can be the one below.
        local shown = Canvas.current():shown_page()
        pages.first = shown > 0 and shown or place.page
        pages.from = { n = pages.first, pos = ui.document:getCurrentPos() }
    end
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

-- Draw on this page in a reading mode where the page cannot show (two
-- pages side by side): says why and offers the free sheet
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
-- pages, and a flowing book not with two pages side by side, laid out.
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
                    written = written_at(p), known = p.written ~= nil }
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
-- layout (Notes in this book): on the picture or the lines of its page, or on
-- white when it has neither, and the owner is told why, placed as PageNotes.open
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
    if path or note.page.lines then
        backdrop = PageBackdrop.new{ document = plugin.ui.document, picture = path, lines = note.page.lines,
            w = note.page.w, h = note.page.h, settings = plugin.shared.settings }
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
