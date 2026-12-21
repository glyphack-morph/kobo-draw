--[[
Notes beside a page, from the reader: the "Draw on this page" entry of
the Draw book menu or its Dispatcher action opens the note (book.lua)
of the page in the middle of the screen in the canvas, with the document
page under its ink (page_backdrop.lua), at the reader's scale and height,
slid aside so the empty canvas shows beside it, on the side away from the
bars (PageNotes.side). In the canvas the page keys turn pages
(canvas_pages.lua). The pen in the reader stays KOReader's.

A flowing book (flowing_page.lua) has a note of each page of each layout:
the notes of the layout shown open and turn here. In scroll mode and with
two pages side by side the menu entry and the action say what to switch
and offer the free sheet or a picture of the page (ask_instead); while
KOReader lays the book out again they say to wait. A note of another
layout opens from Notes in this book (open_other) on the picture of
its page that was kept when it was written: after the canvas closed,
never while a canvas is open, the page of each note left that is on disk
and has no picture yet, and of each note the pages with highlights wrote
(highlight_pages.lua), is drawn in grey into the note's pictures folder
and its page block names it (Store:fill_page; about 75 ms on this
machine). That is a change of the note, sent to the hub with the
picture's bytes, and the Mac's file of the book shows the picture under
the page's ink. A note that has none opens on white and says why.

Its place in the text. With the picture the page block gets an anchor
(book.lua): the xpointers of the page's start and end, its text and its
chapter (Pages:fill_page, the one place that writes it), which hold in
every layout. A note made before gets it the first time its own layout
shows again (fill_anchors, from the reader's paint, one note per
PICTURE_WAIT and never while a canvas is open). In another layout such a
note is placed at the page that holds its start (PageOverlay.moved): the
reader shows a grey flag there, never its ink, Notes in this book lists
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
and its page notes stay the files they were.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")

local BookUI = require("kobodraw.book_ui")
local Canvas = require("kobodraw.canvas_widget")
local FlowingPage = require("kobodraw.flowing_page")
local Geometry = require("kobodraw.geometry")
local ImageFiles = require("kobodraw.image_files")
local Messages = require("kobodraw.messages")
local PageBackdrop = require("kobodraw.page_backdrop")
local PageOverlay = require("kobodraw.page_overlay")
local Pairing = require("kobodraw.pairing")
local Paper = require("kobodraw.paper")
local util = require("util")
local T = require("ffi/util").template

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
PageNotes.Pages = Pages

-- layout: the layout shown (FlowingPage.layout), nil for fixed pages.
-- left: the pages the canvas left, for their pictures and anchors.
function Pages.new(plugin, book)
    local ui = plugin.ui
    return setmetatable({ plugin = plugin, ui = ui, store = plugin.shared.store, book = book,
        of = ui.document:getPageCount(), first = nil, layout = FlowingPage.layout(ui.document), left_pages = {} },
        Pages)
end

-- The index entry { id, empty, picture } of the note of page n, or nil.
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

-- The canvas closed on page n: the reader goes there when the canvas
-- turned to it, then hears that the page was left. Closed on the free
-- sheet (0), the reader stays where it is. The pictures of the pages left
-- are written after that, one at a time, and the pages with highlights
-- are brought up to date (highlight_pages.lua).
function Pages:closed(n)
    local ui = self.ui
    if n >= 1 and n ~= self.first and ui.document and ui:getCurrentPage() ~= n then
        BookUI.go_to({ page = n, file = ui.document.file }, self.book)
    end
    self:left(n)
    if self.layout then
        local todo = {}
        for m in pairs(self.left_pages) do
            todo[#todo + 1] = m
        end
        table.sort(todo)
        self:fill_pages(todo, true)
    end
    if self.plugin.highlight_pages then
        self.plugin.highlight_pages:soon()
    end
end

-- How long after the canvas closed the first picture is written, and
-- between two, in seconds: the reader shows first, and a tap or a key
-- gets in between two. The same for the anchors of the notes of a layout
-- shown again (fill_anchors).
PageNotes.PICTURE_WAIT = 1

-- The pages waiting to be filled in, { pages, n, pictures } each, in one
-- queue for every caller, so that at most one is done per PICTURE_WAIT.
local queue = {}

-- Fills in the first page of the queue that can be done now and comes
-- back after PICTURE_WAIT while any is left. An entry whose reader no
-- longer shows its book in its layout is dropped; while a canvas is
-- open, which may hold the note, it waits.
local function next_page()
    while queue[1] do
        local e = queue[1]
        local ui = e.pages.ui
        if ui.document and not FlowingPage.unready(ui) and FlowingPage.layout(ui.document) == e.pages.layout then
            if not Canvas.current() then
                table.remove(queue, 1)
                e.pages:fill_page(e.n, e.pictures)
            end
            break
        end
        table.remove(queue, 1)
    end
    if queue[1] then
        UIManager:scheduleIn(PageNotes.PICTURE_WAIT, next_page)
    end
end

-- Gives the notes of the pages in `todo` that are on disk what their page
-- block lacks (fill_page), one per PICTURE_WAIT, while the reader still
-- shows this book in this layout: the anchor, and with `pictures` the
-- picture of the page. While a canvas is open, which may hold the note,
-- it waits. A page already waiting is not added twice (it gets the
-- picture when either caller asked for it); the next page is done
-- PICTURE_WAIT after the last call.
function Pages:fill_pages(todo, pictures)
    for __, n in ipairs(todo) do
        local there
        for __, e in ipairs(queue) do
            if e.n == n and e.pages.layout == self.layout and e.pages.ui == self.ui then
                there = e
                break
            end
        end
        if there then
            there.pictures = there.pictures or pictures
        else
            queue[#queue + 1] = { pages = self, n = n, pictures = pictures }
        end
    end
    if queue[1] then
        UIManager:unschedule(next_page)
        UIManager:scheduleIn(PageNotes.PICTURE_WAIT, next_page)
    end
end

-- Gives the note of page n, shown in its own layout, where its page is in
-- the text with the page's text and chapter (FlowingPage.anchor) and, with `picture`, the picture of its
-- page, where it has none yet (Store:fill_page). A note that lacks
-- neither, by the store's index, is not read. The one place a page block
-- gets its anchor; a picture that cannot be written is left out.
function Pages:fill_page(n, picture)
    local p = self:listed(n)
    if not p then
        return
    end
    local document = self.ui.document
    local add = {}
    if not p.anchor then
        add.anchor = FlowingPage.anchor(document, n)
        if add.anchor then
            add.anchor.chapter = BookUI.chapter(self.ui, add.anchor.from)
        end
    end
    if picture and not (p.picture and self.store:has_file(p.id, p.picture)) then
        add.picture = { id = ImageFiles.new_id(Pairing.random_bytes),
            write = function(path) return FlowingPage.write_picture(document, n, path) end }
    end
    if not (add.anchor or add.picture) then
        return
    end
    local note = self.store:load(p.id)
    if not note then
        return
    end
    local changed, err = self.store:fill_page(note, add, os.time())
    if changed then
        self.plugin.shared.sync:send_saved(note.id)
    end
    if err then
        logger.warn("kobodraw: the page block of page", n, "was not filled in:", err)
    end
end

-- The reader shows `layout` of the open book (page_overlay.lua tells it
-- once per layout and reader): the notes of its pages that have no
-- anchor yet get one (Pages:fill_page), as after a canvas closed.
function PageNotes.fill_anchors(plugin, layout)
    local book = plugin:open_book()
    local ui = plugin.ui
    if not (book and ui.document and FlowingPage.layout(ui.document) == layout) then
        return
    end
    local pages = Pages.new(plugin, book)
    local todo = {}
    for n, p in pairs(pages.store:book_pages(book, layout)) do
        if not p.anchor then
            todo[#todo + 1] = n
        end
    end
    if todo[1] then
        table.sort(todo)
        pages:fill_pages(todo, false)
    end
end

-- Opens the canvas beside the page the reader shows in the middle of the
-- screen. how (optional): sheet (open at the free sheet instead: the
-- canvas is placed for that page first, so the sheet shows at the zoom
-- the page would, then jumps there), asked (the owner already chose the
-- page's own note over notes of another layout lying there, ask_moved), card (the id of a drawing of a
-- highlight in the sheet, whose card screen opens), stamp_ref (the
-- reader's place, for the page stamp of the sheet's first new element).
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
    local screen = Device.screen
    local place = PageNotes.place_at(PageOverlay.places(ui.view, 0, 0), screen:getHeight() / 2)
    if not place then
        return
    end
    if not (how.sheet or how.asked) then
        local layout = FlowingPage.layout(ui.document)
        local moved = layout and PageOverlay.moved(ui.document, layout, plugin.shared.store:page_notes(book))[place.page]
        if PageOverlay.any_ink(moved) then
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
    note.view:set(PageNotes.view_for(place, native_w, note.page, screen:getWidth(),
        PageNotes.side(plugin.shared.settings)))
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
        PageNotes.open(plugin, { card = how.card, stamp_ref = how.stamp_ref, asked = true })
    end) } } }
    for __, m in ipairs(moved) do
        if not m.empty then
            buttons[#buttons + 1] = { { text = T(_("Note of p. %1 in the other layout"), m.n),
                callback = pick(function() PageNotes.open_other(plugin, m.id) end) } }
        end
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
-- The one place that decides how the book's note opens.
function PageNotes.open_sheet(plugin, how)
    how = how or {}
    if PageNotes.can_show_book(plugin) then
        PageNotes.open(plugin, { sheet = true, card = how.card, stamp_ref = how.stamp_ref })
    else
        plugin:open_book_note_alone(how)
    end
end

-- Opens the note `id` of a page of a flowing book made with another
-- layout (Notes in this book): on the picture of its page, or on white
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
    local path = store:page_picture(note)
    local backdrop
    if path then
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
