--[[
Canvas methods for notes that belong to a book: the page stamp the first
element of a session opened from the book gets, a finger tap on a stamp or
a card header, which offers to go back to that place in the book, and the
card screen.

The card screen (cards.lua) shows one card: its header pinned at the top,
a separator, and under it the card's column at a scale where the column
fills the screen width. The drawing pane scrolls only up and down, never
above the start of the drawing area, and does not zoom. It is the normal
canvas with two viewports into the same note: render() draws the rows
above the pane with the header's view and the rows of the pane with the
canvas view, and a drag moves only the pane's band of rows in the canvas
buffer (Scroll.shift with a band), so the header stays as it is. The pen
does nothing in the header; every drawing tool works in the pane.

install(Canvas) adds the methods below to the canvas widget class.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local Book = require("kobodraw.book")
local Cards = require("kobodraw.cards")
local Geometry = require("kobodraw.geometry")
local Ink = require("kobodraw.ink")

local floor = math.floor

local CanvasBook = {}

-- How far from a finger tap, in screen pixels, a stamp is still hit.
CanvasBook.TAP_REACH = 24
-- The mark in the bottom corner of a header that is cut off, the corner
-- away from the toolbar: its size and its gap to the corner, in screen
-- pixels.
CanvasBook.MORE_W = 120
CanvasBook.MORE_H = 40
CanvasBook.MORE_GAP = 6

function CanvasBook.install(Canvas)
    -- True when a canvas box lies where no page stamp goes: inside a card.
    function Canvas:in_card_area(box)
        return Cards.in_column(Cards.list(self.note), box)
    end

    -- Adds the page stamp of this session just above the canvas box `box`
    -- of an element being added, when the note was opened from a
    -- book and nothing got a stamp yet. The stamp is synced and shown. It
    -- opens an undo group, so the element joins its undo step: returns
    -- the stamp when the caller must end that group after adding the
    -- element, otherwise nil. A caller with a group open already ends it
    -- anyway.
    function Canvas:place_stamp(box)
        local ref = self.stamp_ref
        -- Only the book's own note gets stamps, not a page's note.
        if not ref or self.note.page or self.writing or self.card or self:in_card_area(box) then
            return nil
        end
        self.stamp_ref = nil
        local note = self.note
        local el = Book.stamp(note:next_id("text"), ref, box, note:next_seed(), note:now_ms())
        note:begin_group()
        self:sync_effects({ note:apply(Ink.change({}, { el })) })
        self.refresh.color = true
        self:show_rect(self:box_rect(note:bbox(el)))
        return el
    end

    -- The topmost element that carries a place in a book near a screen
    -- point, and that place, or nil.
    function Canvas:ref_at(sx, sy)
        local view = self.view
        local cx, cy = view:to_canvas(sx, sy)
        local r = CanvasBook.TAP_REACH / view.scale
        local found = self.note:elements_in_box({ cx - r, cy - r, cx + r, cy + r })
        for i = #found, 1, -1 do
            local ref = Book.ref_of(found[i])
            if ref then
                return found[i], ref
            end
        end
        return nil
    end

    -- A finger tap on the page: on a card header it offers to open the
    -- card and to go to its place, on a stamp to go to its place. In a
    -- book canvas a tap on the free sheet looks in the sheet. On the
    -- card screen a tap on the pinned header offers to go to the place,
    -- to read the whole quote when it is cut off, and to leave for the
    -- whole note. Returns true when the tap hit one of them.
    function Canvas:tap_place(sx, sy)
        if self:in_column() then
            self:column_tap_at(sx, sy)
        end
        local c = self.card
        if c then
            if sy < c.layout.pane[2] then
                self:show_card_dialog(c.card, true)
                return true
            end
        else
            local cx, cy = self.view:to_canvas(sx, sy)
            local card = Cards.header_at(Cards.list(self.note), cx, cy)
            if card then
                self:show_card_dialog(card, false)
                return true
            end
        end
        local el, ref = self:ref_at(sx, sy)
        if not el then
            return false
        end
        self:show_place_dialog(ref)
        return true
    end

    -- A small dialog with the place and a button that goes there, so a
    -- stray touch never throws the reader around. `extra` is a list of
    -- more { text, callback } rows.
    function Canvas:show_place_dialog(ref, extra)
        local dialog
        local function row(text, fn)
            return { {
                text = text,
                callback = function()
                    UIManager:close(dialog)
                    fn()
                end,
            } }
        end
        local buttons = {}
        for __, e in ipairs(extra or {}) do
            buttons[#buttons + 1] = row(e[1], e[2])
        end
        if self.on_goto and (ref.page or ref.xp) then
            buttons[#buttons + 1] = row(Book.goto_text(ref), function() self:go_to_place(ref) end)
        end
        buttons[#buttons + 1] = row(_("Cancel"), function() end)
        local title = Book.label(ref)
        if title == "" then
            title = _("Drawing")
        end
        if ref.title and ref.title ~= "" then
            title = Book.short(ref.title, 40) .. "\n" .. title
        end
        dialog = ButtonDialog:new{
            title = title,
            title_align = "center",
            modal = true,
            buttons = buttons,
        }
        UIManager:show(dialog)
    end

    -- The dialog of a card header: open the card (from the whole note),
    -- or, on the card screen, read the whole quote and go back to the
    -- whole note; and go to the card's place in the book.
    function Canvas:show_card_dialog(card, on_card)
        local extra = {}
        if not on_card then
            extra[1] = { _("Open drawing"), function() self:enter_card(card.id, { back_to_note = true }) end }
        else
            if self.card.layout.cut and card.quote then
                extra[#extra + 1] = { _("Show the whole quote"), function() self:show_quote(card) end }
            end
            extra[#extra + 1] = { _("Whole note"), function() self:leave_card(true) end }
        end
        if card.ref then
            self:show_place_dialog(card.ref, extra)
            return
        end
        -- A header without a place still gets its other buttons.
        self:show_place_dialog({ chapter = "" }, extra)
    end

    function Canvas:show_quote(card)
        UIManager:show(TextViewer:new{
            title = card.ref and Book.label(card.ref) or _("Quote"),
            text = card.quote.originalText or card.quote.text,
            modal = true,
        })
    end

    -- Saves and closes the note, then goes to a place in a book.
    function Canvas:go_to_place(ref)
        local go = self.on_goto
        if not go then
            return
        end
        UIManager:close(self, "full")
        UIManager:nextTick(function() go(ref) end)
    end

    -- The card screen.

    -- Shows the card screen of a card. opts: back_to_note (leaving it shows
    -- the whole note again rather than closing it), quiet (the canvas is not
    -- shown nor drawn yet: only set up, the caller renders). Returns false
    -- when the note has no such card.
    function Canvas:enter_card(id, opts)
        opts = opts or {}
        local card = Cards.get(self.note, id)
        if not card or not self.canvas_bb then
            return false
        end
        self:leave_write_mode(false)
        local saved = self.card and self.card.saved_view or self.view:copy()
        self.selection = nil
        self.renderer:hide(nil)
        self.taps:reset()
        self.card = { id = id, card = card, saved_view = saved, back_to_note = opts.back_to_note }
        self.state.card = true
        self:card_relayout()
        self.view.y = self.card.layout.min_y
        self:constrain_view()
        if opts.quiet then
            return true
        end
        self:selection_changed()
        self:gesture_end()
        return true
    end

    -- Leaves the card screen: the view from before it comes back, and with
    -- `show` the whole note is shown. Returns false when it was not on.
    function Canvas:leave_card(show)
        local c = self.card
        if not c then
            return false
        end
        self.card = nil
        self.state.card = nil
        self.selection = nil
        self.renderer:hide(nil)
        self.view:set(c.saved_view)
        if show then
            self:gesture_end()
        end
        return true
    end

    -- Works out the card screen again for the current screen size and the
    -- bars that are open.
    function Canvas:card_relayout()
        local c = self.card
        c.card = Cards.get(self.note, c.id) or c.card
        local tb = self.toolbar
        local L = Cards.layout(c.card, self.sw, self.sh, self:drawable_top(), tb:side_inset(self.state), tb.right)
        c.layout = L
        c.hview = Geometry.Viewport.new(L.hview.x, L.hview.y, L.hview.scale)
    end

    -- After a change that may have locked or unlocked a part of a card's
    -- header (Lock or Unlock in the selection's menu, undo, redo): on the
    -- card screen, when the pinned header of its card grew or shrank, the
    -- screen is laid out again as after a bar opened or closed.
    function Canvas:card_header_changed()
        local c = self.card
        local card = c and Cards.get(self.note, c.id)
        if card and card.bottom ~= c.card.bottom then
            self:card_chrome_changed()
        end
    end

    -- After a bar opened or closed on the card screen: the panes move, the
    -- canvas row at the top of the pane stays there, and everything is
    -- drawn again.
    function Canvas:card_chrome_changed()
        local c = self.card
        local old = c.layout
        local cy = self.view.y + old.pane[2] / self.view.scale
        self:card_relayout()
        self.view.scale = c.layout.scale
        self.view.y = cy - c.layout.pane[2] / c.layout.scale
        self:constrain_view()
        self:redraw_all()
        self:refresh_chrome(0, 0, self.sw, self.sh)
        if self.sync then
            self.sync:send_view(self.note, true)
        end
    end

    -- Keeps the view where the card screen allows it; nothing otherwise.
    function Canvas:constrain_view()
        local c = self.card
        if c then
            Cards.clamp(self.view, c.layout)
        end
    end

    -- Top of the area the pen may draw into: under the pinned header on the
    -- card screen, otherwise under an open top bar.
    function Canvas:ink_top()
        local c = self.card
        if c then
            return c.layout.pane[2]
        end
        return self:drawable_top()
    end

    -- render() on the card screen: the rows above the drawing pane show the
    -- header with its own view, without the page pattern, then the
    -- separator; the pane shows the note at the canvas view.
    function Canvas:render_card(x, y, w, h)
        local c, r, bb = self.card, self.renderer, self.canvas_bb
        local L = c.layout
        local top = L.pane[2]
        local colored = false
        local hx, hy, hw, hh = Geometry.rect_clip(x, y, w, h, 0, 0, self.sw, top)
        if hx then
            local paper = r.paper
            r.paper = nil
            colored = r:draw(bb, self.note, c.hview, hx, hy, hw, hh)
            r.paper = paper
            self:paint_card_header(L)
        end
        local px, py, pw, ph = Geometry.rect_clip(x, y, w, h, 0, top, self.sw, self.sh - top)
        if px then
            local view = self:shown_view()
            if r:draw(bb, self.note, view, px, py, pw, ph) then
                colored = true
            end
            if self:paint_selection(bb, view) then
                colored = true
            end
        end
        return colored
    end

    -- The separator under the header and, when the header is cut off, the
    -- mark that says there is more. Painted inside the renderer's clip.
    function Canvas:paint_card_header(L)
        local r, bb = self.renderer, self.canvas_bb
        r:fill(bb, 0, L.sep, self.sw, Cards.SEPARATOR, r:color("#000000"))
        if not L.cut then
            return
        end
        local w, h, gap = CanvasBook.MORE_W, CanvasBook.MORE_H, CanvasBook.MORE_GAP
        local x, y = self.toolbar:edge_x(self.sw - w - gap, w), L.sep - h - gap
        if not Geometry.rect_clip(x, y, w, h, r.cx, r.cy, r.cw, r.ch) then
            return
        end
        r:fill(bb, x, y, w, h, r:color("#000000"))
        r:fill(bb, x + 2, y + 2, w - 4, h - 4, r:color("#ffffff"))
        -- The label is drawn whole, past the clip: outside the clip the
        -- mark already shows the same pixels.
        self.toolbar:draw_label(bb, _("More..."), x, w, y, h, Blitbuffer.COLOR_BLACK)
    end

    -- The band of rows a drag moves: the whole screen, or the drawing pane
    -- on the card screen. Returns its top and height.
    function Canvas:drag_band()
        local c = self.card
        if c then
            local top = floor(c.layout.pane[2])
            return top, self.sh - top
        end
        return 0, self.sh
    end
end

return CanvasBook
