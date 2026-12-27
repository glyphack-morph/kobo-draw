--[[
Fake LuaSocket and LuaSec for the sync, TLS and pairing tests.

Fakes.socket(opts) returns a module and its one connection. The connection
connects after one select, records what is sent in `sent` and hands back
what the test puts in `inbox`. With timeout 0 it acts like a non blocking
socket: receive returns everything waiting as partial data together with
a soft error. With a timeout above 0 it acts like a blocking one:
receive("*l") returns one line and receive(n) exactly n bytes, or nil, an
error and the rest when the inbox runs out.

Fakes.ssl(opts) returns a LuaSec module whose wrap adds a TLS handshake and
a peer certificate to that same connection.
]]

local PairedMacs = require("kobodraw.paired_macs")

local Fakes = {}

Fakes.FINGERPRINT = string.rep("ab", 32)
Fakes.OTHER_FINGERPRINT = string.rep("cd", 32)
Fakes.TOKEN = string.rep("7", 64)
Fakes.HOST = "10.0.0.2"

-- The pairing with the fake hub, made at Fakes.HOST.
function Fakes.pairing()
    return { token = Fakes.TOKEN, fingerprint = Fakes.FINGERPRINT, hub = "Test Mac", host = Fakes.HOST }
end

-- A PairedMacs list holding `entries` (default: the fake hub's pairing).
-- Saves are counted in `saves` and the last saved list kept in `saved`.
function Fakes.macs(entries)
    local macs
    macs = PairedMacs.new(entries or { Fakes.pairing() }, function(list)
        macs.saves = macs.saves + 1
        macs.saved = list
    end)
    macs.saves = 0
    return macs
end

-- opts: refuse (the connect fails; a function(ip) refuses only where it
-- returns true), send_limit (bytes taken per send). The connection keeps
-- the address it was last told to connect to in `peer_ip`, and every
-- address in `connects`.
function Fakes.socket(opts)
    opts = opts or {}
    local conn = { sent = "", inbox = "", closed = false, send_limit = opts.send_limit, reads = {}, connects = {} }
    local mod = { lookups = 0, opened = 0 }
    local function refused(ip)
        if type(opts.refuse) == "function" then
            return opts.refuse(ip)
        end
        return opts.refuse
    end

    function conn:settimeout(t) self.timeout = t end
    function conn:blocking() return self.timeout ~= nil and self.timeout > 0 end
    function conn:connect(ip)
        self.peer_ip = ip
        self.connects[#self.connects + 1] = ip
        if not self:blocking() then
            return nil, "timeout"
        end
        if refused(ip) then
            return nil, "connection refused"
        end
        return 1
    end
    function conn:getpeername()
        if refused(self.peer_ip) then return nil end
        return self.peer_ip or "10.0.0.2"
    end
    function conn:close() self.closed = true end
    function conn:send(buf, i)
        i = i or 1
        if self.wrapped and not self.handshake_done then
            error("data sent before the TLS handshake finished")
        end
        if self.send_error then
            return nil, self.send_error, i - 1
        end
        local chunk = buf:sub(i)
        if self.send_limit and #chunk > self.send_limit then
            chunk = chunk:sub(1, self.send_limit)
            self.sent = self.sent .. chunk
            return nil, self.idle_error or "timeout", i + #chunk - 1
        end
        self.sent = self.sent .. chunk
        return #buf
    end
    function conn:receive(pattern)
        self.reads[#self.reads + 1] = pattern
        if self.recv_error then
            return nil, self.recv_error, ""
        end
        if not self:blocking() then
            local data = self.inbox
            self.inbox = ""
            return nil, self.idle_error or "timeout", data
        end
        local eof = self.eof_error or "closed"
        if pattern == "*l" then
            local nl = self.inbox:find("\n", 1, true)
            if not nl then
                local rest = self.inbox
                self.inbox = ""
                return nil, eof, rest
            end
            local line = self.inbox:sub(1, nl - 1)
            self.inbox = self.inbox:sub(nl + 1)
            return line
        end
        if #self.inbox < pattern then
            local rest = self.inbox
            self.inbox = ""
            return nil, eof, rest
        end
        local data = self.inbox:sub(1, pattern)
        self.inbox = self.inbox:sub(pattern + 1)
        return data
    end

    mod.dns = {
        toip = function(name)
            mod.lookups = mod.lookups + 1
            if name == "hub.lan" then return "10.0.0.2" end
            return nil, "host not found"
        end,
    }
    function mod.tcp()
        mod.opened = mod.opened + 1
        return conn
    end
    -- Seconds slept in all; a test with a clock moves it here.
    mod.slept = 0
    function mod.sleep(s)
        mod.slept = mod.slept + s
        if mod.on_sleep then
            mod.on_sleep(s)
        end
    end
    function mod.select(__, w) return {}, { w[1], [w[1]] = true } end
    return mod, conn
end

-- opts: handshake (list of soft errors dohandshake returns before it
-- succeeds), stuck (the handshake never finishes), handshake_error (it
-- fails with this error), wrap_error (wrap fails), fingerprint (the hex
-- digest the certificate gives, or a function(ip) giving the digest of the
-- certificate at that address).
function Fakes.ssl(opts)
    opts = opts or {}
    local mod = { wraps = 0 }
    function mod.wrap(conn, params)
        mod.wraps = mod.wraps + 1
        mod.params = params
        if opts.wrap_error then
            return nil, opts.wrap_error
        end
        local wants = { unpack(opts.handshake or {}) }
        conn.wrapped = true
        conn.handshake_done = false
        conn.handshakes = 0
        conn.idle_error = "wantread"
        function conn:dohandshake()
            self.handshakes = self.handshakes + 1
            if opts.stuck then
                return false, "wantread"
            end
            local want = table.remove(wants, 1)
            if want then
                return false, want
            end
            if opts.handshake_error then
                return false, opts.handshake_error
            end
            self.handshake_done = true
            return true
        end
        function conn:getpeercertificate()
            return {
                digest = function(__, alg)
                    mod.digest_alg = alg
                    if type(opts.fingerprint) == "function" then
                        return opts.fingerprint(conn.peer_ip)
                    end
                    return opts.fingerprint or Fakes.FINGERPRINT
                end,
            }
        end
        return conn
    end
    return mod
end

-- Makes the fake connection `conn` answer as a hub does, each line in the
-- order it came. hub (all optional): known, deleted, need, files, sums for the
-- welcome, or welcome(n), the line for the nth hello; answer(id, msg), the
-- text for a whole note, "" for none (default: an ack), and optionally the
-- document the hub then holds (default: the one it got); mute (no answer to
-- anything); on_line(msg), which sees every line first. A note that got an
-- answer is known from then on, as the tablet has it. Returns hub, with the
-- lines heard in `heard`, the ids of the whole notes in `notes`, how many
-- hellos came in `hellos` and the pictures that came in `pictures`.
function Fakes.hub(conn, hub)
    hub = hub or {}
    local codec = require("kobodraw.jsoncodec")
    hub.known = hub.known or {}
    hub.heard, hub.notes, hub.pictures, hub.hellos = {}, {}, {}, 0
    local buf, skip = "", 0
    -- A line as the hub writes it, its kind first.
    function hub.line(kind, fields)
        local rest = codec.encode(codec.object(fields)):sub(2)
        return '{"t":"' .. kind .. '"' .. (rest == "}" and "" or ",") .. rest .. "\n"
    end
    local function know(doc)
        local Ink = require("kobodraw.ink")
        local meta, note = doc.kobodraw, Ink.note_from_table(doc)
        for i = #hub.known, 1, -1 do
            if hub.known[i].id == meta.id then
                table.remove(hub.known, i)
            end
        end
        hub.known[#hub.known + 1] = { id = meta.id, updated = meta.updated, sum = hub.sums and note:sum() or nil }
    end
    local function reply(msg)
        if msg.t == "hello" then
            hub.hellos = hub.hellos + 1
            if hub.welcome then
                return hub.welcome(hub.hellos)
            end
            return hub.line("welcome", { proto = 3, known = codec.array(hub.known), sums = hub.sums, files = hub.files,
                deleted = hub.deleted and codec.array(hub.deleted), need = hub.need and codec.array(hub.need) })
        elseif msg.t == "note" then
            local id = msg.note.kobodraw.id
            hub.notes[#hub.notes + 1] = id
            local text, holds
            if hub.answer then
                text, holds = hub.answer(id, msg)
            end
            if text ~= "" then
                know(holds or msg.note)
            end
            return text or hub.line("ack", { note = id, updated = msg.note.kobodraw.updated or 1 })
        elseif msg.t == "put_file" then
            skip = msg.size
            hub.pictures[#hub.pictures + 1] = msg.note .. "/" .. msg.file
            for i = #(hub.need or {}), 1, -1 do
                if hub.need[i].note == msg.note and hub.need[i].file == msg.file then
                    table.remove(hub.need, i)
                end
            end
            return hub.line("file_stored", { note = msg.note, file = msg.file })
        end
    end
    local send = conn.send
    function conn:send(data, i)
        local before = #self.sent
        local a, b, c = send(self, data, i)
        buf = buf .. self.sent:sub(before + 1)
        while true do
            local eaten = math.min(skip, #buf)
            buf, skip = buf:sub(eaten + 1), skip - eaten
            local nl = buf:find("\n", 1, true)
            if skip > 0 or not nl then
                return a, b, c
            end
            local msg = codec.decode(buf:sub(1, nl - 1))
            buf = buf:sub(nl + 1)
            hub.heard[#hub.heard + 1] = msg
            if hub.on_line then
                hub.on_line(msg)
            end
            local text = reply(msg)
            if text and not hub.mute then
                self.inbox = self.inbox .. text
            end
        end
    end
    return hub
end

-- Adds UDP to a socket module `mod` (a new one when nil): udp4() makes a
-- fake UDP socket that records what is sent and hands back what the test
-- queues. opts: send_error (every sendto fails with it), option_error
-- (setoption raises it), timeout_error (settimeout raises it), no_udp
-- (udp4 fails). mod.udps lists the sockets
-- made. A socket's `sent` holds { data, ip, port } per datagram; push
-- datagrams with udp:answer(data, ip, port).
function Fakes.udp(mod, opts)
    mod = mod or {}
    opts = opts or {}
    mod.udps = {}
    function mod.udp4()
        if opts.no_udp then
            return nil, opts.no_udp
        end
        local udp = { sent = {}, inbox = {}, options = {}, closed = false }
        function udp:settimeout(t)
            if opts.timeout_error then
                error(opts.timeout_error)
            end
            self.timeout = t
            return 1
        end
        function udp:setoption(name, value)
            if opts.option_error then
                error(opts.option_error)
            end
            self.options[name] = value
            return 1
        end
        function udp:sendto(data, ip, port)
            if self.closed then
                return nil, "closed"
            end
            if opts.send_error then
                return nil, opts.send_error
            end
            self.sent[#self.sent + 1] = { data = data, ip = ip, port = port }
            if self.on_send then
                self:on_send(data, ip, port)
            end
            return #data
        end
        function udp:receivefrom(size)
            local d = table.remove(self.inbox, 1)
            if not d then
                return nil, "timeout"
            end
            return d.data:sub(1, size), d.ip, d.port
        end
        function udp:close() self.closed = true end
        function udp:answer(data, ip, port)
            self.inbox[#self.inbox + 1] = { data = data, ip = ip, port = port or 8788 }
        end
        mod.udps[#mod.udps + 1] = udp
        if mod.on_udp then
            mod.on_udp(udp)
        end
        return udp
    end
    return mod
end

-- The answer a hub gives to the request with `nonce`. fields: fp, name,
-- port, pair, and anything else to put in or override.
function Fakes.hub_answer(nonce, fields)
    fields = fields or {}
    local codec = require("kobodraw.jsoncodec")
    local msg = { t = "kobodraw_hub", v = 1, n = nonce, fp = Fakes.FINGERPRINT, name = "Test Mac", port = 8788,
        pair = false }
    for k, v in pairs(fields) do
        msg[k] = v
    end
    return codec.encode(msg)
end

-- The nonce of a request datagram.
function Fakes.nonce_of(request)
    return request:match('"n":"(%x+)"')
end

-- A scheduler like UIManager's for code driven by scheduled ticks: tasks
-- run when advance moves the clock past their time.
function Fakes.scheduler()
    local sched = { t = 0, tasks = {} }
    function sched.now() return sched.t end
    function sched.schedule(delay, fn)
        sched.tasks[#sched.tasks + 1] = { at = sched.t + (delay or 0), fn = fn }
    end
    function sched.unschedule(fn)
        for i = #sched.tasks, 1, -1 do
            if sched.tasks[i].fn == fn then
                table.remove(sched.tasks, i)
            end
        end
    end
    -- Runs every task due now, including those they schedule for now.
    function sched.run()
        for __ = 1, 1000 do
            local best
            for i, task in ipairs(sched.tasks) do
                if task.at <= sched.t + 1e-9 and (not best or task.at < sched.tasks[best].at) then
                    best = i
                end
            end
            if not best then
                return
            end
            table.remove(sched.tasks, best).fn()
        end
        error("tasks keep rescheduling themselves at once")
    end
    -- Moves the clock forward in steps of `step` (default 0.05), running
    -- tasks as they come due.
    function sched.advance(dt, step)
        step = step or 0.05
        local target = sched.t + dt
        while sched.t < target - 1e-9 do
            sched.t = math.min(target, sched.t + step)
            sched.run()
        end
    end
    return sched
end

-- The start of a PNG file of w by h pixels: enough for the size checks,
-- not for decoding.
function Fakes.png(w, h, tail)
    local function u32(v)
        return string.char(math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256,
            math.floor(v / 256) % 256, v % 256)
    end
    return "\137PNG\r\n\26\n" .. u32(13) .. "IHDR" .. u32(w) .. u32(h) .. "\8\6\0\0\0" .. (tail or "")
end

return Fakes
