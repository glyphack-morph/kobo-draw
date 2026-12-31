--[[
Draw plugin: an infinite canvas for stylus notes, saved as Excalidraw files
and streamed to a hub on the local network.

This file wires the plugin into KOReader: the main menu entries, the
settings menu, pairing with the Mac, a Dispatcher action for gestures, and
the shared store and sync client that every canvas uses.
]]

local plugin_dir = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
dofile(plugin_dir .. "/loader.lua").register(plugin_dir)

local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local PluginShare = require("pluginshare")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Device = require("device")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local time = require("ui/time")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

local Book = require("kobodraw.book")
local BookPictures = require("kobodraw.book_pictures")
local BookPicturesUI = require("kobodraw.book_pictures_ui")
local BookUI = require("kobodraw.book_ui")
local Canvas = require("kobodraw.canvas_widget")
local Cards = require("kobodraw.cards")
local CropScreen = require("kobodraw.crop_ui")
local DeletedNotes = require("kobodraw.deleted_notes")
local Discovery = require("kobodraw.discovery")
local Excalidraw = require("kobodraw.excalidraw")
local Help = require("kobodraw.help")
local Highlights = require("kobodraw.highlights")
local HighlightPages = require("kobodraw.highlight_pages")
local ImageFiles = require("kobodraw.image_files")
local Ink = require("kobodraw.ink")
local Messages = require("kobodraw.messages")
local NotesBrowser = require("kobodraw.notes_browser")
local PageNotes = require("kobodraw.page_notes")
local PageOverlay = require("kobodraw.page_overlay")
local Pairing = require("kobodraw.pairing")
local Paper = require("kobodraw.paper")
local Protocol = require("kobodraw.protocol")
local Raster = require("kobodraw.raster")
local Renderer = require("kobodraw.render")
local Scroll = require("kobodraw.scroll")
local Settings = require("kobodraw.settings")
local ShareUI = require("kobodraw.share_ui")
local SleepSend = require("kobodraw.sleep_send")
local Store = require("kobodraw.store")
local Stretch = require("kobodraw.stretch")
local SyncClient = require("kobodraw.sync")
local SyncLoop = require("kobodraw.sync_loop")
local SyncNow = require("kobodraw.sync_now")
local Tls = require("kobodraw.tls")
local UnpaintedTaps = require("kobodraw.unpainted_taps")

-- Shows text in a message box.
local function tell(text)
    UIManager:show(InfoMessage:new{ text = text })
end

-- Runs fn once Wi-Fi is connected, for a Draw menu entry that needs the
-- network. When Wi-Fi is off, ShareUI.when_connected's dialog that says
-- `text`, with Cancel, keeps the pen off an open note while KOReader
-- turns Wi-Fi on, so fn never starts in the middle of a stroke.
local function when_connected(text, fn)
    ShareUI.when_connected(text, fn, {
        no_wifi = _("Wi-Fi did not connect. Check Wi-Fi and try again."),
        busy = Messages.wifi_busy(),
    })
end

local function list_dir(dir)
    local out = {}
    local ok, iter, dir_obj = pcall(lfs.dir, dir)
    if not ok then
        return out
    end
    for name in iter, dir_obj do
        out[#out + 1] = name
    end
    return out
end

local function now_ms()
    return math.floor(time.to_ms(time.realtime()))
end

local function now_s()
    return time.to_s(time.now())
end

-- Store, sync client and settings live for the whole KOReader session, so
-- they survive the plugin being recreated when switching between the file
-- manager and the reader.
-- Applies the Safe painting setting to the painters.
local function apply_painting(settings)
    local safe = settings:get("safe_painting") == true
    Raster.safe = safe
    Scroll.safe = safe
    Stretch.safe = safe
end

-- Page n of `book` changed under a reader (nil: any page): it forgets the
-- note it shows there, before the pen can write into it, and paints the page
-- anew. A canvas over it tells the reader itself when it closes.
local function repaint_page(book, n)
    if PageOverlay.changed(book, n) and not Canvas.current() then
        UIManager:setDirty("all", "ui")
    end
end

local function shared()
    local s = PluginShare.kobodraw
    if s then
        return s
    end
    local settings = Settings.open()
    apply_painting(settings)
    local store = Store.new{
        dir = DataStorage:getDataDir() .. "/kobodraw/notes",
        list_dir = list_dir,
        make_dir = function(dir) util.makePath(dir) end,
        clock = now_ms,
        modified = function(path) return lfs.attributes(path, "modification") end,
    }
    -- A change from the hub was written into a note that is not open.
    store.on_hub_change = function(note)
        if note.page then
            repaint_page(note.book, note.page.n)
            local reader = PluginShare.kobodraw and PluginShare.kobodraw.reader
            if reader then
                PageNotes.tell_gained(reader, note.id, true)
            end
        end
    end
    -- Whoever saved it, a page note may lack its picture now.
    store.on_save = function(note)
        local reader = PluginShare.kobodraw and PluginShare.kobodraw.reader
        if reader and note.page and note.page.layout then
            PageNotes.wake(reader, note.id)
        end
    end
    -- What a crash left beside a note goes into its file now, before the
    -- owner may look at it from a computer.
    store:load_index()
    DeletedNotes.attach(store, {
        settings = settings,
        holds = PageNotes.holds,
        on_gone = function(s)
            if s.page then
                repaint_page(s.book, s.page)
            end
        end,
    })
    local ssl, ssl_err = Tls.load_ssl()
    if not ssl then
        logger.warn("kobodraw: LuaSec cannot be loaded, the hub cannot be reached:", ssl_err)
    end
    local macs = settings:paired_macs()
    local socket = require("socket")
    local sync
    -- Searches of the network for hubs, one at a time, shared by the sync
    -- client, pairing and the Hub address menu. Its ticks do nothing while
    -- the pen is near an open note.
    local finder = Discovery.Finder.new{
        socket = socket,
        now = now_s,
        schedule = function(delay, fn) UIManager:scheduleIn(delay, fn) end,
        unschedule = function(fn) UIManager:unschedule(fn) end,
        busy = function() return sync ~= nil and sync.busy() end,
        random = Pairing.random_bytes,
        log = function(...) logger.info("kobodraw", ...) end,
    }
    sync = SyncClient.new{
        socket = socket,
        ssl = ssl,
        macs = macs,
        now = now_s,
        is_online = function() return NetworkMgr:isConnected() end,
        busy = function() return PageNotes.pen_busy() ~= nil end,
        on_unsent = SyncLoop.soon,
        store = store,
        log = function(...) logger.info("kobodraw", ...) end,
        finder = finder,
        -- The Mac answered with its pinned certificate at an address the
        -- network suggested: that address becomes the hub address.
        on_address = function(host)
            settings:use_hub(host)
        end,
    }
    -- net is { socket, ssl } for every connection to the hub. macs are the
    -- paired Macs, shared with the sync client. pair_run is the pairing in
    -- progress: { session, dialog, dialog_open, host, port, fallback,
    -- discovered }. pair_search is true while pairing asks the network
    -- for a Mac. finder searches the network for hubs. home is the Draw
    -- window shown after a note closed (show_home), while it shows.
    s = { settings = settings, store = store, sync = sync, net = sync.net, macs = macs, pair_run = nil,
        pair_search = false, finder = finder }
    PluginShare.kobodraw = s
    SyncLoop.attach(s)
    return s
end

-- Puts the Draw entry first in the Tools tab of the file manager menu and
-- the reader menu.
local function pin_to_tools()
    for __, name in ipairs({ "ui/elements/filemanager_menu_order", "ui/elements/reader_menu_order" }) do
        local ok, order = pcall(require, name)
        local tools = ok and type(order) == "table" and order.tools
        if type(tools) == "table" and not util.arrayContains(tools, "kobodraw") then
            table.insert(tools, 1, "kobodraw")
        end
    end
end

local KoboDraw = WidgetContainer:extend{
    name = "kobodraw",
    is_doc_only = false,
}

function KoboDraw:init()
    UnpaintedTaps.install()
    self.shared = shared()
    pin_to_tools()
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    if self.ui and self.ui.highlight then
        self:hook_highlights(self.ui.highlight)
        self:hook_picture_hold(self.ui.highlight)
    end
    if self.ui and self.ui.document then
        self.highlight_pages = HighlightPages.new(self)
    end
    PageOverlay.attach(self:page_notes_opts())
    -- The plugin's instance in the open reader, for changes from the hub.
    if self.ui and self.ui.document then
        self.shared.reader = self
    end
    SleepSend.install(function(say) self:send_before_sleep(say) end)
end

-- The moments the pages with highlights are brought up to date
-- (highlight_pages.lua), and pages may show again whose notes lack
-- something. None of them stops the event.
function KoboDraw:onAnnotationsModified()
    PageNotes.wake(self)
    if self.highlight_pages then
        self.highlight_pages:soon()
    end
end

KoboDraw.onDocumentRerendered = KoboDraw.onAnnotationsModified
KoboDraw.onChangeViewMode = KoboDraw.onAnnotationsModified

-- KOReader saves the book's settings while it is open (sleep, its
-- timer): the pass runs at once for a short moment, so its record is
-- saved with them. At closing KOReader saves them once the document is
-- gone, so the pass runs when the book closes (CloseDocument), before.
function KoboDraw:onSaveSettings()
    if self.highlight_pages then
        self.highlight_pages:now()
    end
end

-- What the page notes of the reader (page_overlay.lua) work with.
function KoboDraw:page_notes_opts()
    return { ui = self.ui, store = self.shared.store, settings = self.shared.settings,
        book = function() return self:open_book() end,
        open_other = function(id) PageNotes.open_other(self, id) end,
        layout_shown = function(layout)
            PageNotes.wake(self, true)
            PageNotes.tell_unplaced(self, layout)
        end }
end

function KoboDraw:onDispatcherRegisterActions()
    Dispatcher:registerAction("kobodraw_open", {
        category = "none",
        event = "KoboDrawOpen",
        title = _("Draw: open last note"),
        general = true,
    })
    -- Kept for a gesture bound to it by an older release: it opens the
    -- book's free sheet. Without a section flag (reader, general and the
    -- rest) the gesture manager lists it nowhere for a new binding, while
    -- a binding made before still shows this title and runs it
    -- (dispatcher.lua: _addItem lists only actions of a section,
    -- isActionEnabled refuses only for a section of another context).
    Dispatcher:registerAction("kobodraw_book_note", {
        category = "none",
        event = "KoboDrawBookNote",
        title = _("Draw: free sheet of this book"),
    })
    Dispatcher:registerAction("kobodraw_page_notes", {
        category = "none",
        event = "KoboDrawPageNotes",
        title = _("Draw: draw on this page"),
        reader = true,
    })
    Dispatcher:registerAction("kobodraw_page_picture", {
        category = "none",
        event = "KoboDrawPagePicture",
        title = _("Draw: picture of this page"),
        reader = true,
    })
    Dispatcher:registerAction("kobodraw_page_ink", {
        category = "none",
        event = "KoboDrawPageInk",
        title = _("Draw: pen writes on the page on or off"),
        reader = true,
    })
    Dispatcher:registerAction("kobodraw_page_pen", {
        category = "none",
        event = "KoboDrawPagePen",
        title = _("Draw: pen writes or highlights on the page"),
        reader = true,
    })
end

function KoboDraw:onKoboDrawPagePicture()
    if not self:open_book() then
        return false
    end
    self:picture_of_page()
    return true
end

function KoboDraw:onKoboDrawPageNotes()
    if not self:open_book() then
        return false
    end
    self:draw_on_page()
    return true
end

-- "Draw on this page", from the Draw menu or its gesture: the book's note
-- beside the page in the middle of the screen, or, where the reading mode
-- cannot show it, a choice of the free sheet or a picture of the page
-- (PageNotes.open).
function KoboDraw:draw_on_page()
    PageNotes.open(self)
end

-- The reader is ready: the pen in the reader (page_notes.lua: the swipe
-- that opens the page canvas and the ink on the page, as the settings
-- say), and the pages with highlights are brought up to date.
function KoboDraw:onReaderReady()
    PageNotes.attach(self)
    if self.highlight_pages then
        self.highlight_pages:soon()
    end
    SyncLoop.soon()
end

-- Also at KOReader's start with Wi-Fi on already, and after sleep.
function KoboDraw:onNetworkConnected()
    SyncLoop.soon()
end

-- The reader gives up the pen (what it wrote on the page is saved first).
function KoboDraw:onCloseWidget()
    PageNotes.detach(self)
    self.shared.store:save_index()
    if self.shared.reader == self then
        self.shared.reader = nil
    end
end

-- The book closes: after the pen's ink is saved, the pages with
-- highlights are brought up to date and get their pictures one last time (KOReader's
-- SaveSettings comes after the document is gone).
function KoboDraw:onCloseDocument()
    PageNotes.detach(self)
    if self.highlight_pages then
        self.highlight_pages:closing()
        PageNotes.fill_now(self, HighlightPages.BUDGET)
    end
end

-- The setting "Pen swipe opens the canvas" or "Pen writes on the page"
-- turned on or off: the reader's stylus callback, the swipe zones and the
-- ink on the page go in or out of this reader at once, as the settings
-- say (PageNotes.attach). What the pen wrote is saved first.
function KoboDraw:pen_settings_changed()
    PageNotes.detach(self)
    PageNotes.attach(self)
end

-- Turns Pen writes on the page on or off: the Draw book menu entry and
-- the Dispatcher action, the same setting as in Settings.
function KoboDraw:toggle_page_ink()
    local settings = self.shared.settings
    settings:set("pen_on_page", not settings:get("pen_on_page"))
    self:pen_settings_changed()
end

function KoboDraw:onKoboDrawPageInk()
    if not self:open_book() then
        return false
    end
    self:toggle_page_ink()
    return true
end

-- Turns the pen on the page into a highlighter or back (page_ink.lua): the
-- Draw book menu entry and the Dispatcher action. Holds for the next stroke.
function KoboDraw:toggle_page_pen()
    local settings = self.shared.settings
    settings:set("page_pen", settings:get("page_pen") == "highlight" and "write" or "highlight")
end

function KoboDraw:onKoboDrawPagePen()
    if not (self:open_book() and Highlights.supported(self.ui)) then
        return false
    end
    self:toggle_page_pen()
    UIManager:show(InfoMessage:new{ text = Messages.page_pen(self.shared.settings:get("page_pen")), timeout = 2 })
    return true
end

-- Before the reader shows another page, and before the device sleeps,
-- what the pen wrote on the page is saved, a stroke in progress included.
function KoboDraw:onPageUpdate()
    PageNotes.flush_ink(self)
    PageNotes.wake(self)
end

KoboDraw.onPosUpdate = KoboDraw.onPageUpdate
KoboDraw.onSuspend = KoboDraw.onPageUpdate

-- A note put into the folder while the device slept is found (Store:_look).
function KoboDraw:onResume()
    self.shared.store.listed = false
end

-- Writes at once, for about `budget` seconds, what still waits to be
-- written of the open book's page notes: the ink on the page or in the open
-- canvas, the pages with highlights and the pictures of the pages, so the
-- Mac gets each page with its content. The canvas stays as it is.
function KoboDraw:finish_pages(budget)
    local t0 = time.now()
    PageNotes.flush_ink(self)
    local canvas = Canvas.current()
    if canvas and not canvas:finish_notes() then
        return
    end
    if self.highlight_pages then
        self.highlight_pages:now(budget, true)
    end
    PageNotes.fill_now(self, budget - time.to_s(time.now() - t0))
end

-- Makes the notes the same on the tablet and the Mac without a tap, and
-- returns the result of SyncNow:run_quiet; opts as there. What is not
-- written yet of the open note and the open book's page notes is written
-- first (finish_pages). While the pen draws on the page, or is down or near
-- on an open note, nothing is done (busy): the screen must not wait under it.
function KoboDraw:send_quietly(opts)
    local canvas = Canvas.current()
    if canvas and canvas:pen_near() or PageNotes.stroke_down(self) then
        return { ok = false, reason = "busy", sent = 0 }
    end
    local ok, result = pcall(function()
        return self:sync_now_runner():run_quiet(opts)
    end)
    if not ok then
        logger.err("kobodraw: sending the notes without a tap failed:", result)
        return { ok = false, reason = "failed", sent = 0 }
    end
    return result
end

-- For other plugins and user patches: syncs the notes with the Mac, on
-- UIManager:broadcastEvent(Event:new("KoboDrawSendNotes", callback)).
-- callback(result) is called once, before the event returns, with the
-- result of send_quietly, which shows nothing.
function KoboDraw:onKoboDrawSendNotes(callback)
    callback(self:send_quietly())
    return true
end

-- The device goes to sleep (sleep_send.lua): syncs the notes with the Mac
-- when the setting says so. say(text) shows a message, used only
-- once notes really go.
function KoboDraw:send_before_sleep(say)
    if not self.shared.settings:get("send_before_sleep") then
        return
    end
    self:send_quietly{
        limit = SyncNow.SLEEP_LIMIT,
        on_count = function(total, mac)
            if total > 0 then
                say(Messages.sync_sending(total, mac.hub))
            end
        end,
    }
end

-- The page canvas left page n of `book` (a page turn or closing), whose
-- note may have changed: the reader loads that note again at its next
-- paint.
function KoboDraw:page_left(book, n)
    PageOverlay.changed(book, n)
end

function KoboDraw:onKoboDrawOpen()
    self:open_last()
    return true
end

-- The book open in this instance's reader, or nil: the reader and the
-- file manager each have their own instance of the plugin, and only the
-- reader's has a document. Read each time from the reader, which is
-- cheap, so a title edited in KOReader while the book is open (Book
-- information) is the one used; doc_props is filled once the reader is
-- ready, before any Draw action can run.
function KoboDraw:open_book()
    if not (self.ui and self.ui.document) then
        return nil
    end
    return BookUI.book_of(self.ui)
end

function KoboDraw:onKoboDrawBookNote()
    if not self:open_book() then
        return false
    end
    self:open_book_note()
    return true
end

-- Opens the note of the book in the reader: the book canvas at its free
-- sheet, or the sheet alone where the book canvas cannot show
-- (PageNotes.open_sheet), with the reader's place for the page stamp.
-- Closing it shows the reader again. how (optional): from_list (from the
-- notes list: at the page written on last when the sheet is empty).
function KoboDraw:open_book_note(how)
    local book = self:open_book()
    if not book then
        return
    end
    PageNotes.open_sheet(self, { stamp_ref = BookUI.here(self.ui, book), from_list = how and how.from_list })
end

-- Opens the note of the book in the reader alone, as an ordinary note,
-- created on first use and named after the title. how: stamp_ref (the
-- reader's place, for the page stamp), card (the id of a drawing whose
-- card screen opens). Closing it shows the reader again at the same page.
function KoboDraw:open_book_note_alone(how)
    local book = self:open_book()
    if not book then
        return
    end
    local id, why = self:book_note_id(book)
    if not id then
        tell(why)
        return
    end
    self:open_note(id, { stamp_ref = how.stamp_ref, book = book, from_book = true, card = how.card })
end

-- The id of the note of a book, which is created and saved when there is
-- none yet (PageNotes.new_book_note). nil and why not when it could not
-- be made. A note of the book that cannot be read is still its note: no
-- second one is made beside it.
function KoboDraw:book_note_id(book)
    local store = self.shared.store
    local id = store:find_book(book)
    if id then
        return id
    end
    local note, err = PageNotes.new_book_note(self.shared, book)
    local ok
    if note then
        ok, err = store:save(note)
    end
    if not ok then
        logger.warn("kobodraw: cannot make the note of a book:", err)
        return nil, Messages.note_not_made(err)
    end
    return note.id
end

-- Opens the note of a book from the notes list or Open last note
-- (`sheet`: the id of the book's own note, nil for a book with page notes
-- only; `rotation` as for open_note): the book canvas at the free sheet,
-- or at the page written on last when the sheet is empty,
-- in the reader that shows the book, or once the book opened there (the
-- reader's own instance of the plugin opens it then; this one may be the
-- file manager's). When the book is no longer on the tablet the sheet
-- opens alone as an ordinary note, and one message says why.
function KoboDraw:open_book_entry(book, sheet, rotation)
    -- The reader is laid out for KOReader's rotation: the one the list
    -- held for the note it came from goes back first.
    local function turn_back()
        if rotation and rotation ~= Device.screen:getRotationMode() then
            Device.screen:setRotationMode(rotation)
            UIManager:setDirty(nil, "full")
        end
        rotation = nil
    end
    local opened = BookUI.in_reader({ file = book.file, id = book.id }, book, function(reader)
        turn_back()
        UIManager:nextTick(function()
            local plugin = reader.kobodraw
            if plugin and plugin:open_book() then
                plugin:open_book_note({ from_list = true })
            end
        end)
    end, turn_back)
    if opened then
        return
    end
    if sheet then
        self:open_note(sheet, { rotation = rotation })
        tell(Messages.book_gone(book.file, true))
    else
        tell(Messages.book_gone(book.file, false))
    end
end

-- Cards: drawings attached to highlights.

-- Adds "Draw note" to the dialog KOReader shows over selected text and to
-- the one of a tapped highlight, and offers the drawing when a highlight
-- that has one is tapped.
function KoboDraw:hook_highlights(hl)
    hl:addToHighlightDialog("12_draw_note", function(this, index)
        return {
            text = _("Draw note"),
            enabled = this.selected_text ~= nil or this.hold_pos ~= nil,
            callback = function()
                self:draw_note{ hl = this, index = index }
            end,
        }
    end)
    -- The dialog of a tapped highlight has no way in for a button: once
    -- KOReader shows it, it is laid out again with one more row. When that
    -- fails KOReader's own is shown again.
    local show_dialog = hl.showHighlightDialog
    hl.showHighlightDialog = function(this, index)
        show_dialog(this, index)
        local dialog = UIManager:getTopmostVisibleWidget()
        local ok, err = pcall(self.add_draw_row, self, this, index, dialog)
        if not ok then
            logger.warn("kobodraw: cannot add Draw note to the dialog of a highlight:", err)
            UIManager:close(dialog)
            show_dialog(this, index)
        end
    end
    -- A tapped highlight goes through showHighlightNoteOrDialog. The
    -- instance gets its own version that offers the drawing first; any
    -- failure falls back to KOReader's own.
    local original = hl.showHighlightNoteOrDialog
    hl.showHighlightNoteOrDialog = function(this, index)
        local item = this.ui.annotation and this.ui.annotation.annotations[index]
        if BookUI.is_marked(item) then
            local ok, shown = pcall(self.offer_card, self, this, index, original)
            if not ok then
                logger.warn("kobodraw: cannot offer the drawing of a highlight:", shown)
            end
            if ok and shown then
                return
            end
        end
        return original(this, index)
    end
end

-- Puts Draw note under the first row (Note is in it) of KOReader's dialog
-- of the highlight `index`. Any other widget stays as it is.
function KoboDraw:add_draw_row(hl, index, dialog)
    if not (dialog and dialog.name == "edit_highlight_dialog" and dialog.buttons and dialog.reinit) then
        return
    end
    table.insert(dialog.buttons, 2, { {
        text = _("Draw note"),
        callback = function()
            UIManager:close(dialog)
            self:draw_note{ hl = hl, index = index }
        end,
    } })
    -- The order of the buttons for the keys, made anew with them.
    dialog.layout = nil
    dialog:reinit()
end

-- The book note of the book in the reader and its cards; creates the note
-- when `create` is set. Returns note, cards, or nil, nil and, when the book
-- has a note that cannot be read or none could be made, the text that says
-- why.
function KoboDraw:book_cards(create)
    local book = self:open_book()
    if not book then
        return nil
    end
    local store = self.shared.store
    local id, why
    if create then
        id, why = self:book_note_id(book)
    else
        id = store:find_book(book)
    end
    if not id then
        return nil, nil, why
    end
    local note, err, kind = store:load(id, book)
    if not note then
        logger.warn("kobodraw: cannot read the note of the book", id, err)
        return nil, nil, Messages.note_unreadable(kind, err, store:path(id))
    end
    return note, Cards.list(note)
end

-- Shows what can be done with a tapped highlight that has a drawing.
-- Returns false when its drawing is not found.
function KoboDraw:offer_card(hl, index, original)
    local item = hl.ui.annotation.annotations[index]
    local note, cards = self:book_cards(false)
    local card = note and Cards.find_link(cards, BookUI.item_link(self.ui, item))
    if not card then
        return false
    end
    local dialog
    local function button(text, fn)
        return {
            text = text,
            callback = function()
                UIManager:close(dialog)
                fn()
            end,
        }
    end
    dialog = ButtonDialog:new{
        title = Cards.title(card),
        title_align = "center",
        buttons = {
            { button(_("Open drawing"), function() self:open_card(note.id, card.id) end) },
            {
                button(_("Highlight menu"), function() hl:showHighlightDialog(index) end),
                button(_("Show note"), function() original(hl, index) end),
            },
            { button(_("Cancel"), function() end) },
        },
    }
    UIManager:show(dialog)
    return true
end

-- Opens the drawing of what the owner picked in the book, made first when
-- it has none: the one way in, whatever was picked. `what` is
--   { hl, index }  the highlight `index`
--   { hl }         the text selected in ReaderHighlight `hl`, which is saved
--                  as a normal highlight, unless its words have a drawing
--   { picture, ref, on_it, pic }  a picture, always a new drawing
--                  (add_picture_card)
-- A highlight gives the drawing its text as the header and is marked as
-- having one (BookUI.mark_drawing). The book's note is read once here (the
-- card screen reads it again), before a highlight is saved: none is made
-- for a drawing that cannot be.
function KoboDraw:draw_note(what)
    local hl = what.hl
    local annotations = self.ui.annotation and self.ui.annotation.annotations or {}
    local item = what.index and annotations[what.index]
    local sel
    if hl then
        if hl.highlight_dialog then
            UIManager:close(hl.highlight_dialog)
            hl.highlight_dialog = nil
        end
        if not item then
            if hl.hold_pos and not hl.selected_text then
                hl:highlightFromHoldPos()
            end
            sel = hl.selected_text
            if not (sel and sel.pos0 and sel.pos1) then
                hl:clear()
                return
            end
        end
    end
    local note, cards, why = self:book_cards(true)
    local card = note and sel and BookUI.card_for_selection(self.ui, cards, sel)
    if note and sel and not card then
        local saved = hl:saveHighlight(true)
        item = saved and annotations[saved]
    end
    if hl then
        hl:clear()
    end
    if not note then
        tell(why or _("The note of this book cannot be opened."))
        return
    end
    if item then
        local link = BookUI.item_link(self.ui, item)
        card = Cards.find_link(cards, link) or self:add_card(note, cards, {
            hl = link,
            ref = BookUI.item_ref(self.ui, self:open_book(), item),
            quote = item.text,
        })
        BookUI.mark_drawing(self.ui, item)
    elseif what.picture then
        card = self:add_picture_card(note, cards, what)
    end
    if card then
        self:open_card(note.id, card.id)
    end
end

-- Adds a card to a note, to the right of the other cards and of all ink,
-- and saves the note. args: ref, hl, pic, quote, picture, picture_max (cards.lua).
-- Returns the new card.
function KoboDraw:add_card(note, cards, args)
    local screen = Device.screen
    -- Made only to measure text, but every renderer sets the arrowhead
    -- factor, so it gets the setting.
    local renderer = Renderer.new{ width_multiplier = self.shared.settings:get("width_multiplier") }
    args.id = Cards.new_id(os.time())
    args.x = Cards.next_x(cards, note:content_box())
    args.w = math.min(screen:getWidth(), screen:getHeight())
    args.next_id = function(t) return note:next_id(t) end
    args.next_seed = function() return note:next_seed() end
    args.now_ms = note:now_ms()
    args.measure = function(line, size) return renderer:measure_line(line, size) end
    if args.picture and not args.picture_max then
        args.picture_max = Cards.picture_max(args.w, screen:getWidth(), screen:getHeight())
    end
    local elements = Cards.header(args)
    note:apply(Ink.change(nil, elements))
    self.shared.store:save(note)
    return Cards.get(note, args.id)
end

-- Opens the card screen of a card in the note of the book in the reader:
-- in the book canvas at its free sheet, or in the sheet alone where the
-- book canvas cannot show (PageNotes.open_sheet).
function KoboDraw:open_card(note_id, card_id)
    local book = self:open_book()
    if book then
        PageNotes.open_sheet(self, { card = card_id, stamp_ref = BookUI.here(self.ui, book) })
        return
    end
    self:open_note(note_id, {
        card = card_id,
        book = book,
        from_book = book ~= nil,
        stamp_ref = book and BookUI.here(self.ui, book),
    })
end

-- Picture cards.

-- "Draw: picture of this page": takes a picture of the page as the screen
-- shows it, lets the reader keep a part of it and makes a card of it.
function KoboDraw:picture_of_page()
    local book = self:open_book()
    if not book then
        return
    end
    local ref = BookUI.here(self.ui, book)
    -- Chosen from the menu over a note, the note covers the page: it
    -- closes (saved) first.
    local open = Canvas.current()
    if open then
        UIManager:close(open)
    end
    -- Wait for the menu or gesture that started this to be gone from the
    -- screen, then copy it.
    UIManager:nextTick(function()
        UIManager:forceRePaint()
        local ok, shot = pcall(BookUI.page_picture)
        if not ok then
            logger.warn("kobodraw: cannot copy the screen:", shot)
            tell(_("The page could not be copied."))
            return
        end
        local crop
        crop = CropScreen:new{
            picture = shot,
            on_rect = function(r) self:ask_picture_use(crop, shot, r, ref) end,
            on_cancel = function() shot:free() end,
        }
        UIManager:show(crop)
    end)
end

-- Asks what to do with the part `r` of the page picture: put it at the
-- top of the card (Draw under it) or into the drawing area (Draw on it).
function KoboDraw:ask_picture_use(crop, shot, r, ref)
    local dialog
    local function use(on_it)
        UIManager:close(dialog)
        local data, err = BookUI.png_of(shot, r, self.shared.store.dir)
        UIManager:close(crop)
        shot:free()
        if not data then
            logger.warn("kobodraw: cannot write the page picture:", err)
            tell(_("The picture could not be made."))
            return
        end
        self:draw_note{ picture = data, ref = ref, on_it = on_it }
    end
    dialog = ButtonDialog:new{
        title = _("Draw with this picture"),
        title_align = "center",
        buttons = {
            {
                { text = _("Draw under it"), callback = function() use(false) end },
                { text = _("Draw on it"), callback = function() use(true) end },
            },
            {
                {
                    text = _("Cancel"),
                    callback = function()
                        UIManager:close(dialog)
                        crop:clear()
                    end,
                },
            },
        },
        tap_close_callback = function() crop:clear() end,
    }
    UIManager:show(dialog)
end

-- Adds a card of a picture to a note. `what` (draw_note): picture, its PNG
-- or JPEG bytes; on_it: the header has only the label and the picture is a
-- locked image at the top of the drawing area, otherwise the picture is the
-- header; ref, its place; pic, the picture of the book it was made of, for a
-- long press to find the card again (cards.lua), or nil. Returns the card,
-- or nil when the owner was told why not.
function KoboDraw:add_picture_card(note, cards, what)
    local mime, ext_or_err, w, h = ImageFiles.check(what.picture)
    if not mime then
        tell(T(_("The picture could not be made: %1"), tostring(ext_or_err)))
        return nil
    end
    local store = self.shared.store
    local file_id = ImageFiles.new_id(Pairing.random_bytes)
    local ok, err = store:write_file(note.id, file_id, what.picture)
    if not ok then
        tell(T(_("The picture could not be saved: %1"), tostring(err)))
        return nil
    end
    note.files[file_id] = ImageFiles.meta(file_id, mime, note.clock())
    local card = self:add_card(note, cards, { ref = what.ref, pic = what.pic,
        picture = not what.on_it and { file_id = file_id, w = w, h = h } or nil })
    if what.on_it then
        local box = Cards.picture_box(card, w, h)
        note:apply(Ink.change(nil, {
            Excalidraw.image(note:next_id("image"), file_id, box.x, box.y, box.w, box.h,
                note:next_seed(), note.clock()),
        }))
        store:save(note)
    end
    return card
end

-- Long press on a picture in a book.

-- Gives the reader's ReaderHighlight its own onHold: a long press on a
-- picture shows it in KOReader's image viewer with the Draw buttons above
-- KOReader's own. Anything else, the setting off and any failure go to
-- KOReader's own long press.
function KoboDraw:hook_picture_hold(hl)
    local original = hl.onHold
    if type(original) ~= "function" then
        return
    end
    hl.onHold = function(this, arg, ges)
        if self.shared.settings:get("picture_hold") then
            local ok, shown = pcall(self.offer_picture, self, this, ges)
            if not ok then
                logger.warn("kobodraw: cannot offer the picture under a long press:", shown)
            elseif shown then
                return true
            end
        end
        return original(this, arg, ges)
    end
end

-- Shows the picture under a long press with the Draw buttons. Returns
-- false when there is none.
function KoboDraw:offer_picture(hl, ges)
    local pic = BookPicturesUI.find(hl.ui, hl, ges)
    if not pic then
        return false
    end
    local ok, err = pcall(self.show_picture, self, hl, pic)
    if not ok then
        -- KOReader's long press runs instead and gets the picture again.
        BookPicturesUI.drop(pic)
        error(err, 0)
    end
    return true
end

-- The viewer with the Draw row: Open drawing (when a card was made of
-- this picture), Draw on it, Draw under it. Its own Close is the way out.
-- The viewer takes over the picture; until it does, a failure leaves the
-- picture to the caller.
function KoboDraw:show_picture(hl, pic)
    local book = assert(self:open_book(), "no book")
    pic.ref = BookPicturesUI.ref(self.ui, book, pic)
    local note, cards = self:book_cards(false)
    local card = BookPicturesUI.card_of(self.ui, pic, cards)
    local viewer
    local row = {}
    if card then
        row[1] = {
            text = _("Open drawing"),
            callback = function()
                viewer:finish()
                UIManager:nextTick(function()
                    UIManager:forceRePaint()
                    self:open_card(note.id, card.id)
                end)
            end,
        }
    end
    row[#row + 1] = { text = _("Draw on it"), callback = function() self:draw_picture(viewer, pic, true) end }
    row[#row + 1] = { text = _("Draw under it"), callback = function() self:draw_picture(viewer, pic, false) end }
    -- What KOReader's long press does when it shows a picture.
    hl:clear()
    hl.hold_pos = nil
    hl._hold_from_keyselection = nil
    if hl.ui.keyselection then
        hl.ui.keyselection:stopHighlightIndicator()
    end
    -- Loaded on first use, so plugin start does not pay for KOReader's
    -- image viewer.
    local PictureViewer = require("kobodraw.picture_viewer")
    if type(pic.image) == "function" then
        -- An SVG: drawn again larger for a card (book_pictures_ui.lua).
        pic.svg = pic.image
    end
    viewer = PictureViewer:new{
        image = pic.image,
        with_title_bar = false,
        fullscreen = true,
        buttons_visible = true,
        draw_row = row,
    }
    pic.image = nil
    if viewer.draw_row_failed then
        self:picture_dialog(viewer, row)
        return
    end
    UIManager:show(viewer)
end

-- Draw on it or Draw under it: the picture is written while the viewer
-- still holds it, the viewer closes, and once the reader is painted again
-- the card is made and opened.
function KoboDraw:draw_picture(viewer, pic, on_it)
    local ok, data, err = pcall(BookPicturesUI.image_data, self.ui, pic, viewer, self.shared.store.dir)
    if not ok then
        data, err = nil, data
    end
    viewer:finish()
    UIManager:nextTick(function()
        UIManager:forceRePaint()
        if not data then
            logger.warn("kobodraw: cannot make the picture of a long press:", err)
            tell(_("The picture could not be made."))
            return
        end
        self:draw_note{ picture = data, ref = pic.ref, on_it = on_it, pic = BookPictures.identity(pic) }
    end)
end

-- The Draw row in a dialog over the book, for a KOReader whose image
-- viewer did not take the row (picture_viewer.lua): its buttons, then
-- Show picture (the viewer as KOReader shows it) and Cancel.
function KoboDraw:picture_dialog(viewer, row)
    local dialog
    local function button(entry)
        return {
            text = entry.text,
            callback = function()
                UIManager:close(dialog)
                entry.callback()
            end,
        }
    end
    local buttons = {}
    if #row == 3 then
        buttons[1] = { button(row[1]) }
    end
    buttons[#buttons + 1] = { button(row[#row - 1]), button(row[#row]) }
    buttons[#buttons + 1] = {
        button({ text = _("Show picture"), callback = function() viewer:show_plain() end }),
        button({ text = _("Cancel"), callback = function() viewer:finish() end }),
    }
    dialog = ButtonDialog:new{
        title = _("Picture"),
        title_align = "center",
        buttons = buttons,
        tap_close_callback = function() viewer:finish() end,
    }
    UIManager:show(dialog)
end

-- The "Notes in this book" list, the one place that decides what it
-- holds: the free sheet (made on first use), the drawings of the book's
-- note left to right, the pages with notes (PageOverlay.page_items), a
-- hint when there are neither, then Picture of this page.
function KoboDraw:book_notes_menu()
    local items = {
        { text = _("Free sheet"), callback = function() self:open_book_note() end },
    }
    local note, cards, why = self:book_cards(false)
    if why then
        -- The book's note cannot be read: say so instead of no drawings.
        items[#items + 1] = {
            text = _("The note of this book cannot be read (tap for details)"),
            keep_menu_open = true,
            callback = function() tell(why) end,
        }
    end
    for __, card in ipairs(cards or {}) do
        -- A card without a quote or picture is named by its place already.
        local title = Cards.title(card, 40)
        local place = card.ref and Book.label(card.ref) or ""
        items[#items + 1] = {
            text = (place ~= "" and place ~= title) and T("%1 (%2)", title, place) or title,
            callback = function() self:open_card(note.id, card.id) end,
        }
    end
    for __, item in ipairs(PageOverlay.page_items(self:page_notes_opts())) do
        items[#items + 1] = item
    end
    if #items == 1 then
        items[2] = {
            text = _("Nothing here yet. Write beside a page, or select text and tap Draw note."),
            enabled = false,
        }
    end
    items[#items].separator = true
    items[#items + 1] = {
        text = _("Picture of this page"),
        callback = function() self:picture_of_page() end,
    }
    return items
end

-- Notes and canvas.

-- Opens a note on the canvas. opts (optional): book (the book block of
-- the book open in the reader, which a book note's own is brought up to
-- date with, for a moved file), stamp_ref (the reader's place, for the
-- page stamp), from_book (closing shows the reader again), card (the id
-- of a card whose card screen opens), rotation (the rotation to put back
-- when the note closes, handed over by the notes list), backdrop (a
-- PageBackdrop: the document page drawn under the ink, which the canvas
-- frees when it closes), note (the note `id` already in memory, such as a
-- page note not on disk yet: it is not loaded again), pages (the pages a
-- page canvas turns, page_notes.lua), on_closed (called when the canvas
-- closed and saved). The canvas keeps
-- opts as open_opts, so a speed test can open the note again the same way
-- (test_opts).
function KoboDraw:open_note(id, opts)
    opts = opts or {}
    local s = self.shared
    -- A note picked from KOReader's menu over an open note: that one closes
    -- (and saves) first, so two canvases never share the pen and the sync.
    local open = Canvas.current()
    if open then
        UIManager:close(open)
    end
    -- What the pen wrote on the page is on disk before any canvas reads
    -- a note of this book.
    PageNotes.flush_ink(self)
    -- The Draw window of a note closed before, when a gesture opens a note
    -- while it shows: closing this note shows a new one.
    self:close_home()
    local note, err, kind = opts.note, nil, nil
    if not note then
        note, err, kind = s.store:load(id)
    end
    if not note then
        -- The list shows the note marked as one that cannot be read; the
        -- file stays as it is.
        logger.warn("kobodraw: cannot open note", id, err)
        self:show_browser(opts.rotation)
        tell(Messages.note_unreadable(kind, err, s.store:path(id)))
        return
    end
    if opts.book and note.book and not util.tableEquals(opts.book, note.book) then
        note.book = opts.book
        s.store:save(note)
    end
    s.sync:set_address(s.settings:get("hub_host"), s.settings:get("hub_port"))
    -- A page note is reached from its page, never as "Open last note".
    if not note.page then
        s.settings:set("last_note", note.id)
    end
    local from_book = opts.from_book == true
    UIManager:show(Canvas:new{
        note = note,
        store = s.store,
        sync = s.sync,
        settings = s.settings,
        rotation_before = opts.rotation,
        on_notes = function(rotation) self:show_browser(rotation) end,
        on_closed = opts.on_closed,
        on_exit = not from_book and function() self:show_home() end or nil,
        on_menu = self:menu_opener(),
        on_share = function(shared_note, ids) self:share(shared_note, ids) end,
        pick_mac = function(after) return self:sync_now_runner():pick_mac(_("Sync with which Mac?"), after) end,
        ask_where = function(after) self:sync_now_runner():ask_where(after) end,
        stamp_ref = opts.stamp_ref,
        card_id = opts.card,
        backdrop = opts.backdrop,
        pages = opts.pages,
        on_goto = function(ref) BookUI.go_to(ref, note.book) end,
        open_opts = opts,
    }, "full")
end

-- A function that opens the top menu of the file manager or reader this
-- plugin belongs to, while that one is still shown; nil when it has none.
function KoboDraw:menu_opener()
    local ui = self.ui
    local menu = ui and ui.menu
    if not (menu and menu.onShowMenu) then
        return nil
    end
    return function()
        for __, entry in ipairs(UIManager._window_stack) do
            if entry.widget == ui then
                menu:onShowMenu()
                return
            end
        end
    end
end

-- Makes a note and opens it; `rotation` as for open_note.
function KoboDraw:new_note(rotation)
    local s = self.shared
    local note, err = s.store:create(os.time())
    if not note then
        logger.warn("kobodraw: cannot make a new note:", err)
        tell(Messages.note_not_made(err))
        return
    end
    -- A new note gets the page pattern chosen in the settings.
    if Paper.set(note, s.settings:get("paper")) then
        s.store:save(note)
    end
    self:open_note(note.id, { rotation = rotation })
end

-- Opens the note last closed; the note of a book (its own note or one of
-- its page notes) opens as the notes list opens a book (open_book_entry).
function KoboDraw:open_last()
    local s = self.shared
    local id = s.settings:get("last_note")
    if id and s.store:exists(id) then
        -- From the index: opening reads the note file, which is slow enough once.
        local sum = s.store:summary(id)
        if sum and sum.book then
            self:open_book_entry(sum.book, not sum.page and id or s.store:find_book(sum.book))
            return
        end
        self:open_note(id)
        return
    end
    self:show_browser()
end

-- Shows the notes list. Coming from a note, the list keeps the screen
-- turned as the note had it and gets the rotation to put back
-- (Canvas:close_for_list), which it hands to the note opened from it or
-- puts back itself when it closes.
function KoboDraw:show_browser(rotation)
    -- Draw > Notes in KOReader's menu over an open note: the note closes
    -- (and saves) first, as with the side bar's Notes button, so a delete
    -- in the list cannot be undone by the canvas saving the note again.
    local open = Canvas.current()
    if open then
        rotation = open:close_for_list()
    end
    -- The same for what the pen wrote on the page.
    PageNotes.flush_ink(self)
    NotesBrowser.new{
        store = self.shared.store,
        settings = self.shared.settings,
        rotation = rotation,
        on_open = function(id, back, book)
            if book then
                self:open_book_entry(book, id, back)
            else
                self:open_note(id, { rotation = back })
            end
        end,
        on_new = function(back) self:new_note(back) end,
        on_sync = function(opts) self:sync_notes(opts) end,
        on_share = function(id) self:share_stored(id) end,
    }:show()
end

-- What Share by email needs of the plugin's shared state.
function KoboDraw:share_ctx()
    local s = self.shared
    return { settings = s.settings, store = s.store, net = s.net }
end

-- Shares a note in memory by email: the whole note, or the elements with
-- the ids (a selection).
function KoboDraw:share(note, ids)
    ShareUI.share(self:share_ctx(), { note = note, ids = ids })
end

-- Shares a stored note by email, from the notes list.
function KoboDraw:share_stored(id)
    local store = self.shared.store
    local note, err, kind = store:load(id)
    if not note then
        logger.warn("kobodraw: cannot share note", id, err)
        tell(Messages.note_unreadable(kind, err, store:path(id)))
        return
    end
    self:share(note, nil)
end

-- The Email entries of the settings menu: the account, Send to and Send
-- test email. The password shows only whether it is set.
function KoboDraw:email_menu()
    local settings = self.shared.settings
    local items = {}
    for __, field in ipairs(ShareUI.FIELDS) do
        if field.choices then
            items[#items + 1] = self:choice_item(field.label, field.key, field.choices)
        else
            items[#items + 1] = {
                text_func = function() return ShareUI.field_text(settings, field) end,
                keep_menu_open = true,
                callback = function(touchmenu)
                    ShareUI.edit_field(settings, field, function()
                        if touchmenu then
                            touchmenu:updateItems()
                        end
                    end)
                end,
            }
        end
    end
    items[#items].separator = true
    items[#items + 1] = {
        text = _("Send test email"),
        keep_menu_open = true,
        callback = function() ShareUI.send_test(self:share_ctx()) end,
    }
    return items
end

-- Closes the Draw window of show_home when it shows.
function KoboDraw:close_home()
    local home = self.shared.home
    self.shared.home = nil
    if home and UIManager:isWidgetShown(home) then
        UIManager:close(home)
    end
end

-- Dialog shown after a note is closed: the same first choices as the Draw
-- menu, so the next note is one tap away. There is one at most: the
-- shared state of the plugin instances keeps it, and showing it again or
-- opening a note closes the one shown.
function KoboDraw:show_home()
    self:close_home()
    local dialog
    local function button(text, fn)
        return {
            text = text,
            callback = function()
                UIManager:close(dialog)
                fn()
            end,
        }
    end
    dialog = ButtonDialog:new{
        title = _("Draw"),
        title_align = "center",
        buttons = {
            {
                button(_("New note"), function() self:new_note() end),
                button(_("Open last note"), function() self:open_last() end),
            },
            {
                button(_("Notes"), function() self:show_browser() end),
                button(_("Help"), function() self:show_help() end),
            },
            {
                button(_("Speed test"), function() self:speed_test() end),
                button(_("Close"), function() end),
            },
        },
    }
    self.shared.home = dialog
    UIManager:show(dialog)
end

-- What the speed tests need from the plugin: the shared state, where the
-- hub is and how to open a note again. reopen(canvas) is called with the
-- open note as a test closes it and returns what opens it again at the
-- end as it was: a book note with its book (Close goes back to the book),
-- on the card screen it showed, with a page stamp still to come. The
-- screen is not turned back: the note's close already put KOReader's
-- rotation back.
function KoboDraw:test_opts()
    local s = self.shared
    return {
        shared = s,
        hub_target = function()
            local host = s.settings:get("hub_host")
            if not host or host == "" then
                return nil
            end
            return { host = host, port = tonumber(s.settings:get("hub_port")) or Protocol.DEFAULT_PORT }
        end,
        reopen = function(c)
            local id, opened = c.note.id, c.open_opts or {}
            local how = {
                book = opened.book,
                from_book = opened.from_book,
                stamp_ref = c.stamp_ref,
                card = c.card and c.card.id,
            }
            return function()
                if s.store:exists(id) then
                    self:open_note(id, how)
                end
            end
        end,
    }
end

-- Runs the speed test (speedtest_ui.lua). A note that is open closes for
-- it and opens again at the end.
function KoboDraw:speed_test()
    -- Loaded on first use, so plugin start does not pay for it.
    require("kobodraw.speedtest_ui").start(self:test_opts())
end

-- Runs the picture speed test (picturebench_ui.lua), the same way.
function KoboDraw:picture_test()
    require("kobodraw.picturebench_ui").start(self:test_opts())
end

-- Draw > Update (update_ui.lua): checks GitHub for the latest release
-- and installs it when asked. Only on this tap: nothing checks at plugin
-- start or in the background. Loaded on first use.
function KoboDraw:update()
    require("kobodraw.update_ui").start({ net = self.shared.net })
end

function KoboDraw:show_help()
    UIManager:show(TextViewer:new{
        title = _("Draw help"),
        text = Help.text(),
    })
end

-- Menus.

function KoboDraw:addToMainMenu(menu_items)
    menu_items.kobodraw = {
        text = _("Draw"),
        sorting_hint = "tools",
        sub_item_table_func = function() return self:draw_menu() end,
    }
end

-- The Draw submenu, built each time it opens: the book entries, the notes,
-- then Settings, Help and Update, most used first. KOReader's TouchMenu
-- shows 10 entries per page unless the table asks for more, and never more
-- than the screen fits: 12 keeps the menu on one page upright on the Libra
-- Colour (13 fit); sideways (9 fit), its 10 book entries use two pages
-- (tests/smoke_menu.lua, tests/real/menu.lua).
function KoboDraw:draw_menu()
    local book_items = self:book_menu_items()
    local items = {}
    local function add(item)
        if item then items[#items + 1] = item end
    end
    add(book_items[1])
    add({
        text = _("New note"),
        callback = function() self:new_note() end,
    })
    add({
        text = _("Open last note"),
        callback = function() self:open_last() end,
        separator = true,
    })
    add(book_items[2])
    add({
        text = _("Notes"),
        callback = function() self:show_browser() end,
        separator = true,
    })
    add({
        text = _("Sync notes now"),
        keep_menu_open = true,
        callback = function() self:sync_notes() end,
        separator = true,
    })
    add(book_items[3])
    add(book_items[4])
    add({
        text = _("Settings"),
        sub_item_table_func = function() return self:safe_menu(self.settings_menu) end,
    })
    add({
        text = _("Help"),
        keep_menu_open = true,
        callback = function() self:show_help() end,
    })
    add({
        text = _("Update"),
        callback = function() self:update() end,
    })
    items.max_per_page = 12
    return items
end

-- The book entries in their Draw menu positions, or an empty list outside a book.
function KoboDraw:book_menu_items()
    if not self:open_book() then return {} end
    return {
        self:book_entry("draw"),
        self:book_entry("notes"),
        {
            text = _("Pen writes on the page"),
            checked_func = function() return self.shared.settings:get("pen_on_page") == true end,
            keep_menu_open = true,
            callback = function() self:toggle_page_ink() end,
        },
        Highlights.supported(self.ui) and {
            text = _("Pen highlights on the page"),
            enabled_func = function() return self.shared.settings:get("pen_on_page") == true end,
            checked_func = function() return self.shared.settings:get("page_pen") == "highlight" end,
            keep_menu_open = true,
            callback = function() self:toggle_page_pen() end,
        } or nil,
    }
end

-- The entries build(self) returns, built when a sub menu opens. A failure
-- is logged and said, and the sub menu then holds one entry that says it
-- again, so the Draw menu and its other entries stay usable.
function KoboDraw:safe_menu(build)
    local ok, items = pcall(build, self)
    if ok then
        return items
    end
    local message = tostring(items)
    logger.err("kobodraw: building the settings menu failed:", message)
    UIManager:nextTick(function()
        tell(T(_("Draw settings could not be built:\n%1"), message))
    end)
    return {
        {
            text = _("Settings failed to load (tap for details)"),
            keep_menu_open = true,
            callback = function()
                tell(message)
            end,
        },
    }
end

-- Each book-only Draw entry is decided here, in its menu position.
function KoboDraw:book_entry(which)
    if not self:open_book() then
        return nil
    end
    if which == "draw" then
        return {
            text = _("Draw on this page"),
            callback = function() self:draw_on_page() end,
        }
    elseif which == "notes" then
        return {
            text = _("Notes in this book"),
            sub_item_table_func = function() return self:book_notes_menu() end,
        }
    end
end

-- Edits a setting through an InputDialog. A number setting
-- (Settings.NUMBERS) takes only the numbers its rule allows: anything else
-- is said and the dialog stays. opts: help (text under the title), apply
-- (called with the new value instead of storing it under `key`). The
-- dialog is modal, so it also shows above an open note; it closes before
-- the value applies, and then touchmenu, when given, is drawn again.
function KoboDraw:edit_setting(label, key, opts, touchmenu)
    opts = opts or {}
    local settings = self.shared.settings
    local rule = Settings.NUMBERS[key]
    local dialog
    local function save()
        local value = dialog:getInputText()
        if rule then
            value = Settings.number(key, value)
            if not value then
                tell(Messages.number_refused(label, rule))
                return
            end
        end
        UIManager:close(dialog)
        if opts.apply then
            opts.apply(value)
        else
            settings:set(key, value)
            self:setting_changed(key)
        end
        if touchmenu then
            touchmenu:updateItems()
        end
    end
    dialog = InputDialog:new{
        title = label,
        input = tostring(settings:get(key) or ""),
        input_type = rule and "number" or nil,
        description = opts.help,
        modal = true,
        buttons = {
            {
                { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
                { text = _("Save"), is_enter_default = true, callback = save },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Menu item that edits a setting with edit_setting; opts as there.
function KoboDraw:input_item(label, key, opts)
    local settings = self.shared.settings
    return {
        text_func = function()
            local v = settings:get(key)
            if v == nil or v == "" then v = _("not set") end
            return T("%1: %2", label, tostring(v))
        end,
        keep_menu_open = true,
        callback = function(touchmenu) self:edit_setting(label, key, opts, touchmenu) end,
    }
end

-- Sub menu of radio items for a setting with fixed values.
function KoboDraw:choice_item(label, key, choices)
    local settings = self.shared.settings
    local sub = {}
    for __, c in ipairs(choices) do
        sub[#sub + 1] = {
            text = c[2],
            radio = true,
            checked_func = function() return settings:get(key) == c[1] end,
            callback = function()
                settings:set(key, c[1])
                self:setting_changed(key)
            end,
        }
    end
    return {
        text_func = function()
            local current = settings:get(key)
            for __, c in ipairs(choices) do
                if c[1] == current then
                    return T("%1: %2", label, c[2])
                end
            end
            return label
        end,
        sub_item_table = sub,
    }
end

-- Menu item that turns a setting on and off. opts: help (text shown on a
-- long press), changed (called with the settings after a change),
-- separator (a line under the item).
function KoboDraw:toggle_item(label, key, opts)
    local settings = self.shared.settings
    local changed = opts and opts.changed
    return {
        text = label,
        help_text = opts and opts.help,
        separator = opts and opts.separator,
        checked_func = function() return settings:get(key) == true end,
        callback = function()
            settings:set(key, not settings:get(key))
            if changed then
                changed(settings)
            end
            self:setting_changed(key)
        end,
    }
end

-- Tells the open note, if there is one, that a setting changed in the
-- menu, so the change takes effect there at once. An error is logged and
-- the setting stays saved for the next note.
function KoboDraw:setting_changed(key)
    local open = Canvas.current()
    if not open then
        return
    end
    local ok, err = xpcall(open.apply_settings, debug.traceback, open, key)
    if not ok then
        logger.err("kobodraw: applying the setting", key, "to the open note failed:", err)
    end
end

-- Switches to a hub address and remembers it in the history. Picking the
-- address in use again tries once more after an unknown certificate.
function KoboDraw:use_hub(host)
    local settings = self.shared.settings
    settings:use_hub(host)
    self.shared.sync:set_address(host, settings:get("hub_port"))
    self.shared.sync:retry()
end

-- The hub port in use.
function KoboDraw:hub_port()
    return tonumber(self.shared.settings:get("hub_port")) or Protocol.DEFAULT_PORT
end

-- Asks the network which hubs are there, while a modal message says so,
-- and hands the result to on_result. Returns false when another search
-- for another port runs.
function KoboDraw:search_network(text, on_result)
    local looking = InfoMessage:new{ text = text }
    UIManager:show(looking)
    local handle = self.shared.finder:find(self:hub_port(), function(result)
        UIManager:close(looking)
        on_result(result)
    end)
    if not handle then
        UIManager:close(looking)
        tell(_("The tablet is already looking for a Mac. Try again in a moment."))
        return false
    end
    return true
end

-- Lets the user pick one of the hubs found, by name and address. The
-- dialog is modal, so it shows above an open note too.
function KoboDraw:pick_hub(title, hubs, on_pick)
    local dialog
    local buttons = {}
    for __, hub in ipairs(hubs) do
        buttons[#buttons + 1] = { {
            text = Messages.hub_choice(hub, self.shared.macs:find(hub.fingerprint) ~= nil),
            callback = function()
                UIManager:close(dialog)
                on_pick(hub)
            end,
        } }
    end
    buttons[#buttons + 1] = { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } }
    dialog = ButtonDialog:new{
        title = title,
        title_align = "center",
        modal = true,
        buttons = buttons,
    }
    UIManager:show(dialog)
end

-- "Find the Mac on this network": lists the hubs that answer, with their
-- name, address and whether this tablet is paired with them. Picking one
-- makes its address the hub address; after() runs then.
function KoboDraw:find_mac(after)
    when_connected(_("Waiting for Wi-Fi to look for Macs on this network…"), function()
        self:search_network(_("Looking for Macs on this network..."), function(result)
            if #result.hubs == 0 then
                tell(Messages.find_none(result))
                return
            end
            self:pick_hub(_("Macs on this network"), result.hubs, function(hub)
                self:use_hub(hub.ip)
                if after then
                    after()
                end
            end)
        end)
    end)
end

-- What Type an address does: the address typed becomes the hub address in
-- use, and after() runs then.
function KoboDraw:hub_input_opts(after)
    return {
        help = _("IP address of the computer running the hub, for example 192.168.1.20. A name also works, but it is looked up once each time a note opens and the screen waits for that lookup; an IP address avoids it."),
        apply = function(value)
            self:use_hub(util.trim(value))
            after()
        end,
    }
end

-- Type an address of the Hub address menu, from elsewhere ("which Mac").
function KoboDraw:type_address(after)
    self:edit_setting(_("Type an address"), "hub_host", self:hub_input_opts(after))
end

-- Fills `items` with the hub address sub menu: a line to type an address,
-- one to find the Mac, one line per address used before and, when there
-- are others than the one in use, a line that removes those.
function KoboDraw:fill_hub_items(items)
    local settings = self.shared.settings
    for i = #items, 1, -1 do
        items[i] = nil
    end
    items[1] = self:input_item(_("Type an address"), "hub_host",
        self:hub_input_opts(function() self:fill_hub_items(items) end))
    items[2] = {
        text = _("Find the Mac on this network"),
        keep_menu_open = true,
        separator = true,
        callback = function(touchmenu)
            self:find_mac(function()
                self:fill_hub_items(items)
                if touchmenu then
                    touchmenu:updateItems()
                end
            end)
        end,
    }
    local others = false
    for __, host in ipairs(settings:hub_history()) do
        items[#items + 1] = {
            text = host,
            radio = true,
            checked_func = function() return settings:get("hub_host") == host end,
            callback = function() self:use_hub(host) end,
        }
        others = others or host ~= settings:get("hub_host")
    end
    if others then
        items[#items].separator = true
        items[#items + 1] = {
            text = _("Remove the other addresses"),
            keep_menu_open = true,
            callback = function(touchmenu)
                settings:forget_old_hubs()
                self:fill_hub_items(items)
                if touchmenu then
                    touchmenu:updateItems()
                end
            end,
        }
    end
    return items
end

-- The hub address entry, with the address in use on its line.
function KoboDraw:hub_address_item()
    local settings = self.shared.settings
    return {
        text_func = function()
            local host = settings:get("hub_host")
            if host == "" then host = _("not set") end
            return T("%1: %2", _("Hub address"), host)
        end,
        sub_item_table_func = function() return self:fill_hub_items({}) end,
    }
end

-- The hub port entry. A new port applies to the sync client at once.
function KoboDraw:hub_port_item()
    local settings = self.shared.settings
    return self:input_item(_("Hub port"), "hub_port", {
        apply = function(port)
            settings:set("hub_port", port)
            self.shared.sync:set_address(settings:get("hub_host"), port)
        end,
    })
end

-- The hub address and port from the settings as { host, port }, or nil
-- after telling the user to set an address first.
function KoboDraw:hub_target()
    local settings = self.shared.settings
    local host = settings:get("hub_host")
    if not host or host == "" then
        tell(_("Set the hub address first."))
        return nil
    end
    return { host = host, port = tonumber(settings:get("hub_port")) or Protocol.DEFAULT_PORT }
end

-- Connects once over TLS, checks that the certificate belongs to a paired
-- Mac, says hello with that Mac's token and waits for the hub's answer.
-- Not being paired at all and missing TLS support are reported before
-- Wi-Fi is turned on.
function KoboDraw:test_connection()
    local s = self.shared
    local target = self:hub_target()
    if not target then
        return
    end
    local missing = SyncClient.missing(s.macs, s.net)
    if missing then
        tell(Messages.block(missing))
        return
    end
    when_connected(_("Waiting for Wi-Fi to test the connection…"), function()
        local result = SyncClient.test_connection{
            net = s.net,
            host = target.host,
            port = target.port,
            macs = s.macs,
            timeout = 3,
        }
        if result.kind == "denied" then
            s.sync:pairings_changed()
        end
        tell(Messages.test_result(result, target))
    end)
end

-- Sync notes now, from the Draw menu and the notes list.
function KoboDraw:sync_now_runner()
    return SyncNow.new{
        shared = self.shared,
        use_hub = function(host) self:use_hub(host) end,
        find_mac = function(after) self:find_mac(after) end,
        type_address = function(after) self:type_address(after) end,
        prepare = function(budget) self:finish_pages(budget) end,
    }
end

-- Sends notes to a paired Mac without opening a note. opts as for
-- SyncNow:run; nil sends every note that is not the same on both sides.
function KoboDraw:sync_notes(opts)
    self:sync_now_runner():run(opts)
end

-- Sends saved reports and the tail of KOReader's crash.log to the Mac.
function KoboDraw:send_logs()
    self:sync_now_runner():send_logs()
end

-- Pairing.

-- Starts pairing: the tablet shows a code that the user types on the
-- Mac. With an address set it pairs with the hub there; with none, or
-- when the address does not answer, it asks the network for a hub with
-- pairing open.
function KoboDraw:pair_with_mac()
    local s = self.shared
    -- A second tap while pairing runs or looks for a Mac does nothing, so
    -- two code dialogs or two lists never stack.
    if s.pair_run or s.pair_search then
        return
    end
    if not s.net.ssl then
        tell(Messages.block("no_tls"))
        return
    end
    local host, port = s.settings:get("hub_host"), self:hub_port()
    when_connected(_("Waiting for Wi-Fi to pair with a Mac…"), function()
        if not host or host == "" then
            self:pair_by_search(_("Set the hub address first."))
            return
        end
        self:start_pairing({ host = host, port = port }, { fallback = true })
    end)
end

-- Asks the network for hubs with pairing open and pairs with the one that
-- answers, or lets the user pick when several do. `failure` says why the
-- address set could not be used; it is shown when none answers.
function KoboDraw:pair_by_search(failure)
    local s = self.shared
    s.pair_search = true
    local asked = self:search_network(_("Looking for a Mac with pairing open..."), function(result)
        s.pair_search = false
        local open = {}
        for __, hub in ipairs(result.hubs) do
            if hub.pairing then
                open[#open + 1] = hub
            end
        end
        local function pair(hub)
            self:start_pairing({ host = hub.ip, port = self:hub_port() }, { discovered = true })
        end
        if #open == 0 then
            tell(Messages.pair_none(failure, result))
        elseif #open == 1 then
            pair(open[1])
        else
            self:pick_hub(_("Pair with which Mac?"), open, pair)
        end
    end)
    if not asked then
        s.pair_search = false
    end
end

-- Opens the pairing connection and shows the code with a Cancel button.
-- The exchange runs from UIManager's main loop through the session's
-- waitEvent, so the screen stays usable. The stroke connection is held
-- closed until pairing ends. opts: fallback (when the address does not
-- answer, ask the network instead), discovered (the address came from the
-- network and becomes the hub address once paired).
function KoboDraw:start_pairing(target, opts)
    opts = opts or {}
    local s = self.shared
    if s.pair_run then
        return
    end
    local ip, err = Tls.resolve(s.net.socket, target.host)
    if not ip then
        local text = T(_("Could not find the hub at %1.\n%2"), target.host, tostring(err))
        if opts.fallback then
            self:pair_by_search(text)
            return
        end
        tell(text)
        return
    end
    local secret, rerr = Pairing.new_secret()
    if not secret then
        logger.warn("kobodraw: no random bytes for pairing:", rerr)
        tell(_("The tablet could not make a pairing code."))
        return
    end
    local run = { dialog_open = true, host = target.host, port = target.port, fallback = opts.fallback,
        discovered = opts.discovered }
    run.session = Pairing.Session.new{
        net = s.net,
        ip = ip,
        port = target.port,
        name = Protocol.DEVICE_NAME,
        now = now_s,
        hmac = Pairing.koreader_hmac(),
        secret = secret,
        on_done = function(result)
            UIManager:nextTick(function() self:finish_pairing(run, result) end)
        end,
    }
    run.dialog = ConfirmBox:new{
        text = T(_("Type this code on the Mac:\n\n%1\n\nThe Mac asks for it as soon as the request arrives. The code works only for this pairing."),
            Pairing.group(secret.code)),
        icon = "notice-info",
        no_ok_button = true,
        dismissable = false,
        cancel_text = _("Cancel"),
        cancel_callback = function()
            run.dialog_open = false
            run.session:cancel()
        end,
    }
    s.pair_run = run
    s.sync:hold()
    UIManager:show(run.dialog)
    UIManager:insertZMQ(run.session)
end

-- Ends a pairing: adds the Mac with its token, certificate and address to
-- the paired Macs on success, starts the stroke connection again and says
-- how it went.
function KoboDraw:finish_pairing(run, result)
    local s = self.shared
    UIManager:removeZMQ(run.session)
    if s.pair_run == run then
        s.pair_run = nil
    end
    if run.dialog_open then
        run.dialog_open = false
        UIManager:close(run.dialog)
    end
    if result.ok then
        local p = result.pairing
        s.macs:add({ fingerprint = p.fingerprint, token = p.token, hub = p.hub, host = run.host })
        s.sync:pairings_changed()
        if run.discovered then
            self:use_hub(run.host)
        end
    end
    s.sync:release()
    if result.reason == "cancelled" then
        return
    end
    if result.reason == "connect" and run.fallback then
        -- The address set does not answer: the Mac may be elsewhere now.
        logger.info("kobodraw: pairing: the hub address does not answer:", result.error)
        self:pair_by_search(Messages.pair_result(result))
        return
    end
    logger.info("kobodraw: pairing ended:", result.ok and "paired" or result.reason, result.error)
    tell(Messages.pair_result(result))
end

-- The paired Mac at the hub address in use: the one whose certificate
-- last answered there, or else the one paired there. nil when none.
function KoboDraw:mac_here()
    return self.shared.macs:at_host(self.shared.settings:get("hub_host"))
end

-- Forgets the Mac at the hub address in use, after a confirmation that
-- names it: deletes its token, certificate and name from the tablet. The
-- other paired Macs stay.
function KoboDraw:forget_mac(touchmenu)
    local s = self.shared
    local mac = self:mac_here()
    if not mac then
        tell(_("No paired Mac is known at this hub address."))
        return
    end
    UIManager:show(ConfirmBox:new{
        text = T(_("Forget %1, the Mac at %2?\nThe tablet stops syncing with it until you pair again. To remove the tablet on the Mac as well, forget it there too."),
            mac.hub or _("the Mac"), s.settings:get("hub_host")),
        ok_text = _("Forget"),
        ok_callback = function()
            s.macs:remove(mac.fingerprint)
            s.sync:pairings_changed()
            if touchmenu then
                touchmenu:updateItems()
            end
        end,
    })
end

-- Choices for the default colour, width and text size menus, as lists of
-- { value, label }.
local COLOR_NAMES = {
    ["#1e1e1e"] = _("Black"), ["#868e96"] = _("Gray"), ["#e03131"] = _("Red"),
    ["#1971c2"] = _("Blue"), ["#2f9e44"] = _("Green"),
}
local WIDTH_NAMES = { _("Thin"), _("Medium"), _("Thick") }

local function ink_choices()
    local colors, widths, sizes = {}, {}, {}
    for i, hex in ipairs(Ink.PALETTE) do
        colors[i] = { hex, COLOR_NAMES[hex] or hex }
    end
    for i, w in ipairs(Ink.WIDTHS) do
        widths[i] = { w, WIDTH_NAMES[i] or tostring(w) }
    end
    for i, size in ipairs(Ink.TEXT_SIZES) do
        sizes[i] = { size, tostring(size) }
    end
    return colors, widths, sizes
end

-- The Draw settings, the whole tree: Settings in the Draw menu lists these
-- groups, and each group opens its entries, built only when it opens
-- (KoboDraw:settings_menu). At most 10 entries a group, so each fits one
-- page (tests/smoke_menu.lua). The help names the groups (help.lua).
local SETTINGS = {
    {
        _("Pen and tools"),
        function(self)
            local colors, widths, sizes = ink_choices()
            return {
                self:input_item(_("Pen width multiplier"), "pen_multiplier", {
                    help = _("Device pixels per unit of stroke width at zoom 1 for pen strokes. 4.25 matches Excalidraw on the computer."),
                }),
                self:input_item(_("Shape width multiplier"), "width_multiplier", {
                    help = _("Device pixels per unit of stroke width at zoom 1 for shapes, lines and arrows. Arrowheads grow by the same factor. 3 by default."),
                }),
                self:input_item(_("Eraser radius"), "eraser_radius"),
                self:choice_item(_("Default color"), "color", colors),
                self:choice_item(_("Default width"), "width", widths),
                self:choice_item(_("Text size"), "text_size", sizes),
                self:toggle_item(_("Snap shapes when the pen rests"), "snap_shapes"),
                self:choice_item(_("Pen key that pans"), "pan_button", {
                    { "btn331", _("Key 331 (BTN_STYLUS)") },
                    { "btn332", _("Key 332 (BTN_STYLUS2)") },
                }),
                self:toggle_item(_("Parentheses make a highlight"), "paren_highlights", {
                    help = _("On the page of a book, in the reader or in the note beside it, write ( before the first word and ) after the last one: the words between them become a KOReader highlight and the two marks go. Off, they stay ink."),
                }),
                self:toggle_item(_("Pen reports no pressure"), "pen_no_pressure"),
            }
        end,
    },
    {
        _("Notes and books"),
        function(self)
            return {
                self:choice_item(_("Page pattern of new notes"), "paper", {
                    { "none", _("None") },
                    { "lined", _("Lined") },
                    { "grid", _("Grid") },
                    { "dotted", _("Dots") },
                    { "mm", _("Millimetre paper") },
                }),
                self:toggle_item(_("Open notes with the toolbar shown"), "show_toolbar"),
                self:toggle_item(_("Bars on the right (left hand)"), "bars_right", {
                    help = _("The toolbar opens from the top right corner instead of the top left one, so a left hand that holds the pen does not cover it. With a note open it moves at once."),
                }),
                self:toggle_item(_("Pen writes on the page"), "pen_on_page", {
                    changed = function() self:pen_settings_changed() end,
                    help = _("Test version. While reading, the pen writes straight on the page, into the note of that page; the eraser end erases what it touches. A finger still turns pages and opens menus. While it is on, the pen does not select text or follow links, and a pen swipe opens the canvas only with the pen key held. Off, the pen does what Pen swipe opens the canvas says."),
                }),
                self:toggle_item(_("Pen swipe opens the canvas"), "pen_swipe", {
                    changed = function() self:pen_settings_changed() end,
                    help = _("A sideways swipe with the pen over a book page opens Draw on this page: a swipe to the left drags the page left, with the space to write on the right, a swipe to the right the other way. Off, the pen in the book does what it does in KOReader."),
                }),
                self:choice_item(_("Notes beside a page"), "page_notes", {
                    { "page", _("One page at a time") },
                    { "column", _("All pages on one canvas") },
                }),
                self:choice_item(_("Sharp book text when zoomed"), "page_text", {
                    { "zoom", _("After every zoom") },
                    { "clean", _("When you tap Clean") },
                    { "off", _("Never (jagged)") },
                }),
                self:toggle_item(_("Draw buttons on pictures in books"), "picture_hold", {
                    help = _("A long press on a picture in a book shows it full screen with Draw on it, Draw under it and Open drawing above KOReader's own buttons. Off, a long press does what KOReader does."),
                }),
                self:input_item(_("Export folder"), "export_dir", {
                    help = _("Leave empty to use the home folder."),
                }),
            }
        end,
    },
    {
        _("Screen"),
        function(self)
            return {
                self:choice_item(_("Live ink refresh"), "refresh_mode", {
                    { "a2_pen", _("A2 pen mode (fastest)") },
                    { "a2", _("A2") },
                    { "du", _("DU") },
                    { "ui", _("UI (slower, some colour)") },
                }),
                self:input_item(_("Refresh every N samples"), "refresh_every"),
                self:input_item(_("Refresh interval (ms, 0 = off)"), "refresh_interval_ms"),
                self:input_item(_("Clean refresh delay (ms)"), "cleanup_delay_ms"),
                self:choice_item(_("Clean refresh of black ink"), "cleanup_mode", {
                    { "full", _("Full (sharpest, ink blinks)") },
                    { "gentle", _("Gentle (no blink)") },
                    { "off", _("Off") },
                }),
                self:toggle_item(_("Live ink in pure black"), "live_black"),
                self:toggle_item(_("Dither live refresh"), "live_dither"),
                self:choice_item(_("Refresh after pan or zoom"), "gesture_end_refresh", {
                    { "full", _("Full (flash, no ghosts)") },
                    { "partial", _("Partial (no flash)") },
                }),
                self:choice_item(_("Refresh while dragging the page"), "drag_refresh", {
                    { "a2_fast", _("A2, fastest (default)") },
                    { "fast", _("Fast (DU)") },
                    { "du", _("DU through KOReader") },
                    { "off", _("Off (page jumps when you let go)") },
                }),
            }
        end,
    },
    {
        _("Mac"),
        function(self)
            return {
                self:hub_address_item(),
                self:hub_port_item(),
                {
                    text = _("Pair with Mac"),
                    keep_menu_open = true,
                    callback = function() self:pair_with_mac() end,
                },
                {
                    text = _("Forget this Mac"),
                    keep_menu_open = true,
                    enabled_func = function() return self:mac_here() ~= nil end,
                    callback = function(touchmenu) self:forget_mac(touchmenu) end,
                },
                {
                    text = _("Test connection"),
                    keep_menu_open = true,
                    callback = function() self:test_connection() end,
                    separator = true,
                },
                self:toggle_item(_("Send notes before sleep"), "send_before_sleep", {
                    help = _("When the Kobo goes to sleep with Wi-Fi on, the notes the Mac does not have yet go there first, as with Sync notes now. Wi-Fi is never turned on for it, and nothing is asked. When the Mac does not answer, the Kobo sleeps about 2 seconds later and the notes wait."),
                }),
                self:toggle_item(_("Send pen hover to the Mac"), "hover_cursor"),
            }
        end,
    },
    {
        _("Email"),
        function(self) return self:email_menu() end,
    },
    {
        _("Problems and tests"),
        function(self)
            return {
                self:toggle_item(_("Screen updates through KOReader (slower)"), "koreader_updates", {
                    help = _("Sends every screen update through KOReader instead of straight to the display driver. Slower; turn it on only if the screen does not show what you did, and tell the developer. With a note open it takes effect there at once."),
                }),
                self:toggle_item(_("Safe painting (slower)"), "safe_painting", {
                    changed = apply_painting,
                    help = _("Paints strokes only through KOReader's own drawing calls instead of writing into screen memory, and shows pictures as outlines while you pinch. Slower; turn it on only if drawing crashes KOReader or paints wrong pixels."),
                }),
                self:toggle_item(_("Boost CPU while drawing"), "cpu_boost"),
                self:input_item(_("Display power down delay (ms, 0 = off)"), "display_pwrdown_delay", {
                    help = _("How long the display chip stays powered after an update while a note is open. Higher values make the first stroke after a pause appear sooner."),
                }),
                self:toggle_item(_("Show pen diagnostics"), "pen_diagnostics"),
                self:toggle_item(_("Debug logging"), "debug_log", { separator = true }),
                {
                    text = _("Speed test"),
                    callback = function() self:speed_test() end,
                },
                {
                    text = _("Picture speed test"),
                    callback = function() self:picture_test() end,
                },
                {
                    text = _("Send logs to the Mac"),
                    callback = function() self:send_logs() end,
                },
            }
        end,
    },
}

-- The Settings sub menu: one entry per group of SETTINGS, each building
-- its entries when it opens.
function KoboDraw:settings_menu()
    local groups = {}
    for i, group in ipairs(SETTINGS) do
        groups[i] = {
            text = group[1],
            sub_item_table_func = function() return self:safe_menu(group[2]) end,
        }
    end
    return groups
end

return KoboDraw
