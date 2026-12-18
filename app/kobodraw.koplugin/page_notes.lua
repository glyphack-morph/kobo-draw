--[[
Notes beside a page, from the reader: a horizontal pen swipe over a page,
the "Notes beside this page" entry of the Draw book menu or its Dispatcher
action opens the page's note (book.lua) in the canvas with the document
page under its ink (page_backdrop.lua), at the reader's scale and height,
slid aside so the empty canvas shows beside it. In the canvas the page
keys turn pages (canvas_pages.lua).

A flowing book (flowing_page.lua) has a note of each page of each layout:
the notes of the layout shown open and turn here. In scroll mode and with
two pages side by side the pen swipe is left to the reader, and the menu
entry and the action say what to switch; while KOReader lays the book out
again they say to wait. A note of another layout opens from Pages with
notes (open_other) on the picture of its page that was kept when it was
written: after the canvas closed, never while the pen writes, the page of
each note left that is on disk and has no picture yet is drawn in grey
and written beside the note (Store:page_picture; about 75 ms on this
machine). A note that has none opens on white and says why.

Which swipe was the pen's. KOReader passes every pen contact to a stylus
callback just before its gesture detector sees it
(vendor/koreader/frontend/device/input.lua: routeStylusEvents at line 487,
called at SYN_REPORT at line 1114 after every slot of the frame got the
frame's time as timev). The observer installed here never keeps a contact
from the detector; it notes when the pen goes down and the time of the
frame in which it lifts. A one finger swipe is reported in the frame its
contact lifts, with that frame's timev as its time (gesturedetector.lua,
Contact:handleSwipe at line 907). So a swipe is the pen's exactly when its
time is the time of the pen's last lift. A finger swipe lifts in a frame
of its own. A palm resting on the screen while the pen swipes makes two
contacts, which the detector reports as a two finger gesture, not as a
swipe: the canvas then does not open and KOReader does what it does with
that gesture.

The swipe zones cover the whole screen and run before every other swipe
zone of the reader and of the gestures plugin (OVERRIDES): a pen swipe that
goes left or right overall opens the canvas, anything else goes on to them.
A pen stroke that bends on the way (up, then left) is a multiswipe to the
detector, reported like a swipe with its overall direction, so the same
rule decides it. The observer goes in when the reader is ready and out
when it closes; while a canvas holds the pen, the observer goes under it
(the canvas hands the pen back to what it found when it closes). The file
manager's instance of the plugin never installs it, and a KOReader without
stylus callbacks gets neither the observer nor the zone.
]]

local Device = require("device")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local BookUI = require("kobodraw.book_ui")
local Canvas = require("kobodraw.canvas_widget")
local FlowingPage = require("kobodraw.flowing_page")
local Geometry = require("kobodraw.geometry")
local Messages = require("kobodraw.messages")
local PageBackdrop = require("kobodraw.page_backdrop")
local PageOverlay = require("kobodraw.page_overlay")

local min = math.min

local PageNotes = {}

-- The share of the screen width the page keeps: with the canvas on the
-- right, the page's right edge is at this share of the width; with the
-- canvas on the left, the page's left edge is at 1 minus it.
PageNotes.SLIDE = 1 / 3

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

-- Where the canvas goes for a swipe: a swipe to the left pulls the page
-- left and shows the canvas on the right.
local CANVAS_SIDE = { west = "right", east = "left" }

local function tell(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local function is_file(path)
    local f = io.open(path, "rb")
    if f then
        f:close()
    end
    return f ~= nil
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

-- Of the pages the reader shows (PageOverlay.places), the one at screen
-- height y, else the nearest; nil when none shows.
function PageNotes.place_at(places, y)
    local best, gap
    for __, p in ipairs(places) do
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
    local side = CANVAS_SIDE[ges.direction]
    if not side then
        return nil, "made with the pen, but not sideways"
    end
    return side, "the pen lifted in the frame that ended it"
end

-- The observer.

-- The reader's plugin instance it serves, the callback it found
-- installed, whether the pen touches and when it last lifted.
local watch = { plugin = nil, previous = nil, down = false, lift = nil }

local function observe(input, slot)
    if slot.id ~= -1 then
        watch.down = true
    elseif watch.down then
        watch.down = false
        watch.lift = slot.timev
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
    watch.previous, watch.down, watch.lift = nil, false, nil
end

-- A swipe in the reader: opens the page canvas for a sideways pen swipe
-- and returns true; false lets the reader's own zones have it.
function PageNotes.on_swipe(plugin, ges)
    local side, why = PageNotes.pen_swipe(ges, watch.lift)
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
    -- onHandledAsSwipe at line 525; readermenu.lua line 478): before the
    -- page canvas reads where the page is.
    plugin.ui:handleEvent(Event:new("HandledAsSwipe"))
    PageNotes.open(plugin, side, ges.pos and ges.pos.y)
    return true
end

-- Installs the observer and the swipe zones in the plugin's reader, when
-- KOReader has stylus callbacks.
function PageNotes.attach(plugin)
    local ui = plugin.ui
    if not (ui and (ui.paging or ui.rolling) and ui.document and ui.registerTouchZones
            and Device.input.registerStylusCallback) then
        return
    end
    watch.plugin = plugin
    install()
    local zones = {}
    for _, kind in ipairs({ "swipe", "multiswipe" }) do
        table.insert(zones, {
            id = PageNotes.ZONE .. (kind == "swipe" and "" or "_multi"),
            ges = kind,
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
            overrides = PageNotes.OVERRIDES,
            handler = function(ges) return PageNotes.on_swipe(plugin, ges) end,
        })
    end
    ui:registerTouchZones(zones)
end

-- Takes the observer out when the plugin's reader closes its document.
function PageNotes.detach(plugin)
    if watch.plugin ~= plugin then
        return
    end
    watch.plugin = nil
    uninstall()
end

-- The pages of a book, as a page canvas turns them.

local Pages = {}
Pages.__index = Pages

-- layout: the layout shown (FlowingPage.layout), nil for fixed pages.
-- left: the pages the canvas left, for their pictures.
function Pages.new(plugin, book)
    local ui = plugin.ui
    return setmetatable({ plugin = plugin, ui = ui, store = plugin.shared.store, book = book,
        of = ui.document:getPageCount(), first = nil, layout = FlowingPage.layout(ui.document), left_pages = {} },
        Pages)
end

-- The index entry { id, empty } of the note of page n, or nil.
function Pages:listed(n)
    return self.store:book_pages(self.book, self.layout)[n]
end

-- The note of page n: the stored one, or a new one that is not on disk
-- until it gets ink. nil when it cannot be read or made, and the owner is
-- told. `listed` asks the store's index only (a page turn); otherwise the
-- notes folder is listed first, so a note copied in shows.
function Pages:note(n, listed)
    local store = self.store
    local id
    if listed then
        local p = self:listed(n)
        id = p and p.id
    else
        id = store:find_page(self.book, n, self.layout)
    end
    if id then
        local note, err, kind = store:load(id)
        if not note then
            logger.warn("kobodraw: cannot open the note of page", n, id, err)
            tell(Messages.note_unreadable(kind, err, store:path(id)))
        end
        return note
    end
    -- A flowing book's page is the view (flowing_page.lua); a fixed page
    -- is as wide as the screen's short side.
    local screen = Device.screen
    local w, h
    if self.layout then
        local size = FlowingPage.size()
        w, h = size.w, size.h
    else
        w = min(screen:getWidth(), screen:getHeight())
        h = PageBackdrop.height(self.ui.document, n, w)
    end
    local note, err = store:new_page(os.time(), self.book, { n = n, w = w, h = h, of = self.of, layout = self.layout })
    if not note then
        tell(Messages.note_not_made(err))
    end
    return note
end

-- The document page under a page note's ink.
function Pages:backdrop(note)
    return PageBackdrop.new{ document = self.ui.document, page = note.page.n, w = note.page.w, h = note.page.h }
end

-- The canvas left page n, whose note may have changed.
function Pages:left(n)
    self.left_pages[n] = true
    self.plugin:page_left(self.book, n)
end

-- The canvas closed on page n: the reader goes there when the canvas
-- turned to it, then hears that the page was left. The pictures of the
-- pages left are written after that, one at a time.
function Pages:closed(n)
    local ui = self.ui
    if n ~= self.first and ui.document and ui:getCurrentPage() ~= n then
        BookUI.go_to({ page = n, file = ui.document.file }, self.book)
    end
    self:left(n)
    if self.layout then
        local todo = {}
        for m in pairs(self.left_pages) do
            todo[#todo + 1] = m
        end
        table.sort(todo)
        self:write_pictures(todo)
    end
end

-- How long after the canvas closed the first picture is written, and
-- between two, in seconds: the reader shows first, and a tap or a key
-- gets in between two.
PageNotes.PICTURE_WAIT = 1

-- Writes the pictures of the pages in `todo` whose note is on disk and has
-- none yet, one per PICTURE_WAIT, while the reader still shows this book
-- in this layout. A picture that cannot be written is left out.
function Pages:write_pictures(todo)
    local function next_one()
        local ui = self.ui
        local n = table.remove(todo, 1)
        if not (n and ui.document and not FlowingPage.unready(ui) and FlowingPage.layout(ui.document) == self.layout) then
            return
        end
        local p = self:listed(n)
        local path = p and self.store:page_picture(p.id)
        if p and not is_file(path) then
            local ok, err = FlowingPage.write_picture(ui.document, n, path)
            if not ok then
                logger.warn("kobodraw: the picture of page", n, "was not written:", err)
            end
        end
        if todo[1] then
            UIManager:scheduleIn(PageNotes.PICTURE_WAIT, next_one)
        end
    end
    UIManager:scheduleIn(PageNotes.PICTURE_WAIT, next_one)
end

-- Opens the canvas beside the page the reader shows at screen height y
-- (the middle of the screen when nil), with the canvas on `side`.
function PageNotes.open(plugin, side, y)
    local ui = plugin.ui
    local unready = FlowingPage.is(ui.document) and FlowingPage.unready(ui)
    if unready then
        tell(unready == "mode" and Messages.page_notes_mode() or Messages.page_notes_rendering())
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
    local screen = Device.screen
    local place = PageNotes.place_at(PageOverlay.places(ui.view, 0, 0), y or screen:getHeight() / 2)
    if not place then
        return
    end
    local pages = Pages.new(plugin, book)
    local note = pages:note(place.page)
    if not note then
        return
    end
    pages.first = place.page
    local native_w = PageBackdrop.size(ui.document, place.page).w
    note.view:set(PageNotes.view_for(place, native_w, note.page, screen:getWidth(), side))
    plugin:open_note(note.id, { note = note, backdrop = pages:backdrop(note), pages = pages, from_book = true })
end

-- Opens the note `id` of a page of a flowing book made with another
-- layout (Pages with notes): on the picture of its page, or on white
-- when it has none, and the owner is told why, placed as a pen swipe to
-- the left places a page. Its page is no page of the book as shown, so
-- the page keys do not turn it.
function PageNotes.open_other(plugin, id)
    local store = plugin.shared.store
    local note, err, kind = store:load(id)
    if not (note and note.page) then
        tell(Messages.note_unreadable(kind, err, store:path(id)))
        return
    end
    local path = store:page_picture(id)
    local backdrop
    if is_file(path) then
        backdrop = PageBackdrop.new{ picture = path, w = note.page.w, h = note.page.h }
    end
    note.view:set(PageNotes.view_for({ zoom = 1, oy = 0 }, note.page.w, note.page, Device.screen:getWidth(), "right"))
    plugin:open_note(id, { note = note, backdrop = backdrop, from_book = true })
    if not backdrop then
        tell(Messages.no_page_picture())
    end
end

return PageNotes
