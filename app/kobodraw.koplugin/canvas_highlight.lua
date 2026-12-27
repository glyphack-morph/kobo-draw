--[[
Canvas methods for the highlights of a book page (highlights.lua says what
the copy in the note is and how both stay in step): the Highlighter tool,
showing KOReader's highlights of the page, giving the owner's changes to
KOReader, and the highlight entries of the selection's menu.

The page is live (can_highlight) in a page canvas (`pages`) of a reader
that keeps highlights. Not on the card screen, nor on the free sheet of a
book canvas (the highlighter makes nothing there), nor in an ordinary note,
nor in a note of another layout opened on the picture of its page (no
`pages`): that one shows the copy it holds as it was, with no Highlighter
and no Remove highlight.

While the pen moves the tool draws the lasso's thin line, only into the
framebuffer (canvas_tools.lua), and nothing else. When it lifts, the line
is wiped and the words under the stroke are looked up once
(Highlights.find) on the page of the note the stroke started on (in the
column of pages the pen's page became the active one at pen down). A
stroke over no text makes nothing and says so; one over words that
already have a highlight makes no second one. Otherwise KOReader saves the
highlight and the note gets its rectangles as one change under all the
ink (Highlights.place). From then on it is a highlight like any other.

Parentheses written with the pen around words of a live page make the same
highlight, as they do on the page in the reader (Highlights.parentheses
decides, for both; the setting paren_highlights). The highlight coming and
the two strokes going is one undo step, after the one of the stroke.

A tap with Select on a highlight selects its whole group, locked, as any
locked element (Tools:picture_at). Its menu has Remove highlight (live
pages only) and Show the text, and no Unlock. The erasers, a resting pen
and Clear pass over it.

install(Canvas) adds the methods below to the canvas widget class.
]]

local InfoMessage = require("ui/widget/infomessage")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")

local Geometry = require("kobodraw.geometry")
local Highlights = require("kobodraw.highlights")
local Ink = require("kobodraw.ink")
local Messages = require("kobodraw.messages")

local CanvasHighlight = {}

local function tell(text)
    UIManager:show(InfoMessage:new{ text = text, timeout = 3 })
end

function CanvasHighlight.install(Canvas)
    -- True when the page is live: beside a page of the reader's book as
    -- the reader lays it out now, in a reader that keeps highlights.
    function Canvas:book_live()
        return self.pages ~= nil and Highlights.supported(self.pages.ui)
    end

    -- True when the highlighter works on the open note: the note of a live
    -- page, not the free sheet of a book canvas nor the card screen.
    function Canvas:can_highlight()
        return self.note.page ~= nil and not self.card and self:book_live()
    end

    -- A page shows in the canvas (it opens, a page turn, a page of the
    -- column comes into view): the copy of `note` (the open one by
    -- default) becomes KOReader's highlights of its page (`wanted`, from
    -- Highlights.on_page when nil). Not an undo step, and the note is
    -- not marked changed: a page only looked at writes no file. No line
    -- tells the hub, so it gets a note it may hold whole. Returns the
    -- canvas box that changed, or nil.
    function Canvas:show_highlights(note, wanted)
        note = note or self.note
        if not (note and note.page and self:book_live()) then
            return nil
        end
        local ui = self.pages.ui
        local t0 = time.now()
        wanted = wanted or Highlights.on_page(ui, note.page)
        if not wanted then
            return nil
        end
        local removed, added = Highlights.update(note, wanted, note:now_ms())
        if not (removed[1] or added[1]) then
            return nil
        end
        if self.sync and not self.store:unwritten(note) then
            self.sync:send_saved(note.id)
        end
        local box = Highlights.box(note, removed)
        if self.debug_log then
            logger.info("kobodraw: highlights of page", note.page.n, "shown in", time.to_ms(time.since(t0)), "ms")
        end
        return Geometry.box_union(box, Highlights.box(note, added))
    end

    -- The owner changed the open note (effects of one action: the tool,
    -- Remove highlight, undo, redo): a highlight whose last rectangle
    -- went is deleted in KOReader, one whose rectangles came back is given
    -- back to it whole. The only place a KOReader highlight is deleted.
    function Canvas:highlight_effects(effects)
        if not self:can_highlight() then
            return
        end
        local gone, came = {}, {}
        for _, effect in ipairs(effects) do
            for _, el in ipairs(effect.removed) do
                local d = Highlights.data(el)
                if d then
                    gone[Highlights.id(d)] = d
                end
            end
            for _, el in ipairs(effect.added) do
                local d = Highlights.data(el)
                if d then
                    came[Highlights.id(d)] = d
                end
            end
        end
        if not (next(gone) or next(came)) then
            return
        end
        local ui = self.pages.ui
        local groups = Highlights.groups(self.note)
        local function sorted(t)
            local ids = {}
            for id in pairs(t) do
                ids[#ids + 1] = id
            end
            table.sort(ids)
            return ids
        end
        for _, id in ipairs(sorted(gone)) do
            if not groups[id] then
                Highlights.remove(ui, gone[id])
            end
        end
        for _, id in ipairs(sorted(came)) do
            if groups[id] then
                Highlights.restore(ui, came[id])
            end
        end
    end

    -- The pen lifted in highlight mode: the line goes, the words under it
    -- become a highlight in KOReader and in the note.
    function Canvas:highlight_end()
        self:flush_refresh(time.to_s(time.now()))
        local l = self:lasso_cancel()
        if not (l and self:can_highlight()) then
            return
        end
        local t0 = time.now()
        local ui, note = self.pages.ui, self.note
        local found = Highlights.find(ui, note.page, l.xs, l.ys, l.n)
        if not (found and found.boxes[1]) then
            tell(Messages.no_text_to_highlight())
            return
        end
        if Highlights.taken(ui, found.pos0, found.pos1) then
            return
        end
        local item = Highlights.save(ui, found, Highlights.color_name(self.state.color))
        if not item then
            return
        end
        self:show_new_highlight(item, found, {})
        if self.debug_log then
            logger.info("kobodraw: highlight made in", time.to_ms(time.since(t0)), "ms:", #found.boxes, "lines")
        end
    end

    -- Puts the rectangles of a highlight KOReader just saved (`item`, over
    -- the words `found`) into the note and takes the strokes `marks` out, as
    -- one undo step.
    function Canvas:show_new_highlight(item, found, marks)
        local note = self.note
        local els = Highlights.rectangles(note, Highlights.shapes(found.boxes, item.drawer), Highlights.data_of(item),
            Highlights.fill(self.pages.ui, item), note:now_ms())
        local box = Geometry.box_union(Highlights.box(note, marks), Highlights.box(note, els))
        self:sync_effects({ note:apply(Ink.change(marks, els, false, Highlights.place(note))) })
        self:after_change()
        self:show_box(box)
    end

    -- The pen stroke `el` is in the note: when it closes a pair of
    -- parentheses around words of the page, those are a highlight now. In
    -- write in box mode it is writing.
    function Canvas:highlight_parentheses(el)
        if self.writing or not (self.settings:get("paren_highlights") and self:can_highlight()) then
            return
        end
        local item, found, marks = Highlights.parentheses(self.pages.ui, self.note, el)
        if item then
            self:show_new_highlight(item, found, marks)
        end
    end

    -- The highlight data of the selection, or nil when it holds none.
    function Canvas:selected_highlight()
        local sel = self.selection
        for _, el in ipairs(sel and sel:elements() or {}) do
            local d = Highlights.data(el)
            if d then
                return d
            end
        end
        return nil
    end

    -- Remove highlight in the selection's menu: the selected highlight
    -- rectangles leave the note in one undo step, and KOReader's
    -- highlight with them (highlight_effects).
    function Canvas:remove_highlight()
        local doomed = {}
        for _, el in ipairs(self.selection and self.selection:elements() or {}) do
            if Highlights.is(el) then
                doomed[#doomed + 1] = el
            end
        end
        self:remove_selected(doomed)
    end

    -- Show the text in the selection's menu: the highlighted text, and the
    -- note written on it in KOReader when there is one.
    function Canvas:show_highlight_text()
        local d = self:selected_highlight()
        if not d then
            return
        end
        local text = tostring(d.text or "")
        if type(d.note) == "string" and d.note:find("%S") then
            text = text .. "\n\n" .. _("Note:") .. "\n" .. d.note
        end
        self:open_koreader_ui(function()
            UIManager:show(TextViewer:new{ title = _("Highlighted text"), text = text })
        end)
    end
end

return CanvasHighlight
