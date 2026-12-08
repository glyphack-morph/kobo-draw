--[[
Canvas methods for notes that belong to a book: the page stamp the first
element of a session opened from the book gets, and a finger tap on a
stamp, which offers to go back to that place in the book.

install(Canvas) adds the methods below to the canvas widget class.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local Book = require("kobodraw.book")
local Ink = require("kobodraw.ink")

local CanvasBook = {}

-- How far from a finger tap, in screen pixels, a stamp is still hit.
CanvasBook.TAP_REACH = 24

function CanvasBook.install(Canvas)
    -- True when a canvas box lies where no page stamp goes: inside a card.
    -- Replaced by the card code.
    function Canvas:in_card_area(box)
        return false
    end

    -- Adds the page stamp of this session just above the canvas box `box`
    -- of an element about to be added, when the note was opened from a
    -- book and nothing got a stamp yet. The stamp is synced and shown. It
    -- opens an undo group, so the element joins its undo step: returns
    -- true when the caller must end that group after adding the element.
    function Canvas:place_stamp(box)
        local ref = self.stamp_ref
        if not ref or self.writing or self.card or self:in_card_area(box) then
            return false
        end
        self.stamp_ref = nil
        local note = self.note
        local el = Book.stamp(note:next_id("text"), ref, box, note:next_seed(), note:now_ms())
        note:begin_group()
        self:sync_effects({ note:apply(Ink.change({}, { el })) })
        self.refresh.color = true
        self:show_rect(self:box_rect(note:bbox(el)))
        return true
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

    -- A finger tap on the page: on a stamp it offers to go to its place.
    -- Returns true when the tap hit one.
    function Canvas:tap_place(sx, sy)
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
        if self.on_goto then
            buttons[#buttons + 1] = row(Book.goto_text(ref), function() self:go_to_place(ref) end)
        end
        buttons[#buttons + 1] = row(_("Cancel"), function() end)
        local title = Book.label(ref)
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

    -- Saves and closes the note, then goes to a place in a book.
    function Canvas:go_to_place(ref)
        local go = self.on_goto
        if not go then
            return
        end
        UIManager:close(self, "full")
        UIManager:nextTick(function() go(ref) end)
    end
end

return CanvasBook
