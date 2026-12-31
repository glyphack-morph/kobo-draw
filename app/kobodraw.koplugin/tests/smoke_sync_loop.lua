--[[
Smoke test of when the notes go to the Mac and come from it with no canvas
open and nobody asking (sync_loop.lua): the real main.lua over the stand-ins
of tests/smoke_env.lua, with the fake reader of tests/page_reader.lua, whose
page the pen writes on, and a fake hub behind the real sync client. What two
real sides hold after all kinds of use is tested by the hub
(server/internal/hub/together_test.go). Run on its own:

  luajit tests/smoke_sync_loop.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_sync_loop.lua")

local Fakes = require("fakes")
local UIManager, NetworkMgr = Env.UIManager, Env.NetworkMgr

-- The hub: whether nothing listens.
local refused = false
local socket = require("socket")
local tcp_mod, conn = Fakes.socket({ refuse = function() return refused end })
socket.tcp, socket.select = tcp_mod.tcp, tcp_mod.select
local hub = Fakes.hub(conn, { sums = true })

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Ink = require("kobodraw.ink")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")
local PageReader = dofile(tests_dir .. "/page_reader.lua")

local book_file = Env.data_dir .. "/Mechanics.pdf"
io.open(book_file, "wb"):close()
local reader = PageReader.new_reader(Env, { file = book_file, page = 3, title = "Mechanics" })
local view = reader.view
view.view_modules = {}
function view:registerViewModule(name, widget)
    widget.view, widget.ui = self, reader
    self.view_modules[name] = widget
end
function reader:paintTo(bb, x, y)
    for _, m in pairs(view.view_modules) do
        m:paintTo(bb, x, y)
    end
end
Env.ReaderUI.instance = reader
local plugin = KoboDraw:new{ ui = reader }
local shared = plugin.shared
local store, settings, sync = shared.store, shared.settings, shared.sync
settings:set("page_notes", "page")
shared.net.ssl = Fakes.ssl()
shared.macs:add(Fakes.pairing())
plugin:use_hub(Fakes.HOST)
local book = plugin:open_book()
UIManager:show(reader)
plugin:onReaderReady()

-- KOReader's main loop for `sec` seconds, as smoke_sleep.lua runs it: it
-- wakes for the next task, and every 50 ms for a message queue. Returns how
-- often it woke.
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

local function write_on_page(x)
    Env.stroke({ x, 200, x + 50, 240, x + 100, 200 })
end

-- Connections made while `run` runs, and seconds after it.
local function connections(run, sec)
    local before = tcp_mod.opened
    run()
    loop(sec)
    return tcp_mod.opened - before
end

-- Until the comparison of what was just written has begun.
local function until_comparing()
    for _ = 1, 200 do
        if sync.state ~= "off" then return end
        loop(0.05)
    end
    error("nothing compares")
end

local function rests()
    T.eq(sync.state, "off")
    T.eq(next(UIManager.zmq), nil, "the main loop rests")
    T.eq(#Env.tasks, 0, "nothing runs on")
    Env.check_errors()
end

local function page_note()
    return store:load(store:book_pages(book)[3].id)
end

loop(10)

T.case("ink on a book's page goes to the Mac by itself, on one connection that closes again", function()
    NetworkMgr.wifi = true
    hub.notes = {}
    T.eq(connections(function()
        for i = 0, 3 do
            write_on_page(100 + 20 * i)
            loop(1)
        end
    end, 10), 1, "a line of writing is one connection")
    T.same(hub.notes, { page_note().id })
    T.eq(#page_note().elements, 4)
    rests()
end)

T.case("a page left alone makes no connection, and Wi-Fi is never turned on", function()
    T.eq(connections(function() end, 300), 0)
    NetworkMgr.wifi = false
    local ask = NetworkMgr.runWhenConnected
    NetworkMgr.runWhenConnected = function() error("Wi-Fi asked for") end
    T.eq(connections(function() write_on_page(120) end, 300), 0)
    NetworkMgr.runWhenConnected = ask
    rests()
end)

T.case("Wi-Fi that comes on sends what was written without it", function()
    hub.notes = {}
    NetworkMgr.wifi = true
    T.eq(connections(function() plugin:onNetworkConnected() end, 10), 1)
    T.same(hub.notes, { page_note().id })
    rests()
end)

T.case("Wi-Fi that was gone for a moment, with nobody saying that it is back", function()
    hub.notes = {}
    NetworkMgr.wifi = false
    T.eq(connections(function() write_on_page(130) end, 8), 0)
    NetworkMgr.wifi = true
    T.eq(connections(function() end, 15), 1)
    T.same(hub.notes, { page_note().id })
    rests()
end)

T.case("a book that opens gets what changed on the Mac, and its page is painted anew", function()
    local id = page_note().id
    local mac = Ink.note_from_table(codec.decode(codec.encode(page_note():to_table())))
    mac:put_remote(X.box("mac1", "rectangle", "#1e1e1e", 2, 0, 0, 50, 50, 1, 1762700000000))
    for _, k in ipairs(hub.known) do
        if k.id == id then k.sum = mac:sum() end
    end
    hub.answer = function() return hub.line("note", { note = mac:to_table() }), mac:to_table() end
    local set_dirty, painted = UIManager.setDirty, 0
    function UIManager:setDirty(widget, ...)
        painted = painted + (widget == "all" and 1 or 0)
        return set_dirty(self, widget, ...)
    end
    local n = connections(function() plugin:onReaderReady() end, 10)
    UIManager.setDirty, hub.answer = set_dirty, nil
    T.eq(n, 1)
    T.truthy(page_note().by_id.mac1, "the Mac's change is here")
    T.truthy(painted >= 1, "and on the page")
    rests()
end)

T.case("a Mac that does not answer is tried again after 10, 30 and 90 seconds, then at the next change", function()
    refused = true
    T.eq(connections(function() write_on_page(140) end, 6), 1)
    T.eq(connections(function() end, 10), 1)
    T.eq(connections(function() end, 32), 1)
    T.eq(connections(function() end, 92), 1)
    T.eq(connections(function() end, 600), 0, "enough")
    rests()
    refused, hub.notes = false, {}
    T.eq(connections(function() write_on_page(160) end, 10), 1)
    T.same(hub.notes, { page_note().id })
    rests()
end)

T.case("the pen comes first: nothing connects while it writes", function()
    local before = tcp_mod.opened
    write_on_page(180)
    for _ = 1, 10 do
        loop(0.9)
        write_on_page(180)
    end
    T.eq(tcp_mod.opened, before)
    loop(10)
    T.eq(tcp_mod.opened, before + 1)
    rests()
end)

T.case("Sync notes now while the notes are compared already goes on with that connection and says what came of it", function()
    write_on_page(200)
    local before = tcp_mod.opened
    until_comparing()
    hub.notes = {}
    plugin:sync_notes()
    Env.tick()
    T.truthy(Env.top().text, "it says how it went")
    while Env.top() ~= reader do UIManager:close(Env.top()) end
    loop(10)
    T.eq(tcp_mod.opened, before + 1)
    T.same(hub.notes, { page_note().id })
    rests()
end)

T.case("Sync notes now waits for the pen alone, not for what goes on only when the screen is free again", function()
    plugin:new_note()
    loop(5)
    local c = Canvas.current()
    c.moving = function() return true end
    local from = Env.clock
    plugin:sync_notes()
    T.truthy(Env.top().text:find("hold the same notes", 1, true), Env.top().text)
    T.truthy(Env.clock - from < 2, "at once")
    while Env.top() ~= c do UIManager:close(Env.top()) end
    UIManager:close(c)
    loop(5)
    rests()
end)

T.case("a canvas that opens while the notes are compared stays connected on that connection", function()
    write_on_page(220)
    local before = tcp_mod.opened
    until_comparing()
    plugin:new_note()
    loop(5)
    T.eq(sync.state, "ready")
    T.eq(tcp_mod.opened, before + 1)
    UIManager:close(Canvas.current())
    loop(5)
    rests()
end)

T.case("a canvas that closes right after a stroke: the notes are compared once more, on the connection it had", function()
    plugin:new_note()
    loop(5)
    local c = Canvas.current()
    local id, hellos, before = c.note.id, hub.hellos, tcp_mod.opened
    Env.stroke({ 100, 100, 150, 130, 200, 100 })
    UIManager:close(c)
    hub.notes = {}
    loop(5)
    T.eq(tcp_mod.opened, before, "the same connection")
    T.truthy(hub.hellos > hellos, "asked again")
    T.same(hub.notes, { id }, "this hub took no line, so the note goes whole")
    rests()
    -- The connection was dead already.
    plugin:open_note(id)
    loop(5)
    c = Canvas.current()
    Env.stroke({ 100, 200, 150, 230, 200, 200 })
    conn.recv_error = "closed"
    UIManager:close(c)
    hub.notes = {}
    loop(0.2)
    conn.recv_error = nil
    loop(20)
    T.same(hub.notes, { id }, "on a new one")
    rests()
end)

T.case("a canvas that closes before the notes were compared: they are compared once, not twice", function()
    plugin:new_note()
    Env.stroke({ 100, 100, 150, 130, 200, 100 })
    local c = Canvas.current()
    hub.notes = {}
    -- The pen stays near until the canvas closes.
    for _ = 1, 40 do
        c.pen.last_seen = Env.clock
        loop(0.05)
    end
    T.truthy(sync.welcome, "the Mac's list waits for the pen")
    UIManager:close(c)
    loop(5)
    T.same(hub.notes, { c.note.id })
    rests()
end)

T.case("notes that go on changing while they are compared are looked at again a little later", function()
    local note = page_note()
    local changes = 0
    hub.on_line = function(msg)
        if msg.t == "hello" and sync.state == "ready" and changes < 2 then
            changes = changes + 1
            note = page_note()
            note:touch(note.updated + 1)
            assert(store:save(note))
            sync:send_saved(note.id)
        end
    end
    write_on_page(100)
    loop(30)
    hub.on_line = nil
    T.eq(changes, 2)
    for _, k in ipairs(hub.known) do
        if k.id == note.id then T.eq(k.updated, note.updated, "the last change is there") end
    end
    loop(200)
    rests()
end)

T.case("a picture that goes in the background waits for the pen", function()
    local FileSync = require("kobodraw.file_sync")
    local files, went = sync.files, 0
    local open, busy, near = FileSync._open, sync.busy, false
    sync.busy = function() return near end
    -- The pen comes near as the notes were compared.
    sync._compare = function(self)
        getmetatable(self).__index._compare(self)
        near = true
    end
    FileSync._open = function() went = went + 1 return false, { kind = "refused", error = "enough" } end
    assert(store:write_file(page_note().id, "a1", Fakes.png(30, 20)))
    hub.files, hub.need = true, { { note = page_note().id, file = "a1" } }
    plugin:onNetworkConnected()
    until_comparing()
    loop(5)
    T.eq(files:pending(), 1, "there is a picture to send")
    T.eq(went, 0)
    near = false
    loop(5)
    T.eq(went, 1)
    FileSync._open, sync.busy, sync._compare, hub.files, hub.need = open, busy, nil, nil, nil
    loop(200)
    rests()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
