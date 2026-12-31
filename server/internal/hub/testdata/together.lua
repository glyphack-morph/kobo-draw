--[[
The tablet of together_test.go: the real plugin (main.lua) over the
stand-ins of its own tests (smoke_env.lua), with a real socket to a real hub.

  luajit testdata/together.lua <plugin dir> <port> <token> <fingerprint> <unix seconds> <seed>

It reads one JSON command per line, { do = name, ... }, does it as the owner
of the tablet would, and prints one JSON object: made, gone and moved, the
elements the owner drew, took away and moved as "note/id", and for `state`
told, the notes.
Time on the tablet passes only while it does something, SPEED times as fast
as the hub's.
]]
local plugin_dir, port, token, fingerprint, epoch, seed = unpack(arg)
local tests_dir = plugin_dir .. "/tests"
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800, epoch = tonumber(epoch) - 1000,
    seed = tonumber(seed) }

local ffi = require("ffi")
ffi.cdef[[
int socket(int, int, int);
int connect(int, const void *, unsigned);
int close(int);
ssize_t send(int, const void *, size_t, int);
ssize_t recv(int, void *, size_t, int);
int usleep(unsigned);
typedef struct { uint16_t family; uint8_t port[2]; uint8_t ip[4]; char zero[8]; } together_address;
]]
local AF_INET, SOCK_STREAM, DONTWAIT, NOSIGNAL, EAGAIN = 2, 1, 0x40, 0x4000, 11
local SPEED = 25

-- LuaSocket's calls the sync client makes, on a real socket.
local socket = require("socket")
local buffer = ffi.new("char[?]", 65536)
function socket.tcp()
    local conn = { fd = ffi.C.socket(AF_INET, SOCK_STREAM, 0) }
    function conn:settimeout() end
    function conn:connect(_, to)
        local a = ffi.new("together_address", { AF_INET, { math.floor(to / 256), to % 256 }, { 127, 0, 0, 1 } })
        self.up = ffi.C.connect(self.fd, a, ffi.sizeof(a)) == 0
        return nil, "timeout"
    end
    function conn:getpeername() return self.up and "127.0.0.1" or nil end
    function conn:close()
        if self.fd >= 0 then
            ffi.C.close(self.fd)
        end
        self.fd = -1
    end
    function conn:send(data, i)
        i = i or 1
        local part = data:sub(i)
        local n = tonumber(ffi.C.send(self.fd, part, #part, DONTWAIT + NOSIGNAL))
        if n == #part then
            return #data
        elseif n < 0 and ffi.errno() ~= EAGAIN then
            return nil, "closed", i - 1
        end
        return nil, self.idle_error or "timeout", i - 1 + math.max(n, 0)
    end
    function conn:receive(size)
        assert(type(size) == "number", "only the main loop's reads")
        local n = tonumber(ffi.C.recv(self.fd, buffer, math.min(size, 65536), DONTWAIT))
        if n > 0 then
            local data = ffi.string(buffer, n)
            if n == size then
                return data
            end
            return nil, self.idle_error or "timeout", data
        end
        return nil, n < 0 and ffi.errno() == EAGAIN and (self.idle_error or "timeout") or "closed", ""
    end
    return conn
end
function socket.select(_, w) return {}, { w[1], [w[1]] = true } end
function socket.sleep(sec)
    Env.clock = Env.clock + sec
    ffi.C.usleep(sec * 1e6)
end

local Fakes = dofile(tests_dir .. "/fakes.lua")
local KoboDraw = dofile(plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Event = require("ui/event")
local SyncClient = require("kobodraw.sync")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")
local PageReader = dofile(tests_dir .. "/page_reader.lua")

-- The reader with a book of 10 pages, as smoke_page_ink.lua has it.
local book_file = Env.data_dir .. "/Mechanics.pdf"
io.open(book_file, "wb"):close()
local reader = PageReader.new_reader(Env, { file = book_file, page = 3, title = "Mechanics" })
reader.view.view_modules = {}
function reader.view:registerViewModule(name, widget)
    widget.view, widget.ui = self, reader
    self.view_modules[name] = widget
end
function reader:paintTo(bb, x, y)
    for _, m in pairs(self.view.view_modules) do
        m:paintTo(bb, x, y)
    end
end
Env.ReaderUI.instance = reader
local plugin = KoboDraw:new{ ui = reader }
reader.kobodraw = plugin
local shared = plugin.shared
local store, sync = shared.store, shared.sync
shared.net.ssl = Fakes.ssl{ fingerprint = fingerprint }
shared.macs:add{ token = token, fingerprint = fingerprint, hub = "Test Mac", host = "127.0.0.1" }
shared.settings:set("hub_port", tonumber(port))
plugin:use_hub("127.0.0.1")
Env.NetworkMgr.wifi = true
Env.UIManager:show(reader)
plugin:onReaderReady()

-- The main loop: a pass of what waits for the network, then a twentieth of a
-- second. While `still`, no line comes or goes.
local still = false
local wait_event = SyncClient.waitEvent
function SyncClient:waitEvent()
    if not still then
        return wait_event(self)
    end
end
local function loop(sec)
    local till = Env.clock + sec
    while Env.clock < till do
        local list = {}
        for z in pairs(Env.UIManager.zmq) do
            list[#list + 1] = z
        end
        for _, z in ipairs(list) do
            z:waitEvent()
        end
        Env.advance(0.05)
        ffi.C.usleep(0.05 / SPEED * 1e6)
    end
end

-- The notes as they are now: those a canvas holds in memory, the others from
-- their files.
local function notes()
    local open, out = {}, {}
    local c = Canvas.current()
    if c then
        open[c.note.id] = c.note
        for _, e in pairs(c.column and c.column.held or {}) do
            if e.note then
                open[e.note.id] = e.note
            end
        end
    end
    for _, s in ipairs(store:list()) do
        out[s.id] = open[s.id] or assert(store:load(s.id))
        open[s.id] = nil
    end
    for id, note in pairs(open) do
        if #note.elements > 0 then
            out[id] = note
        end
    end
    return out
end

local function ids()
    local out = {}
    for id, note in pairs(notes()) do
        for _, el in ipairs(note.elements) do
            out[id .. "/" .. el.id] = true
        end
    end
    return out
end

local function stroke(c, points)
    Env.pen_down(points[1], points[2])
    for i = 3, #points, 2 do
        Env.pen_move(points[i], points[i + 1])
        for z in pairs(Env.UIManager.zmq) do
            z:waitEvent()
            break
        end
    end
    Env.pen_up(points[#points - 1], points[#points])
end

-- Some elements of the canvas's note, picked by the numbers of the command.
local function picked(c, m)
    local out, els = {}, c.note.elements
    for i = 0, m.n - 1 do
        local el = els[(m.k + i * 7) % math.max(#els, 1) + 1]
        if el and not out[el.id] then
            out[el.id], out[#out + 1] = true, el
        end
    end
    return out
end

local Do = {}

function Do.wait(m) loop(m.sec) end

function Do.page(m)
    if not Canvas.current() then
        reader:handleEvent(Event:new("GotoPage", m.n))
        reader.view.state.page = m.n
        plugin:onPageUpdate()
    end
end

function Do.open_page()
    if not Canvas.current() then
        plugin:onKoboDrawPageNotes()
        Env.tick()
    end
end

function Do.new_note()
    if not Canvas.current() then
        plugin:new_note()
        Env.tick()
    end
end

function Do.open_note(m)
    local list = {}
    for _, s in ipairs(store:list()) do
        if not s.page then
            list[#list + 1] = s.id
        end
    end
    table.sort(list)
    if not Canvas.current() and list[1] then
        plugin:open_note(list[m.k % #list + 1])
        Env.tick()
    end
end

function Do.close()
    local c = Canvas.current()
    if c then
        c:onClose()
        Env.tick()
    end
end

-- On the page in the reader or in the open canvas, whichever shows.
function Do.stroke(m)
    stroke(Canvas.current(), m.points)
end

function Do.erase(m)
    local c = Canvas.current()
    if c then
        c:on_button("eraser")
        stroke(c, m.points)
        c:on_button("pen")
    else
        Env.pen_tool = 2
        stroke(nil, m.points)
        Env.pen_tool = 1
        Env.advance(3)
    end
end

function Do.undo()
    local c = Canvas.current()
    if c then c:undo() end
end

function Do.redo()
    local c = Canvas.current()
    if c then c:redo() end
end

function Do.delete(m)
    local c = Canvas.current()
    local list = c and {}
    for _, el in ipairs(c and picked(c, m) or {}) do
        list[#list + 1] = el.id
    end
    if list and list[1] then
        c:select(list)
        c:delete_selection()
    end
end

function Do.move(m)
    local c = Canvas.current()
    local changed, moved = {}, {}
    for i, el in ipairs(c and picked(c, m) or {}) do
        changed[i] = { old = el, new = X.moved(el, m.dx, m.dy, c.note:now_ms()) }
        moved[i] = c.note.id .. "/" .. el.id
    end
    if changed[1] then
        c:replace_elements(changed)
    end
    return moved
end

function Do.wifi(m)
    Env.NetworkMgr.wifi = m.on
    for _, w in ipairs({ Canvas.current() or plugin, Canvas.current() and plugin }) do
        local fn = w[m.on and "onNetworkConnected" or "onNetworkDisconnected"]
        if fn then
            fn(w)
        end
    end
end

function Do.sleep()
    local list = { Canvas.current() or plugin, Canvas.current() and plugin }
    for _, w in ipairs(list) do
        if w.onSuspend then w:onSuspend() end
    end
    Env.clock = Env.clock + 600
    for _, w in ipairs(list) do
        if w.onResume then w:onResume() end
    end
end

-- Sync notes now; its message is read and closed.
function Do.sync()
    local stack = Env.UIManager._window_stack
    local windows = #stack
    plugin:sync_notes()
    while #stack > windows do
        Env.UIManager:close(Env.top())
    end
end

function Do.state()
    local out = {}
    for id, note in pairs(notes()) do
        local els = {}
        for i, el in ipairs(note.elements) do
            els[i] = string.format("%s:%.0f", el.id, el.updated or 0)
        end
        out[#out + 1] = { id = id, sum = note:sum(), updated = note.updated, name = note.name, els = codec.array(els) }
    end
    return nil, out
end

-- What is drawn is drawn while lines come and go; the rest is done between two
-- passes of the main loop, so all that goes meanwhile went by the owner's hand.
local STREAMED = { wait = true, stroke = true, sync = true }

for line in io.lines() do
    local m = assert(codec.decode(line))
    local streamed = STREAMED[m["do"]]
    local before = ids()
    still = not streamed
    local moved, told = Do[m["do"]](m)
    still = false
    local after, made, gone = ids(), {}, {}
    for id in pairs(after) do
        if not before[id] then
            made[#made + 1] = id
        end
    end
    for id in pairs(before) do
        if not after[id] and not streamed then
            gone[#gone + 1] = id
        end
    end
    local errors = table.concat(Env.errors, "\n")
    Env.errors = {}
    local reply = { made = codec.array(made), gone = codec.array(gone), moved = codec.array(moved or {}), told = told,
        status = sync.state, open = Canvas.current() and Canvas.current().note.id, errors = errors }
    io.write(codec.encode(codec.object(reply)), "\n")
    io.flush()
end
os.exit(0)
