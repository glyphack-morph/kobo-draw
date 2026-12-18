--[[
Notes beside a page, from the reader: the "Notes beside this page" entry
of the Draw book menu or its Dispatcher action opens the note (book.lua)
of the page in the middle of the screen in the canvas, with the document
page under its ink (page_backdrop.lua), at the reader's scale and height,
slid aside so the empty canvas shows beside it, on the side away from the
bars (PageNotes.side). In the canvas the page keys turn pages
(canvas_pages.lua). The pen in the reader stays KOReader's.

A flowing book (flowing_page.lua) has a note of each page of each layout:
the notes of the layout shown open and turn here. In scroll mode and with
two pages side by side the menu entry and the action say what to switch;
while KOReader lays the book out again they say to wait. A note of
another layout opens from Pages with notes (open_other) on the picture of
its page that was kept when it was written: after the canvas closed,
never while the pen writes, the page of each note left that is on disk
and has no picture yet is drawn in grey and written beside the note
(Store:page_picture; about 75 ms on this machine). A note that has none
opens on white and says why.
]]

local Device = require("device")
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

-- Which side of the screen the empty canvas takes: the one away from the
-- bars, so they sit over the page and not over the space to write in
-- (right, or left with the bars on the right for the left hand).
function PageNotes.side(settings)
    return settings:get("bars_right") and "left" or "right"
end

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

-- Opens the canvas beside the page the reader shows in the middle of the
-- screen.
function PageNotes.open(plugin)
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
    local place = PageNotes.place_at(PageOverlay.places(ui.view, 0, 0), screen:getHeight() / 2)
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
    note.view:set(PageNotes.view_for(place, native_w, note.page, screen:getWidth(),
        PageNotes.side(plugin.shared.settings)))
    plugin:open_note(note.id, { note = note, backdrop = pages:backdrop(note), pages = pages, from_book = true })
end

-- Opens the note `id` of a page of a flowing book made with another
-- layout (Pages with notes): on the picture of its page, or on white
-- when it has none, and the owner is told why, placed as PageNotes.open
-- places a page. Its page is no page of the book as shown, so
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
    note.view:set(PageNotes.view_for({ zoom = 1, oy = 0 }, note.page.w, note.page, Device.screen:getWidth(),
        PageNotes.side(plugin.shared.settings)))
    plugin:open_note(id, { note = note, backdrop = backdrop, from_book = true })
    if not backdrop then
        tell(Messages.no_page_picture())
    end
end

return PageNotes
