--[[
Taps on dialogs KOReader has not painted yet (unpainted_taps.lua) in the
real KOReader reader: run inside a real KOReader build started headless
on a copy of test.epub or of Alice.pdf (tests/real/run.sh), through the
real Input path (drive.lua), which hands KOReader a contact's frames one
after another without a paint between them, as one input batch.

The crash the owner hit on 2026.07 ("button.lua:415: attempt to index
field 'dimen'"): the pen held and dragged over words and lifted opens
KOReader's highlight dialog, and a tap in the same batch at the screen's
top left corner, where the buttons not yet painted take taps, reached
one of them. One word held opens the dictionary window instead, whose
icon buttons fail the same way, also on KOReader nightlies.

Checks: neither batch stops KOReader; the tap does nothing (the dialog
stays, no highlight made); once painted, the dialog's Highlight button
works as before; in the canvas, the Highlighter over no words shows its
message over the canvas, a tap closes it and the pen draws again.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local T = D.T
local Screen = Device.screen
local note, shot, wait = D.note, D.shot, D.wait
local TOOL_FINGER, TOOL_PEN = D.TOOL_FINGER, D.TOOL_PEN

-- The top left corner, where a button not painted yet takes taps.
local CORNER = 40

local function top()
    return UIManager._window_stack[#UIManager._window_stack].widget
end

local function shown(w)
    for _, e in ipairs(UIManager._window_stack) do
        if e.widget == w then return true end
    end
    return false
end

-- The pen held on (x1, y) until KOReader's hold fires, dragged to (x2, y)
-- and lifted, the loop running between frames as on the device. Then,
-- with no paint in between, a finger tap in the top left corner.
local function hold_lift_then_corner_tap(x1, x2, y)
    local path = { { x1, y } }
    for i = 0, 10 do path[#path + 1] = { x1 + (x2 - x1) * i / 10, y } end
    D.stroke_path(TOOL_PEN, 1, path, function(i)
        if i == 1 then wait(0.8) elseif i <= #path then wait(0.02) end
    end)
    local dialog = top()
    local gs = D.contact(TOOL_FINGER, 0, CORNER, CORNER, CORNER, CORNER, 1)
    return dialog, gs
end

-- The text lines of the page shown, as screen boxes { x, y, w, h }:
-- crengine's line boxes, or the PDF's text layer at the reader's zoom.
local function lines(ui)
    local out = {}
    local doc = ui.document
    if ui.rolling then
        local SW, SH = Screen:getWidth(), Screen:getHeight()
        local m = doc:getPageMargins()
        local cre = doc._document
        local r = cre:getTextFromPositions(m.left + 2, m.top + 2, SW - m.right - 2, SH - m.bottom - 2, false, false)
        for _, b in ipairs(r and cre:getWordBoxesFromPositions(r.pos0, r.pos1, true) or {}) do
            out[#out + 1] = { b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0 }
        end
    else
        local place = require("kobodraw.page_overlay").places(ui.view, 0, 0)[1]
        for _, l in ipairs(doc:getPageTextBoxes(place.page) or {}) do
            if l.x0 then
                out[#out + 1] = { place.ox + l.x0 * place.zoom, place.oy + l.y0 * place.zoom,
                    (l.x1 - l.x0) * place.zoom, (l.y1 - l.y0) * place.zoom }
            end
        end
    end
    return out
end

-- The Button with this text inside widget w, or nil.
local function find_button(w, text)
    if type(w) ~= "table" then return nil end
    if w.text == text and w.onTapSelectButton then return w end
    for _, child in ipairs(w) do
        local found = find_button(child, text)
        if found then return found end
    end
end

local function main(ui)
    local highlight = ui.highlight
    T.case("the plugin is loaded", function()
        T.truthy(ui.kobodraw, "ui.kobodraw is missing")
    end)
    -- A long line of text below the top third of the screen, on the first
    -- page from here that has one: the drag goes over its first half, the
    -- single word held is its first.
    local SW, SH = Screen:getWidth(), Screen:getHeight()
    local line
    for _ = 1, 10 do
        for _, l in ipairs(lines(ui)) do
            if l[2] > SH * 0.3 and l[2] < SH * 0.8 and l[3] > SW * 0.5 then
                line = l
                break
            end
        end
        if line then break end
        ui:handleEvent(Event:new("GotoViewRel", 1))
        wait(0.5)
    end
    note("page", ui:getCurrentPage(), "; line", line and table.concat(line, " "))
    if not line then
        T.case("a line to hold", function() T.truthy(false, "no long line of text") end)
        return
    end
    local y = line[2] + line[4] / 2

    local count = function() return #ui.annotation.annotations end
    T.case("pen held and dragged over words, lifted, and a tap in the corner in the same batch: KOReader goes on, the tap does nothing", function()
        local n0 = count()
        local dialog = hold_lift_then_corner_tap(line[1] + 4, line[1] + line[3] / 2, y)
        T.truthy(highlight.highlight_dialog and dialog == highlight.highlight_dialog, "no highlight dialog after the lift")
        T.truthy(shown(dialog), "the corner tap ran a button of the dialog, which closed it")
        T.eq(count(), n0, "the corner tap made a highlight")
        wait(0.5)
        shot("taps-01-dialog")
        -- Painted now: its Highlight button takes a tap where it shows.
        local button = find_button(dialog, "Highlight")
        T.truthy(button and button.dimen, "no Highlight button in the dialog")
        if button then
            local bx, by = button.dimen.x + button.dimen.w / 2, button.dimen.y + button.dimen.h / 2
            D.contact(TOOL_FINGER, 0, bx, by, bx, by, 1)
            wait(0.5)
            T.eq(count(), n0 + 1, "the Highlight button, painted, made no highlight")
        end
        D.clear_popups(ui)
        wait(0.5)
    end)

    T.case("one word held with the pen, lifted, and a tap in the corner in the same batch: the dictionary window stays", function()
        local dialog = hold_lift_then_corner_tap(line[1] + 8, line[1] + 8, y)
        note("the window after the lift:", tostring(dialog.name or dialog.title or getmetatable(dialog)))
        T.truthy(dialog ~= ui, "nothing opened for one word")
        T.truthy(shown(dialog), "the corner tap closed the window")
        wait(0.5)
        shot("taps-02-dictionary")
        D.clear_popups(ui)
        wait(0.5)
    end)

    T.case("the Highlighter over no words in the canvas: its message shows over the canvas, a tap closes it, the pen draws", function()
        local Canvas = require("kobodraw.canvas_widget")
        local Messages = require("kobodraw.messages")
        ui:handleEvent(Event:new("KoboDrawPageNotes"))
        wait(1.5)
        local c = Canvas.current()
        T.truthy(c and c.pages, "no page canvas")
        if not c then return end
        c:on_button("highlighter")
        -- On the empty canvas beside the page.
        D.contact(TOOL_PEN, 1, SW * 0.6, SH * 0.5, SW * 0.9, SH * 0.52, 12)
        wait(0.5)
        local msg = top()
        T.eq(msg.text, Messages.no_text_to_highlight(), "the message is not on top")
        T.truthy(msg.movable and msg.movable.dimen, "the message was never painted")
        shot("taps-03-canvas-message")
        if msg.movable and msg.movable.dimen then
            local d = msg.movable.dimen
            D.contact(TOOL_FINGER, 0, d.x + d.w / 2, d.y + d.h / 2, d.x + d.w / 2, d.y + d.h / 2, 1)
            wait(0.5)
        end
        T.truthy(not shown(msg), "a tap did not close the message")
        T.eq(top(), c, "the canvas is not on top again")
        c:on_button("pen")
        local n0 = #c.note.elements
        D.contact(TOOL_PEN, 1, SW * 0.6, SH * 0.6, SW * 0.9, SH * 0.62, 12)
        wait(0.5)
        T.eq(#c.note.elements, n0 + 1, "the pen did not draw after the message")
        c:onClose()
        wait(1)
    end)

    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)
end

D.run("taps", 5, main)
