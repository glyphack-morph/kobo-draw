--[[
The menu button of the selection and what its menu does: Send to
computer, which asks the hub to save the selected elements as an SVG
picture and an Excalidraw file on the Mac, Share by email, which sends
them as an email with a PNG picture and an Excalidraw file (share_ui.lua,
through the canvas's on_share), Unlock or Lock, which turns the locked
flag of the selected elements (Selection:lock_changes), and Delete, which
does what Delete on the top bar does (Tools:delete_selection in
canvas_tools.lua). A locked selection gets Unlock and no Delete; one
that holds something Lock would lock gets Lock; one of pictures only
gets neither, since the tablet moves its pictures whatever their flag. A
highlight of the book gets Remove highlight (beside a live page) and Show
the text instead of Unlock (canvas_highlight.lua).

install(Canvas, helpers) adds the methods below to the canvas widget class.
helpers: toast(text, timeout), pen_wait (seconds to wait while the pen is
near before a toast shows).

The button itself is placed and hit tested in selection.lua; the canvas
paints it with the frame (paint_selection) and counts it in the
selection's screen area, so whatever wipes the frame wipes the button.
The request goes out on the stroke connection after the changes before
it, and the answer comes back on it (sync.lua, clip and clip_saved). A
request is only made while the hub is connected; nothing is queued for
later.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template

local CanvasClip = {}

-- Seconds to wait for the hub's answer before saying none came.
CanvasClip.ANSWER_WAIT = 6

-- The file name of a clip without its extension, for the toast.
local function base_name(file)
    return (tostring(file):gsub("%.svg$", ""))
end

function CanvasClip.install(Canvas, helpers)
    local toast = helpers.toast
    local PEN_WAIT = helpers.pen_wait or 1

    -- Where the menu button may go: { left, top, right, bottom, avoid },
    -- the area the pen draws in (below the pinned header on the card
    -- screen) and the toolbar rects it must not cover. Nil while the button
    -- is hidden: without a selection, while a drag preview shows and in
    -- write in box mode.
    function Canvas:button_bounds()
        local sel = self.selection
        if not sel or sel.preview or self.writing then
            return nil
        end
        local top = self:drawable_top()
        if self.card then
            top = math.max(top, self.card.layout.pane[2])
        end
        return { self:drawable_left(), top, self:drawable_right(), self.sh, avoid = self.toolbar:rects(self.state) }
    end

    -- Screen rect x, y, w, h of the menu button, or nil while it is hidden.
    function Canvas:selection_button()
        local sel = self.selection
        if not sel then
            return nil
        end
        return sel:button(self.view, self:button_bounds())
    end

    -- True when a screen point lies on the menu button.
    function Canvas:on_selection_button(sx, sy)
        local sel = self.selection
        return sel ~= nil and sel:part_at(self.view, sx, sy, self:button_bounds()) == "menu"
    end

    -- Wipes the menu button from where it was and paints it where it is
    -- now, when the bars or the popup that opened or closed moved it.
    -- `old` is the rect { x, y, w, h } it had before, or nil.
    function Canvas:selection_button_moved(old)
        local x, y, w, h = self:selection_button()
        if old and x == old[1] and y == old[2] then
            return
        end
        if old then
            self:show_rect(old[1], old[2], old[3], old[4])
        end
        if x then
            self:show_rect(x, y, w, h)
        end
    end

    -- The menu of the selection, above the canvas. The canvas is modal, so
    -- the dialog must be modal as well to show on top of it. Each entry
    -- closes the dialog before it acts: UIManager then paints the canvas
    -- buffer over the whole screen at its next repaint and refreshes where
    -- the dialog was, so whatever the entry changes in the buffer first
    -- shows there too.
    function Canvas:open_selection_menu()
        local sel = self.selection
        if not (self.active and sel) then
            return
        end
        local dialog
        local buttons = { { {
            text = _("Send to computer"),
            callback = function()
                UIManager:close(dialog)
                self:send_selection()
            end,
        } } }
        if self.on_share then
            buttons[#buttons + 1] = { {
                text = _("Share by email"),
                callback = function()
                    UIManager:close(dialog)
                    self:share_selection()
                end,
            } }
        end
        local function entry(text, act)
            buttons[#buttons + 1] = { {
                text = text,
                callback = function()
                    UIManager:close(dialog)
                    self:from_menu(sel, act)
                end,
            } }
        end
        local place_box = sel:box()
        if place_box and self:can_use_places() and not sel:is_locked() and not sel:pictures_only() then
            local place = {
                place_box[1] - 12, place_box[2] - 12,
                place_box[3] + 12, place_box[4] + 12,
            }
            entry(_("Name this place"), function() self:name_place(place) end)
        end
        local locked = sel:is_locked()
        if self:selected_highlight() then
            -- A highlight of the book (canvas_highlight.lua): no Unlock,
            -- it stays a highlight; Remove highlight only beside a live page.
            if self:can_highlight() then
                entry(_("Remove highlight"), function() self:remove_highlight() end)
            end
            entry(_("Show the text"), function() self:show_highlight_text() end)
        elseif locked then
            entry(_("Unlock"), function() self:lock_selection(false) end)
        elseif #sel:lock_changes(true) > 0 then
            entry(_("Lock"), function() self:lock_selection(true) end)
        end
        if not locked then
            entry(_("Delete"), function() self:delete_selection() end)
        end
        dialog = ButtonDialog:new{ modal = true, buttons = buttons }
        UIManager:show(dialog)
    end

    -- An entry of the menu that changes the note (Unlock, Lock, Delete):
    -- runs `act` on the selection the menu was opened for. A lifted pen's
    -- samples go to the dialog while it is on top, so a pen that presses
    -- an entry is up. A finger can press one while the pen still touches
    -- the note, though, when the pen went down again before the menu
    -- showed (the menu opens on the tick after the pen lifts from the
    -- button). Then `act` waits until the pen lifts and a drag it was
    -- making has landed (pen_up), and is dropped when the selection
    -- changed meanwhile.
    function Canvas:from_menu(sel, act)
        if self.selection ~= sel then
            return
        end
        if self.pen.down then
            self.pen.menu_on_lift = { sel = sel, act = act }
            return
        end
        act()
    end

    -- Unlock (`lock` false) or Lock (`lock` true) in the menu: gives the
    -- selected elements their new locked flag as one undo step that syncs
    -- like a new style. The frame loses or gets back its corner handles,
    -- Delete on the top bar turns off or on, and on the card screen a
    -- header part locked again rejoins the pinned header.
    function Canvas:lock_selection(lock)
        local sel = self.selection
        if not sel then
            return
        end
        local changed = sel:lock_changes(lock, self.note:now_ms())
        if #changed == 0 then
            return
        end
        self:replace_elements(changed)
        self:show_rect(self:selection_area())
        self:selection_changed()
        self:card_header_changed()
    end

    -- Shares the selected elements, with the texts inside selected shapes,
    -- by email. The selection stays.
    function Canvas:share_selection()
        local sel = self.selection
        if not (sel and self.on_share) then
            return
        end
        local ids = {}
        for i, el in ipairs(sel:with_text()) do
            ids[i] = el.id
        end
        self:open_koreader_ui(function() self.on_share(self.note, ids) end)
    end

    -- Asks the hub to save the selected elements, with the texts inside
    -- selected shapes, as files on the Mac. The selection stays. Without a
    -- connection nothing is sent and a toast says why.
    function Canvas:send_selection()
        local sel, sync = self.selection, self.sync
        if not sel then
            return
        end
        local reason = sync and sync:blocked_reason()
        if reason then
            self:toast_block(reason)
            return
        end
        if not (sync and sync:is_ready()) then
            toast(_("Not connected to the Mac. Nothing was sent."), 3)
            return
        end
        if not sync:takes_clips() then
            toast(_("The hub on the Mac is too old to save a selection. Update kobo-draw on the Mac."), 4)
            return
        end
        local ids = {}
        for i, el in ipairs(sel:with_text()) do
            ids[i] = el.id
        end
        local req = sync:send_clip(self.note, ids)
        if not req then
            toast(_("Not connected to the Mac. Nothing was sent."), 3)
            return
        end
        UIManager:unschedule(self.clip_timeout_fn)
        self.clip_request = req
        UIManager:scheduleIn(CanvasClip.ANSWER_WAIT, self.clip_timeout_fn)
    end

    -- The hub's answer to a clip request: says which files it saved, or
    -- why it saved none. Answers to other requests are ignored.
    function Canvas:on_clip_saved(msg)
        if not self.active or msg.req == nil or msg.req ~= self.clip_request then
            return
        end
        self.clip_request = nil
        UIManager:unschedule(self.clip_timeout_fn)
        if type(msg.error) == "string" and msg.error ~= "" then
            self:tell_clip(T(_("The Mac did not save the selection: %1"), msg.error))
        elseif type(msg.file) == "string" and msg.file ~= "" then
            self:tell_clip(T(_("Saved on the Mac as %1 (SVG and Excalidraw)."), base_name(msg.file)))
        else
            self:tell_clip(_("The Mac did not say where it saved the selection."))
        end
    end

    -- No answer came in time: the hub is too slow, the connection dropped
    -- or the hub does not know the request.
    function Canvas:clip_timeout()
        if not self.active or not self.clip_request then
            return
        end
        self.clip_request = nil
        self:tell_clip(_("The Mac did not answer. The selection may not have been saved."))
    end

    -- Shows a toast about a clip once the pen is away, so it never cuts
    -- into a stroke.
    function Canvas:tell_clip(text)
        if not self.active then
            return
        end
        if self:pen_near() then
            UIManager:scheduleIn(PEN_WAIT, function() self:tell_clip(text) end)
            return
        end
        toast(text, 4)
    end
end

return CanvasClip
