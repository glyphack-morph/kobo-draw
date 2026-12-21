--[[
Smoke test of locked elements: a tap with Select picks a locked shape, the
pen cannot drag it, Unlock in the selection's menu frees it, it then moves
like any shape, undo steps back one change at a time and Lock locks it
again. The same for a part of a book card's header: unlocked it leaves the
pinned header, and locked again on the card screen it rejoins it. Loads
the real main.lua and canvas_widget.lua over the stand-ins of
tests/smoke_env.lua. Run on its own:

  luajit tests/smoke_unlock.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_unlock.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Cards = require("kobodraw.cards")
local Ink = require("kobodraw.ink")
local X = require("kobodraw.excalidraw")

local plugin = KoboDraw:new{}
local shows_full_render, pen_tap, press_top = Env.shows_full_render, Env.pen_tap, Env.press_top

local function canvas()
    return Canvas.current()
end

local function ids(list)
    local out = {}
    for i, el in ipairs(list) do
        out[i] = el.id
    end
    return out
end

-- The hub as connected, with the messages sent to it kept in sync.queue.
local function connect(c)
    local sync = c.sync
    local saved = { state = sync.state, queue = sync.queue }
    sync.state = "ready"
    sync.queue = {}
    return function()
        sync.state, sync.queue = saved.state, saved.queue
    end
end

-- The elements the hub was told about in updates, by id.
local function updates(sync)
    local out = {}
    for _, m in ipairs(sync.queue) do
        if m.t == "update" then
            out[m.el.id] = m.el
        end
    end
    return out
end

-- Opens the menu of the selection with a pen tap on its button and
-- returns the texts of its entries.
local function menu_entries(c)
    local x, y, w, h = c:selection_button()
    T.truthy(x, "the menu button shows")
    pen_tap(x + w / 2, y + h / 2)
    local menu = Env.top()
    T.eq(menu.kind, "buttons", "the menu opened")
    local out = {}
    for i, row in ipairs(menu.buttons) do
        out[i] = row[1].text
    end
    return out
end

-- A pen drag with the Select tool from one screen point to another.
local function drag(x1, y1, x2, y2)
    Env.pen_down(x1, y1, 1000)
    Env.pen_move((x1 + x2) / 2, (y1 + y2) / 2, 1000)
    Env.pen_move(x2, y2, 1000)
    Env.pen_up(x2, y2)
    Env.advance(1)
end

local function undo(c)
    c:on_button("undo")
    Env.advance(1)
end

T.case("a locked shape: a Select tap picks it, no drag, Unlock, move, undo, Lock", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    c:on_button("rectangle")
    Env.stroke({ 150, 200, 250, 275, 350, 350 })
    local rect = c.note.elements[#c.note.elements]
    T.eq(rect.type, "rectangle")
    -- Locked in Excalidraw on the Mac.
    local locked = X.revised(rect, c.note:now_ms() + 1000)
    locked.locked = true
    c:on_remote({ t = "update", note = c.note.id, el = locked })
    Env.advance(1)
    T.eq(c.note.by_id[rect.id].locked, true)
    local x0, y0 = locked.x, locked.y
    -- A resting pen with the pen tool passes over it, as before.
    c:on_button("select")
    -- A tap with Select on its outline selects it, locked.
    pen_tap(150, 275)
    Env.advance(1)
    T.truthy(c.selection, "the tap selected it")
    T.same(ids(c.selection:elements()), { rect.id })
    T.truthy(c.selection:is_locked())
    T.eq(#c.selection:handles(c.view), 0, "no corner handles")
    T.falsy(c:selection_deletable(), "Delete is off")
    shows_full_render(c, "locked selection")
    -- Resting the pen on it with Select and lifting selects it too.
    c:deselect()
    Env.pen_down(150, 275, 1000)
    Env.advance(0.7)
    Env.pen_up(150, 275)
    Env.advance(1)
    T.truthy(c.selection and c.selection:is_locked(), "a resting pen with Select, once lifted")
    -- A drag from its middle moves nothing.
    drag(250, 275, 300, 335)
    T.eq(c.note.by_id[rect.id].x, x0, "the drag did not move it")
    T.eq(c.note.by_id[rect.id].y, y0)
    -- Delete on the top bar leaves it.
    pen_tap(150, 275)
    Env.advance(1)
    c:delete_selection()
    T.truthy(c.note.by_id[rect.id], "Delete leaves it")
    T.truthy(c.selection)
    local restore = connect(c)
    local ok, err = pcall(function()
        T.same(menu_entries(c), { "Send to computer", "Share by email", "Unlock" })
        press_top("Unlock")
        Env.advance(1)
        local now = c.note.by_id[rect.id]
        T.eq(now.locked, false, "unlocked")
        T.truthy(now.version > locked.version, "as a new revision")
        T.eq(updates(c.sync)[rect.id] and updates(c.sync)[rect.id].locked, false, "the hub is told")
        T.truthy(c.selection and not c.selection:is_locked(), "still selected, no longer locked")
        T.eq(#c.selection:handles(c.view), 4, "the corner handles are back")
        T.truthy(c:selection_deletable())
        shows_full_render(c, "after Unlock")
        -- It moves like any shape.
        drag(250, 275, 300, 335)
        T.eq(c.note.by_id[rect.id].x, x0 + 50, "moved")
        undo(c)
        T.eq(c.note.by_id[rect.id].x, x0, "one undo puts it back")
        T.eq(c.note.by_id[rect.id].locked, false, "still unlocked")
        -- Lock again from the menu.
        T.truthy(c.selection, "still selected")
        T.same(menu_entries(c), { "Send to computer", "Share by email", "Name this place", "Lock", "Delete" })
        press_top("Lock")
        Env.advance(1)
        T.eq(c.note.by_id[rect.id].locked, true, "locked again")
        T.truthy(c.selection:is_locked())
        T.eq(updates(c.sync)[rect.id].locked, true, "the hub is told")
        shows_full_render(c, "after Lock")
        undo(c)
        T.eq(c.note.by_id[rect.id].locked, false, "one undo takes the Lock back")
        undo(c)
        T.eq(c.note.by_id[rect.id].locked, true, "and the next one the Unlock")
        T.eq(c.note.by_id[rect.id].x, x0)
        shows_full_render(c, "after the undos")
    end)
    restore()
    if not ok then
        error(err, 0)
    end
    c:deselect()
    c:on_button("pen")
    Env.check_errors()
end)

T.case("a card header part: Unlock takes it out of the header, Lock on the card screen puts it back", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local note = c.note
    local hl = { datetime = "2026-12-18 10:00:00", pos0 = "/body/p[1]/text().0", pos1 = "/body/p[1]/text().9" }
    note:apply(Ink.change(nil, Cards.header({ id = "c1-0001", x = 0, w = 600, quote = "A quote", hl = hl,
        ref = { page = 1 }, next_id = function(t) return note:next_id(t) end,
        next_seed = function() return note:next_seed() end, now_ms = note:now_ms(),
        measure = function(line) return #line * 10 end })))
    c:after_change()
    -- Clear of the toolbar toggles at the left edge.
    c.view:set({ x = -150, y = -100, scale = 1 })
    c:full_repaint("full")
    Env.advance(1)
    local before = Cards.get(note, "c1-0001")
    local quote = before.quote
    -- A hold with the pen and a loop with Select pass over the header.
    c:on_button("select")
    local qx, qy, qw, qh = Env.screen_rect(c.view, quote)
    Env.stroke({ qx - 20, qy - 20, qx + qw + 20, qy - 20, qx + qw + 20, qy + qh + 20, qx - 20, qy + qh + 20,
        qx - 20, qy - 20 })
    T.falsy(c.selection, "the lasso picks no header part")
    pen_tap(qx + 5, qy + qh / 2)
    Env.advance(1)
    T.same(c.selection and ids(c.selection:elements()), { quote.id }, "a Select tap picks the quote")
    T.truthy(c.selection:is_locked())
    T.same(menu_entries(c), { "Send to computer", "Share by email", "Unlock" })
    press_top("Unlock")
    Env.advance(1)
    local card = Cards.get(note, "c1-0001")
    T.truthy(card, "still a card")
    T.truthy(card.bottom < before.bottom, "the header is the label only")
    T.eq(Cards.find_link(Cards.list(note), hl).id, "c1-0001", "the highlight still finds it")
    -- Moved down into the drawing area.
    drag(qx + 5, qy + qh / 2, qx + 5, qy + qh / 2 + 300)
    local moved = note.by_id[quote.id]
    T.eq(moved.y, quote.y + 300, "moved")
    T.eq(Cards.get(note, "c1-0001").bottom, card.bottom, "the header does not follow it")
    c:deselect()
    -- On the card screen it lies in the drawing pane; Lock makes it a
    -- header part again and the header grows down to it.
    T.truthy(c:enter_card("c1-0001", { back_to_note = true }))
    Env.advance(1)
    shows_full_render(c, "card screen, quote unlocked")
    local sep = c.card.layout.sep
    c:on_button("pen")
    local mx, my, mw, mh = Env.screen_rect(c.view, moved)
    T.truthy(my > c.card.layout.pane[2], "the quote shows in the pane")
    Env.hold_select(c, mx + 5, my + mh / 2)
    T.same(ids(c.selection:elements()), { quote.id }, "a resting pen selects the unlocked quote")
    -- No Name this place on the card screen: places are not offered there.
    T.same(menu_entries(c), { "Send to computer", "Share by email", "Lock", "Delete" })
    press_top("Lock")
    Env.advance(1)
    T.eq(note.by_id[quote.id].locked, true)
    T.truthy(c.card.layout.sep > sep, "the pinned header grew down to it")
    shows_full_render(c, "card screen, quote locked again")
    undo(c)
    T.eq(note.by_id[quote.id].locked, false)
    T.eq(c.card.layout.sep, sep, "one undo shrinks the header again")
    shows_full_render(c, "card screen after the undo")
    c:leave_card(true)
    Env.advance(1)
    undo(c)
    undo(c)
    local back = Cards.get(note, "c1-0001")
    T.eq(note.by_id[quote.id].locked, true)
    T.eq(note.by_id[quote.id].y, quote.y)
    T.eq(back.bottom, before.bottom, "the card is as it was")
    shows_full_render(c, "whole note after the undos")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
