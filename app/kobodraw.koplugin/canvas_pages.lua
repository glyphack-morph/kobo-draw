--[[
Canvas methods for a page canvas: a page note opened beside its page in
the reader (page_notes.lua). The canvas then has `pages`, which gives the
note and the document page of any page of the book, and KOReader's page
keys turn the canvas to the next or previous page.

A turn stays in the open canvas: it saves the note of the page it leaves,
then shows the note of the new page (stored, or a new one that is not on
disk until it gets ink) at the same view, with its own document page under
it, in one render and one clean refresh of the whole screen. The reader
under the canvas does nothing meanwhile; it goes to the last page shown
when the canvas closes. A note that fails to save keeps the canvas on its
page (the owner is told), and a page whose note cannot be read is not
shown (the owner is told why).

The hub hears of a page note only once it is on disk or has ink: while
the canvas shows a new, empty one the sync client is not attached
(sync_page_note), as if no note were open.

With the "All pages on one canvas" setting the page canvas shows every
page in one column instead (canvas_column.lua): the page keys then move
the view by one page.

install(Canvas) adds the methods below to the canvas widget class.
]]

local UIManager = require("ui/uimanager")

local Paper = require("kobodraw.paper")

local CanvasPages = {}

function CanvasPages.install(Canvas)
    -- Sets up a page canvas, once its input is: the sync client is kept
    -- aside while the note is new and empty. The page keys are the
    -- canvas's own (Canvas:page_key), which asks book_page_key here.
    function Canvas:setup_pages()
        if not self.pages then
            return
        end
        self.page_sync = self.sync
        if self.store:unwritten(self.note) then
            self.sync = nil
            self.state.sync = nil
        end
        if self.settings:get("page_notes") == "column" then
            self:setup_column()
        end
        self:show_highlights()
    end

    -- Attaches the sync client when the note shown is on disk or has ink,
    -- and detaches it when the note is new and empty; with the client
    -- attached already, the hub is told the canvas shows this note now.
    function Canvas:sync_page_note()
        local sync = self.page_sync
        if not sync then
            return
        end
        local told = not self.store:unwritten(self.note)
        if told and self.sync then
            sync:note_opened(self.note)
            sync:send_view(self.note, true)
        elseif told then
            self.sync = sync
            self:attach_sync(true)
        elseif self.sync then
            self:detach_sync()
            self.sync = nil
            self.state.sync = nil
        end
    end

    -- The page keys in a page canvas (Canvas:page_key): one page of the
    -- book forward or back. A held key moves one page: KOReader repeats a
    -- held page key every 80 ms, and a turn takes longer than that, so the
    -- repeats would pile up and go on turning after the key is let go
    -- (Canvas:onKeyRepeat drops them).
    function Canvas:book_page_key(step)
        if self.column then
            self:scroll_page(step)
        else
            self:turn_page(step)
        end
    end

    -- Shows page n + step. Nothing happens past the first or the last page,
    -- when the note of this page cannot be saved, or when the note of the
    -- next one cannot be read.
    function Canvas:turn_page(step)
        local pages = self.pages
        local old = self.note.page.n
        local n = old + step
        if not (pages and self.active) or n < 1 or (pages.of and n > pages.of) then
            return
        end
        -- Whatever is under way ends in this note: the stroke, write in
        -- box mode, a drag or zoom (its frames are dropped, the new page is
        -- drawn once below), the selection.
        self:lift_pen()
        self:leave_write_mode(false)
        self:end_hover()
        local g = self.gesture
        g.pan_start, g.zoom_start = nil, nil
        UIManager:unschedule(self.zoom_end_fn)
        self:stop_gesture()
        self.selection = nil
        self.renderer:hide(nil)
        self.taps:reset()
        if not self:save_now() then
            return
        end
        local note = pages:note(n, true)
        if not note then
            return
        end
        UIManager:unschedule(self.hold_fn)
        UIManager:unschedule(self.snap_fn)
        UIManager:unschedule(self.clip_timeout_fn)
        self.clip_request = nil
        self:free_pictures()
        if self.backdrop then
            self.backdrop:free()
        end
        note.view:set(self.view)
        note.measure_text = function(el) return self.renderer:measure_text(el) end
        self.note = note
        self.view = note.view
        self.autosaver = self:new_autosaver()
        self.renderer.paper = Paper.new(self.renderer, Paper.of(note))
        self.backdrop = pages:backdrop(note)
        self.renderer.backdrop = self.backdrop
        self:setup_pictures()
        pages:left(old)
        -- The highlights first: the hub is sent the note as it shows.
        self:show_highlights()
        self:sync_page_note()
        self:full_repaint("partial")
    end

    -- The note of page n this canvas holds in memory, or nil.
    function Canvas:held_page_note(n)
        if self.column then
            local e = self.column.held[n]
            return e and e.note
        end
        return self.note.page.n == n and self.note or nil
    end

    -- The notes are sent with the canvas open (KoboDraw:finish_pages):
    -- saves every note it holds and gives the pages its ink reaches their
    -- notes, as closing does; what shows and the undo history stay. Returns
    -- false when a note could not be saved (the owner is told).
    function Canvas:finish_notes()
        if not self:save_now() then
            return false
        end
        if self.column then
            self:note_reaches()
            self.pages:mark_reached()
        end
        return true
    end

    -- The canvas closes: the reader goes to the page shown.
    function Canvas:close_pages()
        if self.column then
            self:close_column()
        else
            self.pages:closed(self:shown_page())
        end
    end

    -- The page a page canvas shows, the one in the middle of a column; 0 for
    -- the free sheet and for a drawing of it on its card screen, whose view
    -- says nothing about the pages.
    function Canvas:shown_page()
        if self.card then
            return 0
        end
        return self.column and self:middle_page() or self.note.page.n
    end

    require("kobodraw.canvas_column").install(Canvas)
end

return CanvasPages
