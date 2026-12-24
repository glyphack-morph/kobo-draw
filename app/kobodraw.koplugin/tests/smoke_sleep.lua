--[[
Smoke test of Send notes before sleep (sleep_send.lua and
KoboDraw:send_before_sleep): the real main.lua with the stand-ins of
tests/smoke_env.lua, a counting Suspend handler, and a fake hub behind the
real sending (SyncClient.push_notes). Run on its own:

  luajit tests/smoke_sleep.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 300, h = 400 }

local T = require("helper")
T.file("smoke_sleep.lua")

local Fakes = require("fakes")
local UIManager, Device, NetworkMgr = Env.UIManager, Env.Device, Env.NetworkMgr
local handlers = UIManager.event_handlers

-- KOReader's handler: counts, and notes what was sent and shown by then.
local sleeps, at_sleep = 0, nil
local tcp_mod, conn
local function koreader_sleeps()
    sleeps = sleeps + 1
    at_sleep = { sent = conn.sent, top = Env.top() }
end
handlers.Suspend = koreader_sleeps
-- KOReader's button (device/kobo/device.lua, setEventHandlers).
UIManager.poweroff_action = function() error("powered off") end
local function press() UIManager:scheduleIn(2, UIManager.poweroff_action) end
local function let_go()
    UIManager:unschedule(UIManager.poweroff_action)
    handlers.Suspend()
end

-- The hub: whether nothing listens, and the seconds a connection takes.
local refused, takes = false, 0
local socket = require("socket")
tcp_mod, conn = Fakes.socket({ refuse = function()
    Env.clock = Env.clock + takes
    return refused
end })
socket.tcp, socket.select = tcp_mod.tcp, tcp_mod.select

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local SyncClient = require("kobodraw.sync")

local first = KoboDraw:new{}
local wrapped = handlers.Suspend
local plugin = KoboDraw:new{}
local shared = plugin.shared
local store, settings = shared.store, shared.settings
shared.net.ssl = Fakes.ssl()
shared.macs:add(Fakes.pairing())
plugin:use_hub(Fakes.HOST)

local function note(name)
    local n = assert(store:create(1762700000 + Env.clock))
    n.name = name
    assert(store:save(n))
    return n
end

-- What the hub answers next: its welcome, then an ack for each note.
local function hub_answers(...)
    conn.sent, conn.inbox = "", '{"t":"welcome","proto":3,"known":[]}\n'
    for _, n in ipairs({ ... }) do
        conn.inbox = conn.inbox .. '{"t":"ack","note":"' .. n.id .. '","updated":1}\n'
    end
end

-- One sleep. Returns how many connections it made. `turn`: it is expected
-- to wait for a turn of KOReader's loop.
local function go_to_sleep(turn)
    local opened, slept, shown = tcp_mod.opened, sleeps, #UIManager._window_stack
    handlers.Suspend()
    if turn then
        T.eq(sleeps, slept, "KOReader reads its input first")
        Env.advance(0.3)
    end
    T.eq(sleeps, slept + 1, "the device sleeps, once")
    Env.advance(30)
    T.eq(sleeps, slept + 1, "and not again")
    T.eq(#UIManager._window_stack, shown, "no message left")
    return tcp_mod.opened - opened
end

local a = note("A")

T.case("two instances put one handler in front of KOReader's", function()
    T.truthy(wrapped ~= koreader_sleeps, "in front")
    T.eq(handlers.Suspend, wrapped, "once")
    T.truthy(first ~= plugin)
end)

T.case("off, as from the start, sleep sends nothing", function()
    NetworkMgr.wifi = true
    T.eq(settings:get("send_before_sleep"), false)
    T.eq(go_to_sleep(), 0)
end)

T.case("on, the notes go first, then the device sleeps; with nothing new there is no connection", function()
    settings:set("send_before_sleep", true)
    hub_answers(a)
    local widgets = #Env.widgets
    T.eq(go_to_sleep(), 1)
    T.truthy(at_sleep.sent:find(a.id, 1, true), "sent by the time it sleeps")
    T.eq(#Env.widgets, widgets + 1)
    T.eq(Env.widgets[#Env.widgets].text, "Sending 1 note to Test Mac...")
    T.eq(at_sleep.top, nil, "the message is gone when the sleep screen comes")
    T.eq(go_to_sleep(), 0, "nothing new")
    T.eq(#Env.widgets, widgets + 1, "nothing shown")
    -- A change is new again; so is a Mac paired again, whose hub may have
    -- lost its notes.
    local b = note("B")
    hub_answers(b, a)
    T.eq(go_to_sleep(), 1)
    T.eq(go_to_sleep(), 0)
    shared.macs:add(Fakes.pairing())
    hub_answers(b, a)
    T.eq(go_to_sleep(), 1)
end)

T.case("a failed or cut short sending is tried again at the next sleep", function()
    local c = note("C")
    conn.sent, conn.inbox = "", '{"t":"welcome","proto":3,"known":[]}\n'
    T.eq(go_to_sleep(), 1, "the link broke")
    refused = true
    T.eq(go_to_sleep(), 1, "nothing answers")
    refused = false
    local push = SyncClient.push_notes
    local limit
    SyncClient.push_notes = function(o)
        limit = o.limit
        return { ok = false, kind = "time", sent = 1, total = 3 }
    end
    go_to_sleep()
    T.eq(limit, 10)
    SyncClient.push_notes = push
    hub_answers(c, a, a)
    T.eq(go_to_sleep(), 1)
end)

T.case("with Wi-Fi off, or a note open, there is no connection and no question", function()
    note("D")
    NetworkMgr.wifi = false
    local asked = NetworkMgr.runWhenConnected
    NetworkMgr.runWhenConnected = function() error("Wi-Fi asked for") end
    T.eq(go_to_sleep(), 0)
    NetworkMgr.wifi, NetworkMgr.runWhenConnected = true, asked
    local push, pushed = SyncClient.push_notes, false
    SyncClient.push_notes = function() pushed = true end
    plugin:new_note()
    Env.tick()
    handlers.Suspend()
    T.falsy(pushed, "the open note has its own connection")
    SyncClient.push_notes = push
    UIManager:close(Canvas.current())
    Env.tick()
    while Env.top() do UIManager:close(Env.top()) end
end)

T.case("a fault in the sending, or before it, still sleeps once", function()
    local push = SyncClient.push_notes
    SyncClient.push_notes = function() error("a fault") end
    go_to_sleep()
    T.eq(shared.sync.held, false)
    SyncClient.push_notes = push
    local send = plugin.send_quietly
    plugin.send_quietly = function() error("another fault") end
    go_to_sleep()
    plugin.send_quietly = send
    T.eq(#Env.errors, 2, "both logged")
    Env.errors = {}
end)

T.case("a device that sleeps already only goes back to sleep", function()
    Device.screen_saver_mode = true
    T.eq(go_to_sleep(), 0)
    Device.screen_saver_mode = nil
end)

T.case("after a wait KOReader reads its input first: a press meanwhile does not wake the device or turn it off", function()
    refused, takes = true, 2
    T.eq(go_to_sleep(true), 1)
    -- Pressed and let go during the wait.
    local slept = sleeps
    handlers.Suspend()
    press()
    let_go()
    T.eq(sleeps, slept, "still the same sleep")
    Env.advance(30)
    T.eq(sleeps, slept + 1)
    -- Still held after the turn: sleeps when it is let go.
    handlers.Suspend()
    press()
    Env.advance(5)
    T.eq(sleeps, slept + 1, "waits for the button")
    let_go()
    T.eq(sleeps, slept + 2)
    Env.advance(30)
    T.eq(sleeps, slept + 2)
    -- Never let go.
    handlers.Suspend()
    press()
    Env.advance(11)
    T.eq(sleeps, slept + 3)
    Env.check_errors()
end)

T.case("with the cover closed it sleeps at once after the wait, so an opened cover wakes it", function()
    Device.is_cover_closed = true
    T.eq(go_to_sleep(false), 1)
    Device.is_cover_closed = nil
    refused, takes = false, 0
end)

T.case("a handler another plugin put in front later stays there", function()
    local calls = 0
    local ours = handlers.Suspend
    handlers.Suspend = function() calls = calls + 1 ours() end
    local theirs = handlers.Suspend
    local newest = KoboDraw:new{}
    T.eq(handlers.Suspend, theirs)
    local asked = 0
    newest.send_quietly = function() asked = asked + 1 end
    go_to_sleep()
    T.eq(calls, 1)
    T.eq(asked, 1, "the newest instance sends")
end)

Env.done = true
os.exit(T.report() and 0 or 1)
