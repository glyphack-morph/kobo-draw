--[[
Smoke test of when the open note reaches the disk: KOReader powering off or
rebooting while write in box mode or a card screen is open, and a pen that
hovers over the screen for a long time after a stroke. The real main.lua
and canvas over the stand-ins of tests/smoke_env.lua. Run on its own:

  luajit tests/smoke_saving.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_saving.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Cards = require("kobodraw.cards")
local Event = require("ui/event")
local Ink = require("kobodraw.ink")

local plugin = KoboDraw:new{}
local store = plugin.shared.store

local function canvas()
    return Canvas.current()
end

-- The ids of the elements in the note's file, and whether each element of
-- the open note is among them.
local function all_on_disk(c)
    local saved = {}
    for _, el in ipairs(assert(store:load(c.note.id)).elements) do
        saved[el.id] = true
    end
    for _, el in ipairs(c.note.elements) do
        if not saved[el.id] then
            return false, el.id .. " is not on disk"
        end
    end
    return true
end

-- What KOReader's poweroff and reboot actions send to every widget before
-- they quit on the next tick: PowerOff (or Reboot), then Close, and no
-- FlushSettings.
local function power_off()
    Env.UIManager:broadcastEvent(Event:new("PowerOff"))
    Env.UIManager:broadcastEvent(Event:new("Close", { keep_screensaver = true }))
end

local function close_all()
    while Env.top() do
        Env.UIManager:close(Env.top())
    end
    Env.tick()
end

T.case("power off right after a stroke in write in box mode saves it", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    c:on_button("rectangle")
    Env.stroke({ 200, 300, 300, 380, 350, 420 })
    c:on_button("pen")
    c:enter_write_mode(c.note.elements[#c.note.elements].id)
    Env.tick()
    Env.advance(5)
    T.truthy(c.writing)
    Env.stroke({ 250, 350, 280, 360, 300, 370 }, { after = 0.3 })
    T.truthy(c.autosaver.dirty, "the stroke waits for its save")
    power_off()
    T.truthy(all_on_disk(c))
    T.falsy(c.autosaver.dirty)
    close_all()
    Env.check_errors()
end)

T.case("power off right after a stroke on a card screen opened from the whole note saves it", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local note = c.note
    note:apply(Ink.change(nil, Cards.header({ id = "c1-0001", x = 0, w = 600, quote = "A quote",
        ref = { page = 1 }, next_id = function(t) return note:next_id(t) end,
        next_seed = function() return note:next_seed() end, now_ms = note:now_ms(),
        measure = function(line) return #line * 10 end })))
    c:after_change()
    Env.advance(3)
    T.truthy(c:enter_card("c1-0001", { back_to_note = true }))
    Env.tick()
    Env.stroke({ 150, 600, 200, 620, 260, 630 }, { after = 0.3 })
    T.truthy(c.autosaver.dirty, "the stroke waits for its save")
    power_off()
    T.truthy(all_on_disk(c))
    close_all()
    Env.check_errors()
end)

T.case("the back key on the card screen still only leaves it, saved", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local note = c.note
    note:apply(Ink.change(nil, Cards.header({ id = "c2-0001", x = 0, w = 600, quote = "A quote",
        ref = { page = 1 }, next_id = function(t) return note:next_id(t) end,
        next_seed = function() return note:next_seed() end, now_ms = note:now_ms(),
        measure = function(line) return #line * 10 end })))
    c:after_change()
    Env.advance(3)
    c:enter_card("c2-0001", { back_to_note = true })
    Env.tick()
    Env.stroke({ 150, 600, 200, 620, 260, 630 }, { after = 0.3 })
    c:onClose()
    Env.tick()
    T.eq(canvas(), c, "the note is still open")
    T.falsy(c.card, "on the whole note")
    T.truthy(all_on_disk(c))
    close_all()
    Env.check_errors()
end)

T.case("a pen hovering after a stroke cannot hold off its save for ever", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    -- A save a while ago, so the next one is due 30 seconds after it.
    Env.stroke({ 150, 200, 200, 220, 260, 230 })
    Env.advance(3)
    T.falsy(c.autosaver.dirty)
    Env.stroke({ 150, 300, 200, 320, 260, 330 }, { after = 0.05 })
    local saved_at
    for i = 1, 600 do
        Env.advance(0.1)
        Env.pen_sample(300, 300, 0)
        if not saved_at and not c.autosaver.dirty then
            saved_at = i * 0.1
        end
    end
    T.truthy(saved_at, "saved while the pen hovered")
    T.truthy(saved_at < 35, "within the 30 seconds of a stale save: " .. tostring(saved_at))
    T.truthy(all_on_disk(c))
    close_all()
    Env.check_errors()
end)

os.exit(T.report() and 0 or 1)
