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
local Store = require("kobodraw.store")
local codec = require("kobodraw.jsoncodec")

local plugin = KoboDraw:new{}
local store = plugin.shared.store

local function canvas()
    return Canvas.current()
end

-- True while the note has a file of changes beside its file.
local function has_changes(c)
    local f = io.open(store:changes_path(c.note.id), "rb")
    return f ~= nil and f:close()
end

-- Whether each element of the open note is among `elements`.
local function holds(elements, c)
    local saved = {}
    for _, el in ipairs(elements) do
        saved[el.id] = true
    end
    for _, el in ipairs(c.note.elements) do
        if not saved[el.id] then
            return false, el.id .. " is not on disk"
        end
    end
    return true
end

-- Whether the note's file, as another program reads it, holds all of the
-- open note, with no file of changes beside it.
local function all_on_disk(c)
    if has_changes(c) then
        return false, "changes beside the note file"
    end
    return holds(codec.decode(store:read_raw(c.note.id)).elements, c)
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

-- Runs fn and returns how often a note was written to disk meanwhile.
local function saves(fn)
    local n = 0
    for _, name in ipairs({ "save", "save_changes" }) do
        store[name] = function(...)
            n = n + 1
            return Store[name](...)
        end
    end
    fn()
    store.save, store.save_changes = nil, nil
    return n
end

T.case("a pause of the pen writes only what changed; whatever else saves leaves the note file whole and alone", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local y, synced = 100, 0
    local ffi_util = require("ffi/util")
    ffi_util.fsyncOpenedFile = function() synced = synced + 1 end
    local function write_on()
        local before = store:read_raw(c.note.id)
        y, synced = y + 20, 0
        Env.stroke({ 100, y, 150, y + 5, 200, y })
        Env.advance(3)
        T.falsy(c.autosaver.dirty, "saved")
        T.eq(synced, 1, "synced to storage")
        T.truthy(has_changes(c), "to the file of changes")
        T.truthy(store:read_raw(c.note.id) == before, "and not to the note file")
    end
    local function send(name)
        return function() Env.UIManager:broadcastEvent(Event:new(name)) end
    end
    for label, save in pairs({
        ["USB mode, restart, KOReader's timer"] = send("FlushSettings"),
        ["sleep"] = send("Suspend"),
        ["the notes are sent"] = function() T.truthy(c:finish_notes()) end,
        ["KOReader's menu"] = function() c:open_koreader_ui(function() end) end,
        ["a text is typed"] = function()
            c:open_text_dialog(10, 10)
            Env.UIManager:close(Env.top())
        end,
    }) do
        write_on()
        write_on()
        save()
        T.truthy(all_on_disk(c), label)
    end
    write_on()
    power_off()
    ffi_util.fsyncOpenedFile = nil
    T.truthy(all_on_disk(c), "power off")
    close_all()
    Env.check_errors()
end)

T.case("KOReader dies while the owner writes: the next session has all of it, and so has a canvas that goes on", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    Env.stroke({ 100, 200, 150, 220 })
    Env.advance(3)
    Env.stroke({ 100, 300, 150, 320 })
    Env.advance(3)
    T.truthy(has_changes(c))
    local later = Store.new{ dir = store.dir, list_dir = store.list_dir, clock = store.clock, modified = store.modified }
    T.truthy(holds(assert(later:load(c.note.id)).elements, c))
    T.truthy(all_on_disk(c), "its first look made the note file whole")
    Env.stroke({ 100, 400, 150, 420 })
    Env.advance(3)
    T.truthy(holds(assert(store:load(c.note.id)).elements, c))
    close_all()
    T.truthy(all_on_disk(c))
    Env.check_errors()
end)

T.case("the first stroke after a quiet minute is not saved under the pen", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    Env.stroke({ 100, 200, 150, 220 })
    Env.advance(60)
    T.falsy(c.autosaver.dirty, "nothing waits to be saved")
    T.eq(saves(function()
        Env.stroke({ 200, 300, 240, 320, 280, 300 }, { after = 0.05 })
        for _ = 1, 50 do
            Env.advance(0.1)
            Env.pen_sample(300, 320, 0)
        end
    end), 0, "saves as the pen lifts and hovers on")
    close_all()
    T.truthy(all_on_disk(c))
    Env.check_errors()
end)

T.case("a pan, a zoom and a page key write nothing, and the view is kept", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    Env.stroke({ 100, 200, 150, 220 })
    -- Past the whole save after a long rest of the pen.
    Env.advance(40)
    T.truthy(all_on_disk(c))
    T.eq(saves(function()
        c:onTouch()
        for i = 1, 5 do
            Env.advance(0.05)
            c:onPan(nil, { relative = { x = 10 * i, y = 20 * i } })
        end
        c:onPanRelease()
        c:zoom_by(1.25)
        c:onPageKeyFwd()
        Env.advance(40)
    end), 0, "saves for a moved view")
    T.eq(saves(function() Env.stroke({ 300, 300, 350, 320 }, { after = 0.05 }) end), 0, "nor as the pen lifts")
    local view = c.view:copy()
    close_all()
    local saved = plugin.shared.store:load(c.note.id).view
    T.near(saved.x, view.x, 0.01)
    T.near(saved.y, view.y, 0.01)
    T.near(saved.scale, view.scale, 1e-6)
    Env.check_errors()
end)

T.case("a note left open lets the tablet sleep, and the pen counts as a use of it", function()
    local PluginShare = require("pluginshare")
    plugin:new_note()
    Env.tick()
    T.falsy(PluginShare.pause_auto_suspend, "KOReader's auto suspend goes on")
    local before = Env.hooks.InputEvent or 0
    Env.pen_sample(300, 320, 0)
    T.eq(Env.hooks.InputEvent or 0, before, "not a hover")
    Env.stroke({ 100, 200, 150, 220 })
    Env.stroke({ 200, 200, 250, 220 })
    T.eq(Env.hooks.InputEvent, before + 2, "once for each touch")
    close_all()
    Env.check_errors()
end)

T.case("a pen hovering after a stroke cannot hold off its save for ever", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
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
    T.truthy(has_changes(c), "as what changed")
    T.truthy(holds(assert(store:load(c.note.id)).elements, c))
    close_all()
    T.truthy(all_on_disk(c))
    Env.check_errors()
end)

os.exit(T.report() and 0 or 1)
