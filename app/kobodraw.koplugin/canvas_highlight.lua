--[[
Canvas methods of the Highlighter tool (highlights.lua says what a
highlight is): the tool, keeping the note's highlights and KOReader's in
step, and the highlight entries of the selection's menu.

The tool is on the top bar only in a canvas beside a page the reader can
show (can_highlight): a page canvas (`pages`) of a reader that keeps
highlights. Not on the card screen, in an ordinary note, nor in a note of
another layout opened on the picture of its page, which has no `pages`.

While the pen moves it draws the lasso's thin line, only into the
framebuffer (canvas_tools.lua), and nothing else. When it lifts, the line
is wiped and the words under the stroke are looked up once
(Highlights.find) on the page of the note the stroke started on (in the
column of pages the pen's page became the active one at pen down). A
stroke over no text makes nothing and says so; one over words that
already have this exact highlight (the note's or a hand-made one) makes no
second one. Otherwise KOReader saves the highlight first and the note gets
its rectangles as one change under all the ink (Highlights.place), so undo
takes both away and redo brings both back (keep_highlights).

A tap with Select on a highlight selects its whole group, locked, as any
locked element (Tools:picture_at). Its menu has Remove highlight, which
removes the group (one undo step; keep_highlights removes the KOReader
highlight), and Show the text, and no Unlock. The erasers and a resting
pen pass over it, as over every locked element.

install(Canvas) adds the methods below to the canvas widget class.
]]

local InfoMessage = require("ui/widget/infomessage")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")

local Highlights = require("kobodraw.highlights")
local Ink = require("kobodraw.ink")
local Messages = require("kobodraw.messages")

local CanvasHighlight = {}

local function tell(text)
    UIManager:show(InfoMessage:new{ text = text, timeout = 3 })
end

function CanvasHighlight.install(Canvas)
    -- True when the Highlighter tool shows: beside a page of the reader's
    -- book as the reader lays it out now, in a reader that keeps
    -- highlights.
    function Canvas:can_highlight()
        return self.pages ~= nil and not self.card and Highlights.supported(self.pages.ui)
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
        local key = Highlights.key(found.pos0, found.pos1)
        if Highlights.groups(note)[key] or Highlights.taken(ui, key) then
            return
        end
        found.color = Highlights.color_name(self.state.color)
        local item = Highlights.save(ui, found, note.id)
        if not item then
            return
        end
        local els = Highlights.rectangles(note, found.boxes, Highlights.data_of(item), note:now_ms())
        self:sync_effects({ note:apply(Ink.change({}, els, false, Highlights.place(note))) })
        self:after_change()
        self:show_box(Highlights.box(note, els))
        if self.debug_log then
            logger.info("kobodraw: highlight made in", time.to_ms(time.since(t0)), "ms:", #els, "lines")
        end
    end

    -- Keeps KOReader's highlights in step with the note's groups while
    -- the note is the truth (Highlights.plan): after every change to it.
    -- `note` is the open one by default; a note of the column that was
    -- never the active one is left alone (it has no known keys yet).
    function Canvas:keep_highlights(note)
        note = note or self.note
        local known = note.highlight_keys
        local items = known and self.pages and Highlights.items(self.pages.ui, note.id)
        if not items then
            return
        end
        local plan = Highlights.plan(Highlights.groups(note), items, known)
        for _, item in ipairs(plan.delete) do
            Highlights.remove(self.pages.ui, item)
        end
        for _, data in ipairs(plan.create) do
            Highlights.save(self.pages.ui, data, note.id)
        end
        note.highlight_keys = plan.known
    end

    -- A page note became the open one (the canvas opened, a page turn, a
    -- page of the column became the active one): KOReader is the truth,
    -- so the groups whose highlight was deleted in the reader leave the
    -- note, as one change. Returns the canvas box they covered, or nil.
    function Canvas:highlights_opened()
        local note = self.note
        if note.highlight_keys or not self:can_highlight() then
            return nil
        end
        local items = Highlights.items(self.pages.ui, note.id)
        local gone = Highlights.missing(Highlights.groups(note), items)
        local box
        if gone[1] then
            box = Highlights.box(note, gone)
            self:sync_effects({ note:apply(Ink.change(gone, {})) })
            note:touch(os.time())
            self.autosaver:mark_dirty()
        end
        note.highlight_keys = {}
        for k in pairs(Highlights.groups(note)) do
            note.highlight_keys[k] = true
        end
        self:keep_highlights(note)
        return box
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
    -- rectangles leave the note in one undo step.
    function Canvas:remove_highlight()
        local doomed = {}
        for _, el in ipairs(self.selection and self.selection:elements() or {}) do
            if Highlights.is(el) then
                doomed[#doomed + 1] = el
            end
        end
        self:remove_selected(doomed)
    end

    -- Show the text in the selection's menu.
    function Canvas:show_highlight_text()
        local d = self:selected_highlight()
        if not d then
            return
        end
        self:open_koreader_ui(function()
            UIManager:show(TextViewer:new{ title = _("Highlighted text"), text = tostring(d.text or "") })
        end)
    end
end

return CanvasHighlight
