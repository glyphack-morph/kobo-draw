--[[
Smoke test of Send notes before sleep (sleep_send.lua and
KoboDraw:send_before_sleep): the real main.lua with the stand-ins of
tests/smoke_env.lua, a counting Suspend handler, and a fake hub behind the
real sync client. Run on its own:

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
    at_sleep = { sent = conn.sent, top = Env.top(), clock = Env.clock }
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
local hub = Fakes.hub(conn, { sums = true })

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Ink = require("kobodraw.ink")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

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

T.case("on, the notes go first, then the device sleeps; with nothing new it only compares", function()
    settings:set("send_before_sleep", true)
    local widgets = #Env.widgets
    T.eq(go_to_sleep(), 1)
    T.truthy(at_sleep.sent:find(a.id, 1, true), "sent by the time it sleeps")
    T.eq(#Env.widgets, widgets + 1)
    T.eq(Env.widgets[#Env.widgets].text, "Sending 1 note to Test Mac...")
    T.eq(at_sleep.top, nil, "the message is gone when the sleep screen comes")
    hub.notes = {}
    T.eq(go_to_sleep(), 1, "it asks the Mac")
    T.same(hub.notes, {}, "nothing new")
    T.eq(#Env.widgets, widgets + 1, "nothing shown")
    T.eq(shared.sync.state, "off", "nothing stays connected")
    local b = note("B")
    T.eq(go_to_sleep(), 1)
    T.same(hub.notes, { b.id })
end)

T.case("nothing changed on the tablet: a sleep brings an edit made on the Mac to the tablet", function()
    hub.notes = {}
    -- The hub's copy has one more element and the same time of its own.
    local doc = store:load(a.id):to_table()
    local mac = Ink.note_from_table(codec.decode(codec.encode(doc)))
    mac:put_remote(X.box("mac1", "rectangle", "#1e1e1e", 2, 0, 0, 50, 50, 1, 1762700000000))
    for _, k in ipairs(hub.known) do
        if k.id == a.id then k.sum = mac:sum() end
    end
    hub.answer = function(id)
        if id == a.id then
            return hub.line("note", { note = mac:to_table() }), mac:to_table()
        end
    end
    T.eq(go_to_sleep(), 1)
    hub.answer = nil
    T.same(hub.notes, { a.id })
    T.truthy(store:load(a.id).by_id.mac1, "on the tablet before it sleeps")
end)

T.case("a failed or cut short sending is tried again at the next sleep", function()
    local c = note("C")
    hub.on_line = function(msg) if msg.t == "note" then conn.recv_error = "closed" end end
    T.eq(go_to_sleep(), 1, "the link broke")
    conn.recv_error, hub.on_line = nil, nil
    refused = true
    T.eq(go_to_sleep(), 1, "nothing answers")
    refused = false
    -- The hub takes the note and says nothing more.
    for i, k in ipairs(hub.known) do
        if k.id == c.id then table.remove(hub.known, i) break end
    end
    hub.on_line = function(msg) if msg.t == "note" then hub.mute = true end end
    local from = Env.clock
    go_to_sleep(true)
    T.near(at_sleep.clock - from, 10.3, 0.2, "at most 10 seconds, and KOReader's turn")
    hub.mute, hub.on_line, hub.notes = nil, nil, {}
    for i, k in ipairs(hub.known) do
        if k.id == c.id then table.remove(hub.known, i) break end
    end
    T.eq(go_to_sleep(), 1)
    T.same(hub.notes, { c.id })
end)

T.case("with Wi-Fi off there is no connection and no question", function()
    note("D")
    NetworkMgr.wifi = false
    local asked = NetworkMgr.runWhenConnected
    NetworkMgr.runWhenConnected = function() error("Wi-Fi asked for") end
    T.eq(go_to_sleep(), 0)
    NetworkMgr.wifi, NetworkMgr.runWhenConnected = true, asked
end)

-- The passes KOReader's loop gives the client while a note is open.
local function pump(n)
    for _ = 1, n do
        for z in pairs(UIManager.zmq) do z:waitEvent() end
        Env.advance(0.05)
    end
end

T.case("with a note open a sleep syncs on its connection, and brings the Mac's changes into the note", function()
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    Env.stroke({ 100, 100, 150, 130, 200, 100 })
    pump(20)
    T.eq(shared.sync.state, "ready")
    local id = c.note.id
    local undo = c.note:can_undo()
    -- Changed on the Mac, and the line that said so got lost.
    local mac = Ink.note_from_table(codec.decode(codec.encode(c.note:to_table())))
    mac:put_remote(X.box("mac2", "rectangle", "#1e1e1e", 2, 60, 200, 50, 50, 1, 1762700000000))
    for _, k in ipairs(hub.known) do
        if k.id == id then k.sum = mac:sum() end
    end
    hub.answer = function(one)
        if one == id then
            return hub.line("note", { note = mac:to_table() }), mac:to_table()
        end
    end
    hub.notes = {}
    -- The pen lifted just now: the screen must not wait under it.
    c.pen.last_seen = Env.clock
    T.eq(go_to_sleep(), 0)
    T.same(hub.notes, {})
    Env.advance(2)
    local opened = tcp_mod.opened
    T.eq(go_to_sleep(), 0, "no second connection")
    hub.answer = nil
    T.eq(tcp_mod.opened, opened)
    T.truthy(hub.notes[1] == id, "the open note")
    T.eq(shared.sync.state, "ready", "the note stays connected")
    T.truthy(c.note.by_id.mac2, "in the open note")
    T.eq(#c.note.elements, 2, "beside the stroke")
    T.eq(c.note:can_undo(), undo, "no undo step")
    Env.advance(3)
    T.truthy(store:load(id).by_id.mac2, "saved")
    UIManager:close(c)
    Env.tick()
    while Env.top() do UIManager:close(Env.top()) end
    T.eq(shared.sync.live_note(id), nil, "the closed canvas holds nothing any more")
    pump(5)
    T.eq(shared.sync.state, "off", "compared once more, then closed")
    -- The next sleep reads the notes from their files.
    hub.notes = {}
    T.eq(go_to_sleep(), 1)
    T.eq(#hub.notes, 0)
    Env.check_errors()
end)

T.case("Sync notes now, sleep and opening a note put the same lines on the wire for the same notes", function()
    local ids = {}
    for i, s in ipairs(store:list()) do ids[i] = s.id end
    T.truthy(#ids >= 3)
    -- What the hub hears when it holds nothing: the notes, and hellos.
    local function wire(run)
        for i = #hub.known, 1, -1 do hub.known[i] = nil end
        hub.heard = {}
        run()
        local out = {}
        for _, msg in ipairs(hub.heard) do
            if msg.t == "note" then
                out[#out + 1] = codec.encode(msg.note.elements) .. msg.note.kobodraw.id .. msg.note.kobodraw.updated
            elseif msg.t ~= "hello" then
                -- What an open note adds: that it is open, its view and the screen.
                T.truthy(msg.t == "active" or msg.t == "view" or msg.t == "screen", msg.t)
            end
        end
        return out
    end
    local sleep = wire(go_to_sleep)
    T.eq(#sleep, #ids)
    T.same(wire(function()
        plugin:sync_notes()
        Env.tick()
        while Env.top() do UIManager:close(Env.top()) end
    end), sleep, "Sync notes now")
    T.same(wire(function()
        plugin:open_note(store:list()[1].id)
        Env.tick()
        pump(20)
        UIManager:close(Canvas.current())
        Env.tick()
        while Env.top() do UIManager:close(Env.top()) end
    end), sleep, "opening a note")
end)

-- KOReader's main loop (UIManager:handleInput) for `sec` seconds without
-- input: it sleeps until the next task, and at most 50 ms while a message
-- queue is there. Returns how often it woke.
local function loop(sec)
    local stop, wakes = Env.clock + sec, 0
    while Env.clock < stop do
        wakes = wakes + 1
        Env.run_due()
        local deadline = next(UIManager.zmq) and Env.clock + 0.05 or stop
        for _, task in ipairs(Env.tasks) do deadline = math.min(deadline, task.at) end
        for z in pairs(UIManager.zmq) do z:waitEvent() end
        Env.clock = math.min(math.max(deadline, Env.clock), stop)
    end
    return wakes
end

T.case("with a note open the loop wakes for the Mac only while there is a connection, and each way back connects", function()
    local sync = shared.sync
    NetworkMgr.wifi = false
    Env.advance(2)
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    loop(5)
    local function rests(why, most)
        local wakes = loop(60)
        T.truthy(wakes < (most or 75), why .. ": woke " .. wakes .. " times in a minute")
        T.truthy(sync.state ~= "ready", why)
    end
    local function connects(within, why)
        loop(within)
        T.eq(sync.state, "ready", why)
        T.truthy(loop(1) >= 20, why .. ": and the Mac is heard")
    end
    local function wifi_off()
        NetworkMgr.wifi = false
        c:onNetworkDisconnected()
        loop(1)
        rests("Wi-Fi off")
    end
    rests("Wi-Fi off from the start")
    NetworkMgr.wifi = true
    c:onNetworkConnected()
    connects(0.3, "KOReader says Wi-Fi is there")
    wifi_off()
    NetworkMgr.wifi = true
    connects(1.5, "nobody says that Wi-Fi is there")
    c:onResume()
    connects(0.3, "after a wake")
    wifi_off()
    NetworkMgr.wifi = true
    c:onResume()
    connects(0.3, "after a wake that brought Wi-Fi back")
    -- The Mac goes to sleep.
    refused, conn.recv_error = true, "closed"
    loop(5)
    conn.recv_error = nil
    -- An attempt each 10 seconds, with the passes of the second it is in.
    rests("nobody answers", 240)
    c:sync_now()
    loop(0.3)
    rests("nobody answers a tap either", 240)
    refused = false
    connects(12, "the Mac is back")
    sync:hold()
    loop(1)
    rests("while pairing")
    sync:release()
    connects(0.3, "after pairing")
    sync:_block("cert_changed")
    rests("stopped")
    c:sync_now()
    connects(0.3, "a tap on the sync cell")
    c:detach_sync()
    c:attach_sync()
    connects(0.3, "the note told to the Mac again (Canvas:sync_page_note)")
    -- An answer of the network brings the next attempt.
    refused, conn.recv_error = true, "closed"
    loop(30)
    conn.recv_error, refused = nil, false
    local pick = require("kobodraw.discovery").pick_reconnect
    require("kobodraw.discovery").pick_reconnect = function()
        return { ip = Fakes.HOST }, shared.macs:at_host(Fakes.HOST)
    end
    sync:_on_found({})
    require("kobodraw.discovery").pick_reconnect = pick
    connects(1.5, "the Mac was found")
    UIManager:close(c)
    Env.tick()
    while Env.top() do UIManager:close(Env.top()) end
    loop(1)
    T.eq(sync.state, "off")
    sync:pairings_changed()
    T.eq(next(UIManager.zmq), nil)
    Env.advance(5)
    T.eq(#Env.tasks, 0, "nothing runs on")
    Env.check_errors()
end)

T.case("a note file another program put in the folder is found after a sleep, a sync, in the notes list and in a new session", function()
    local Store, Event = require("kobodraw.store"), require("ui/event")
    local book = { title = "Dune", authors = {}, file = "/b/dune.epub", id = "md5-dune" }
    local function new_store(dir)
        return Store.new{ dir = dir, list_dir = store.list_dir, make_dir = store.make_dir, clock = store.clock,
            modified = store.modified }
    end
    local elsewhere, n = new_store(store.dir .. "/elsewhere"), 0
    local function put_in()
        n = n + 1
        local page = assert(elsewhere:new_page(1762800000 + n, book, { n = n, w = 600, h = 800 }))
        page:put_remote(X.box("r" .. n, "rectangle", "#1e1e1e", 2, 0, 0, 50, 50, 1, 1762700000000))
        assert(elsewhere:save(page))
        assert(os.rename(elsewhere:path(page.id), store:path(page.id)))
        return page.id
    end
    local function found(how, run)
        T.eq(store:find_page(book, n + 1), nil)
        local id = put_in()
        T.eq(store:find_page(book, n), nil, "nobody looks at the folder for each page")
        run()
        while Env.top() do UIManager:close(Env.top()) end
        T.eq(store:find_page(book, n), id, how)
    end
    found("after a sleep", function() plugin:handleEvent(Event:new("Resume")) end)
    found("after a sync", function()
        plugin:sync_notes()
        Env.tick()
    end)
    found("in the notes list", function()
        plugin:show_browser()
        Env.tick()
    end)
    -- USB mode ends the session: the index is on disk by then, so a note
    -- that another program saves without its block is still the page's.
    local own = assert(store:new_page(1762900000, book, { n = 90, w = 600, h = 800 }))
    assert(store:save(own))
    first:handleEvent(Event:new("CloseWidget"))
    local t = codec.decode(store:read_raw(own.id))
    t.kobodraw = nil
    assert(Store.write_atomic(store:path(own.id), codec.encode(t)))
    local id, new = put_in(), new_store(store.dir)
    T.eq(new:find_page(book, n), id, "in a new session")
    T.eq(new:find_page(book, 90), own.id)
    for _, one in ipairs(new:book_page_ids(book)) do new:delete(one) end
    store:list()
end)

T.case("a fault in the sending, or before it, still sleeps once", function()
    local next_note = store.read_next
    store.read_next = function() error("a fault") end
    go_to_sleep()
    store.read_next = next_note
    T.eq(shared.sync.state, "off")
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
