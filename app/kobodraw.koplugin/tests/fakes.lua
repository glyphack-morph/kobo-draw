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

-- opts: refuse (the connect fails), send_limit (bytes taken per send).
function Fakes.socket(opts)
    opts = opts or {}
    local conn = { sent = "", inbox = "", closed = false, send_limit = opts.send_limit, reads = {} }
    local mod = { lookups = 0, opened = 0 }

    function conn:settimeout(t) self.timeout = t end
    function conn:blocking() return self.timeout ~= nil and self.timeout > 0 end
    function conn:connect()
        if not self:blocking() then
            return nil, "timeout"
        end
        if opts.refuse then
            return nil, "connection refused"
        end
        return 1
    end
    function conn:getpeername()
        if opts.refuse then return nil end
        return "10.0.0.2"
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
    function mod.select(__, w) return {}, { w[1], [w[1]] = true } end
    return mod, conn
end

-- opts: handshake (list of soft errors dohandshake returns before it
-- succeeds), stuck (the handshake never finishes), handshake_error (it
-- fails with this error), wrap_error (wrap fails), fingerprint (the hex
-- digest the certificate gives).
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
                    return opts.fingerprint or Fakes.FINGERPRINT
                end,
            }
        end
        return conn
    end
    return mod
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
