--[[
Changes from the hub to the notes of a book in the real KOReader reader:
run by tests/real/run.sh like book.lua (drive.lua has the input and the
helpers), on Alice.pdf and on the EPUB make_epub.lua writes, in a KOReader
home of its own. Screenshots go to $KOBODRAW_REAL_OUT, named
s-<book>-*.

The lines go through the plugin's real sync client (SyncClient:_apply_line,
the path every line from the hub takes, and _store_changes, which writes
the changes kept for notes that are not open), without a hub: with the
reader alone (the note's file takes the change and the reader's page shows
it at its next paint, the book not opened again), with the book canvas
open (a passive page shows it, the active page too), and on the sheet.
Last, the event KoboDrawSendNotes, broadcast as another plugin does, gets
one answer in the reader and in the file manager and shows nothing, and
KOReader sleeps with Send notes before sleep on, with its own sockets and
LuaSec against an address that takes the connection and then says nothing.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local T = D.T
local Screen = Device.screen
local shot, wait = D.shot, D.wait

local function main(ui)
    local plugin = ui.kobodraw
    local tag = ui.rolling ~= nil and "epub" or "pdf"
    local Canvas = require("kobodraw.canvas_widget")
    local Column = require("kobodraw.page_column")
    local Ink = require("kobodraw.ink")
    local PageBackdrop = require("kobodraw.page_backdrop")
    local PageOverlay = require("kobodraw.page_overlay")
    local X = require("kobodraw.excalidraw")
    local codec = require("kobodraw.jsoncodec")
    local store, settings, sync = plugin.shared.store, plugin.shared.settings, plugin.shared.sync
    settings:set("page_notes", "column")
    local book = plugin:open_book()

    local function go(n)
        ui:handleEvent(Event:new("GotoPage", n))
        wait(0.8)
    end

    local function open_at(n)
        go(n)
        plugin:onKoboDrawPageNotes()
        wait(2)
        return Canvas.current()
    end

    local function close(c)
        c:onClose()
        wait(1.2)
    end

    -- A zigzag of 20 points from (x, y), in note units.
    local function zigzag(id, x, y, updated)
        local xs, ys, ps = {}, {}, {}
        for i = 1, 20 do
            xs[i], ys[i], ps[i] = x + i * 8, y + (i % 2) * 30, 0.5
        end
        return X.freedraw(id, "#1e1e1e", 3, xs, ys, ps, 1, updated)
    end

    local function hub(msg)
        sync:_apply_line(codec.encode(msg))
        sync:_store_changes()
    end

    -- The note of page n, made as the pen makes it: one stroke, saved
    -- when the canvas closes.
    local function page_note(n)
        local c = open_at(n)
        c.note:apply(Ink.change({}, { zigzag("own" .. n, 40, 40, 5) }))
        c.autosaver:mark_dirty()
        local id = c.note.id
        close(c)
        T.truthy(store:load(id), "page " .. n .. " has its note")
        return id
    end

    -- Pixels that changed between two screen copies inside a rect.
    local function changed(a, b, x, y, w, h)
        x, y = math.max(0, math.floor(x)), math.max(0, math.floor(y))
        w = math.min(Screen:getWidth() - x, math.ceil(w))
        h = math.min(Screen:getHeight() - y, math.ceil(h))
        if w <= 0 or h <= 0 then
            return 0
        end
        return D.differ(a, x, y, b, x, y, w, h) * w * h
    end

    local p2, p3

    T.case(tag .. ": the reader alone: the change goes into the note's file, the page shows it at its next paint", function()
        p2, p3 = page_note(2), page_note(3)
        go(2)
        local before = D.grab()
        local pg = store:load(p2).page
        local el = zigzag("mac2", pg.w * 0.3, pg.h * 0.4, 50)
        hub({ t = "update", note = p2, el = el })
        T.truthy(store:load(p2).by_id.mac2, "written into the file")
        T.truthy(store:load(p2).by_id.own2, "with the tablet's ink")
        UIManager:setDirty(ui, "full")
        local after = D.grab()
        shot("s-" .. tag .. "-reader-after")
        local note = store:load(p2)
        local place
        for _, pl in ipairs(PageOverlay.places(ui.view, 0, 0)) do
            if pl.page == 2 then place = pl end
        end
        T.truthy(place, "page 2 shows")
        local view = PageOverlay.layout(place, PageBackdrop.size(ui.document, 2).w, note.page)
        local b = note:bbox(note.by_id.mac2)
        local x1, y1 = view:to_screen(b[1], b[2])
        local x2, y2 = view:to_screen(b[3], b[4])
        local n = changed(before, after, x1, y1, x2 - x1, y2 - y1)
        D.note("pixels changed where the Mac's stroke lies:", n, "at", x1, y1, x2, y2)
        T.truthy(n > 30, "the Mac's stroke shows on the page")
        local all = changed(before, after, 0, 0, Screen:getWidth(), Screen:getHeight())
        local near = changed(before, after, x1 - 20, y1 - 20, x2 - x1 + 40, y2 - y1 + 40)
        D.note("pixels changed on the whole screen:", all)
        T.eq(all, near, "nothing else on the screen changed")
        before:free()
        after:free()
    end)

    T.case(tag .. ": the book canvas: a passive page and the active page show the change, saved", function()
        local c = open_at(2)
        T.eq(c.note.id, p2)
        hub({ t = "update", note = p2, el = zigzag("mac2b", 200, 320, 60) })
        T.truthy(c.note.by_id.mac2b, "the active page takes it")
        -- A finger drag brings the top of page 3 on screen.
        D.contact(D.TOOL_FINGER, 0, 600, 1500, 600, 500, 12)
        wait(2)
        local e3 = c.column.held[3]
        T.truthy(e3 and e3.note, "page 3 held with its note")
        T.eq(c.note.id, p2, "page 2 still the active note")
        local v = Column.note_view(c:column_view(), c:entry_origin(e3), e3.k)
        -- A place on the part of page 3 on screen.
        local rx, ry, rw = c.column.layout:screen_rect(3, c:column_view())
        local left = math.max(rx, 0)
        local x, y = v:to_canvas(left + (rx + rw - left) / 3, math.max(ry, 0) + 120)
        local x1, y1 = v:to_screen(x, y)
        local x2, y2 = v:to_screen(x + 160, y + 30)
        local before = D.grab()
        hub({ t = "update", note = p3, el = zigzag("mac3", x, y, 60) })
        T.truthy(e3.note.by_id.mac3, "the passive page takes it")
        wait(0.5)
        local after = D.grab()
        shot("s-" .. tag .. "-passive")
        local n = changed(before, after, x1 - 10, y1 - 10, x2 - x1 + 20, y2 - y1 + 20)
        local all = changed(before, after, 0, 0, Screen:getWidth(), Screen:getHeight())
        D.note("page 3's stroke at", x1, y1, x2, y2, "pixels changed there:", n, "on the whole screen:", all)
        T.truthy(n > 30, "drawn on page 3")
        T.eq(all, n, "nothing else on the screen changed")
        before:free()
        after:free()
        close(c)
        T.truthy(store:load(p2).by_id.mac2b, "page 2 saved")
        T.truthy(store:load(p3).by_id.mac3, "page 3 saved")
    end)

    T.case(tag .. ": the sheet: the change shows on the book's own note", function()
        -- A sheet with ink (a new empty one has no connection, as a new
        -- page: smoke_book_sync.lua).
        local id = assert(plugin:book_note_id(book))
        local own = store:load(id)
        own:apply(Ink.change({}, { zigzag("ownsheet", 40, -300, 5) }))
        assert(store:save(own))
        plugin:onKoboDrawBookNote()
        wait(2)
        local c = Canvas.current()
        T.eq(c.note.id, id)
        hub({ t = "update", note = id, el = zigzag("macsheet", 300, -300, 60) })
        T.truthy(c.note.by_id.macsheet)
        shot("s-" .. tag .. "-sheet")
        close(c)
        local back = store:load(id)
        T.truthy(back.by_id.macsheet and back.by_id.ownsheet, "both saved")
    end)

    T.case(tag .. ": KoboDrawSendNotes gets one answer in the reader and in the file manager", function()
        local FileManager = require("apps/filemanager/filemanager")
        local ReaderUI = require("apps/reader/readerui")
        local function ask()
            local answers, shown = {}, #UIManager._window_stack
            UIManager:broadcastEvent(Event:new("KoboDrawSendNotes", function(r) answers[#answers + 1] = r end))
            T.same(answers, { { ok = false, reason = "not_paired", sent = 0 } })
            T.eq(#UIManager._window_stack, shown, "nothing shown")
        end
        ask()
        ui:onClose()
        -- A folder without books: the cover browser would read their covers
        -- in the background, past the end of this run.
        FileManager:showFiles(store.dir)
        wait(1)
        T.truthy(FileManager.instance and not ReaderUI.instance, "the file manager shows")
        ask()
    end)

    T.case(tag .. ": Send notes before sleep: a Mac that does not answer holds up the sleep for about 2 seconds", function()
        local socket = require("socket")
        local silent = assert(socket.bind("127.0.0.1", 0))
        local shared, port = plugin.shared, settings:get("hub_port")
        local sleeps, sleep = 0, Device.simulateSuspend
        Device.simulateSuspend = function(self)
            sleeps = sleeps + 1
            sleep(self)
        end
        local function suspend()
            local from = socket.gettime()
            sleeps = 0
            UIManager.event_handlers.Suspend()
            local took = socket.gettime() - from
            wait(1)
            T.eq(sleeps, 1, "sleeps once")
            UIManager.event_handlers.Resume()
            wait(0.5)
            return took
        end
        shared.macs:add({ fingerprint = string.rep("ab", 32), token = "t", hub = "Silent", host = "127.0.0.1" })
        settings:set("hub_port", (select(2, silent:getsockname())))
        plugin:use_hub("127.0.0.1")
        local off = suspend()
        settings:set("send_before_sleep", true)
        local on = suspend()
        D.note("seconds before the sleep, off and on:", off, on)
        T.truthy(on > 1.5 and on < 4, "one step of 2 seconds: " .. on)
        T.truthy(off < 1.5, "off, nothing is tried: " .. off)
        settings:set("send_before_sleep", false)
        settings:set("hub_port", port)
        plugin:use_hub("")
        shared.macs:remove(string.rep("ab", 32))
        Device.simulateSuspend = sleep
        silent:close()
    end)

    T.case(tag .. ": nothing was logged as an error by the plugin", function()
        T.eq(#D.plugin_errors(), 0, table.concat(D.plugin_errors(), "\n"))
    end)
end

D.run("book_sync.lua", 1, main)
