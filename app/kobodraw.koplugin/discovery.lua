--[[
Finding hubs on the local network, so the tablet does not need the Mac's
address typed again when it changes.

The tablet broadcasts one small UDP datagram to the hub port; every hub
that hears it answers the sender with its certificate fingerprint, the
Mac's name, its TCP port and whether pairing is open. The address of a hub
is the source address of its answer, never anything the answer claims, and
its port is the one searched (the port in the answer is not used).
Answers are not authenticated: anyone on the network can send one, so an
address found this way is only a hint. The pinned certificate decides,
on the TLS connection that follows.

  request  {"t":"kobodraw_find","v":1,"n":"<16 hex characters>"}
  answer   {"t":"kobodraw_hub","v":1,"n":"<the same>","fp":"<64 hex>",
            "name":"<Mac name>","port":8788,"pair":false}

Search runs one search without ever blocking: a UDP socket with timeout
0, polled from scheduled ticks, which do nothing while the pen is near.
Finder runs at most one Search at a time and lets callers share it.
Sockets, the clock, the scheduler and the pen check come in as functions,
so the tests run this under plain luajit with fakes. There is no KOReader
UI in here.
]]

local Pairing = require("kobodraw.pairing")
local Tls = require("kobodraw.tls")
local codec = require("kobodraw.jsoncodec")

local Discovery = {}

Discovery.VERSION = 1
Discovery.FIND = "kobodraw_find"
Discovery.ANSWER = "kobodraw_hub"
-- The largest answer accepted, in bytes; the hub never sends more.
Discovery.MAX_ANSWER = 512
-- The most characters of a Mac's name kept from an answer.
Discovery.NAME_MAX = 64
-- Seconds a search listens for answers.
Discovery.LISTEN = 2
-- When the request goes out, in seconds from the start: UDP loses
-- datagrams, on Wi-Fi more than elsewhere, so it is sent three times.
Discovery.SENDS = { 0, 0.5, 1 }
-- Seconds between two polls of the socket, and between two looks at the
-- pen while it is near.
Discovery.TICK = 0.1
-- Datagrams read per poll at most, so a flood cannot hold the screen.
Discovery.MAX_READS = 16
-- Hubs kept per search at most.
Discovery.MAX_HUBS = 16
Discovery.LIMITED_BROADCAST = "255.255.255.255"

-- The request datagram for a nonce of hex characters.
function Discovery.request(nonce)
    return string.format('{"t":"%s","v":%d,"n":"%s"}', Discovery.FIND, Discovery.VERSION, nonce)
end

-- A fresh nonce of 16 hex characters from random(n), which returns n
-- random bytes or nil. Falls back to math.random when there are none: the
-- nonce only tells answers to this search from stale ones.
function Discovery.new_nonce(random)
    local bytes = random and random(8)
    if type(bytes) ~= "string" or #bytes ~= 8 then
        local t = {}
        for i = 1, 8 do
            t[i] = string.char(math.random(0, 255))
        end
        bytes = table.concat(t)
    end
    return Pairing.to_hex(bytes)
end

-- Code points a name never keeps beyond the control characters: soft
-- hyphen, the invisible format characters (among them the ones that turn
-- text right to left), line and paragraph separators and every space but
-- the plain one. The hub drops these too (they are not printable for Go).
local DROPPED = {
    { 0x00A0, 0x00A0 }, { 0x00AD, 0x00AD }, { 0x0600, 0x0605 }, { 0x061C, 0x061C }, { 0x06DD, 0x06DD },
    { 0x070F, 0x070F }, { 0x1680, 0x1680 }, { 0x180E, 0x180E }, { 0x2000, 0x200F }, { 0x2028, 0x202F },
    { 0x205F, 0x206F }, { 0x3000, 0x3000 }, { 0xFEFF, 0xFEFF }, { 0xFFF9, 0xFFFB }, { 0xE0000, 0xE007F },
}

local function dropped(cp)
    if cp < 0x20 or (cp >= 0x7F and cp <= 0x9F) then
        return true
    end
    for __, r in ipairs(DROPPED) do
        if cp >= r[1] and cp <= r[2] then
            return true
        end
    end
    return false
end

-- The code point of the UTF-8 character that starts at byte i of s and
-- its length in bytes, or nil when the bytes there are not valid UTF-8
-- (a stray byte, a cut sequence, an overlong form or a surrogate).
local function utf8_at(s, i)
    local c = s:byte(i)
    local n, cp, min
    if c < 0x80 then
        return c, 1
    elseif c >= 0xC2 and c <= 0xDF then
        n, cp, min = 2, c - 0xC0, 0x80
    elseif c >= 0xE0 and c <= 0xEF then
        n, cp, min = 3, c - 0xE0, 0x800
    elseif c >= 0xF0 and c <= 0xF4 then
        n, cp, min = 4, c - 0xF0, 0x10000
    else
        return nil
    end
    for k = 1, n - 1 do
        local b = s:byte(i + k)
        if not b or b < 0x80 or b > 0xBF then
            return nil
        end
        cp = cp * 64 + (b - 0x80)
    end
    if cp < min or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then
        return nil
    end
    return cp, n
end

-- A Mac's name from an answer: bytes that are not valid UTF-8 and the
-- characters in `dropped` removed, at most NAME_MAX characters, spaces
-- trimmed, nil when nothing is left. At least as strict as the hub's own
-- cleaning, since anyone can send an answer.
function Discovery.clean_name(name)
    if type(name) ~= "string" then
        return nil
    end
    local out, n, i = {}, 0, 1
    while i <= #name and n < Discovery.NAME_MAX do
        local cp, len = utf8_at(name, i)
        if not cp then
            i = i + 1
        else
            if not dropped(cp) then
                out[#out + 1] = name:sub(i, i + len - 1)
                n = n + 1
            end
            i = i + len
        end
    end
    name = table.concat(out):match("^ *(.-) *$")
    if name == "" then
        return nil
    end
    return name
end

-- Reads an answer to the request with `nonce`. Returns { fingerprint,
-- name, pairing }, or nil for anything else: too large, not a JSON
-- object, another kind, version or nonce, or a fingerprint that is not 64
-- hex characters. The answer's port is not read: the tablet connects to
-- the port it searched on.
function Discovery.parse_answer(data, nonce)
    if type(data) ~= "string" or #data > Discovery.MAX_ANSWER or data:sub(1, 1) ~= "{" then
        return nil
    end
    local msg = codec.decode(data)
    if type(msg) ~= "table" or msg.t ~= Discovery.ANSWER or msg.v ~= Discovery.VERSION or msg.n ~= nonce then
        return nil
    end
    local fp = msg.fp
    if type(fp) ~= "string" or #fp ~= 64 or fp:find("[^0-9a-fA-F]") then
        return nil
    end
    return {
        fingerprint = Tls.normalize_fingerprint(fp),
        name = Discovery.clean_name(msg.name),
        pairing = msg.pair == true,
    }
end

--[[
Search sends the request and collects answers for LISTEN seconds.

result, handed to on_done once: { hubs = list of { ip, fingerprint, name,
pairing }, error = nil }, or { hubs = {}, error } when no socket could be
made or set up, or the first request could not be sent (Wi-Fi off). A
search cancelled before it ends calls nothing.
]]
local Search = {}
Search.__index = Search
Discovery.Search = Search

-- opts: socket (LuaSocket), port (the hub port, where the request goes),
-- now() seconds, schedule(delay, fn) and unschedule(fn) (UIManager's),
-- busy() true while the pen is near, random(n) bytes, log, on_done(result).
function Search.new(opts)
    local self = setmetatable({
        socket = opts.socket,
        port = opts.port,
        now = opts.now,
        schedule = opts.schedule,
        unschedule = opts.unschedule or function() end,
        busy = opts.busy or function() return false end,
        random = opts.random,
        log = opts.log or function() end,
        on_done = opts.on_done or function() end,
        udp = nil,
        nonce = nil,
        started = nil,
        sent = 0,
        hubs = {},
        seen = {},
        done = false,
    }, Search)
    self.tick_fn = function() self:_tick() end
    return self
end

-- Starts on the next tick; nothing is opened or sent here.
function Search:start()
    self.schedule(0, self.tick_fn)
end

-- Stops without calling on_done.
function Search:cancel()
    if self.done then
        return
    end
    self.done = true
    self.unschedule(self.tick_fn)
    self:_close()
end

function Search:_close()
    local udp = self.udp
    self.udp = nil
    if udp then
        pcall(udp.close, udp)
    end
end

function Search:_finish(err)
    if self.done then
        return
    end
    self.done = true
    self.unschedule(self.tick_fn)
    self:_close()
    self.on_done({ hubs = err and {} or self.hubs, error = err })
end

-- Makes the socket. Returns an error, or nil.
function Search:_open(now)
    local socket = self.socket
    local make = socket and (socket.udp4 or socket.udp)
    if not make then
        return "no UDP support"
    end
    local ok, udp, err = pcall(make)
    if not ok or not udp then
        return tostring(ok and err or udp)
    end
    self.udp = udp
    -- Without timeout 0 a read could block the screen, so a failure here
    -- ends the search (the caller closes the socket).
    local set, res, set_err = pcall(udp.settimeout, udp, 0)
    if not set or (res == nil and set_err) then
        return "cannot set the timeout: " .. tostring(set and set_err or res)
    end
    -- Some LuaSocket builds may refuse the broadcast option; the send
    -- then fails and says so.
    pcall(udp.setoption, udp, "broadcast", true)
    self.nonce = Discovery.new_nonce(self.random)
    self.started = now
    return nil
end

-- Sends the request once. Returns true, or nil and the error.
function Search:_send()
    local ok, res, err = pcall(self.udp.sendto, self.udp, Discovery.request(self.nonce),
        Discovery.LIMITED_BROADCAST, self.port)
    if ok and res then
        return true
    end
    return nil, ok and err or res
end

-- Reads the answers waiting, at most MAX_READS of them. An answer from
-- another port than the one searched is dropped: the hub answers from the
-- port it listens on.
function Search:_receive()
    local udp = self.udp
    for __ = 1, Discovery.MAX_READS do
        local ok, data, ip, port = pcall(udp.receivefrom, udp, Discovery.MAX_ANSWER + 1)
        if not ok or not data then
            return
        end
        local hub = type(ip) == "string" and port == self.port and Discovery.parse_answer(data, self.nonce)
        if hub then
            local key = ip .. " " .. hub.fingerprint
            if not self.seen[key] and #self.hubs < Discovery.MAX_HUBS then
                self.seen[key] = true
                hub.ip = ip
                self.hubs[#self.hubs + 1] = hub
            end
        end
    end
end

function Search:_tick()
    if self.done then
        return
    end
    -- While the pen is near nothing happens: no socket, no send, no read.
    if self.busy() then
        self.schedule(Discovery.TICK, self.tick_fn)
        return
    end
    local now = self.now()
    if not self.udp then
        local err = self:_open(now)
        if err then
            self.log("discovery: no UDP socket:", err)
            self:_finish(err)
            return
        end
    end
    -- Sends that came due, unless the listening time is over (after a long
    -- pen hold): a request sent now would close unanswered.
    while self.sent < #Discovery.SENDS and now - self.started >= Discovery.SENDS[self.sent + 1]
        and now - self.started < Discovery.LISTEN do
        self.sent = self.sent + 1
        local sent, err = self:_send()
        if not sent and self.sent == 1 then
            self.log("discovery: the request could not be sent:", err)
            self:_finish(tostring(err or "send failed"))
            return
        end
    end
    self:_receive()
    if now - self.started >= Discovery.LISTEN then
        self:_finish(nil)
        return
    end
    self.schedule(Discovery.TICK, self.tick_fn)
end

--[[
Finder runs at most one search at a time. A caller asking while a search
for the same port runs joins it and gets the same result; a caller asking
for another port gets nil. When every caller cancelled, the search stops.
]]
local Finder = {}
Finder.__index = Finder
Discovery.Finder = Finder

-- opts: as for Search.new, without port and on_done.
function Finder.new(opts)
    return setmetatable({ opts = opts, search = nil, port = nil, waiting = {} }, Finder)
end

-- Asks the network for hubs on `port`. on_done(result) is called once,
-- from a scheduled tick, with the Search result. Returns a handle with
-- cancel(), or nil when a search for another port is running.
function Finder:find(port, on_done)
    if self.search and self.port ~= port then
        return nil
    end
    local entry = { on_done = on_done }
    self.waiting[#self.waiting + 1] = entry
    if not self.search then
        local opts = {}
        for k, v in pairs(self.opts) do
            opts[k] = v
        end
        opts.port = port
        local search
        opts.on_done = function(result) self:_done(search, result) end
        search = Search.new(opts)
        self.search, self.port = search, port
        search:start()
    end
    return { cancel = function() self:_drop(entry) end }
end

function Finder:_done(search, result)
    if self.search ~= search then
        return
    end
    local waiting = self.waiting
    self.search, self.port, self.waiting = nil, nil, {}
    for __, entry in ipairs(waiting) do
        entry.on_done(result)
    end
end

function Finder:_drop(entry)
    for i, e in ipairs(self.waiting) do
        if e == entry then
            table.remove(self.waiting, i)
            break
        end
    end
    if #self.waiting == 0 and self.search then
        local search = self.search
        self.search, self.port = nil, nil
        search:cancel()
    end
end

-- The hub the sync client should try instead of its saved address, and
-- the paired Mac it belongs to, or nil. Only the Mac in use (the paired
-- Mac at `host`) counts, and nothing when it also answered from the saved
-- address `ip`. Without a Mac in use nothing counts: an answer must never
-- pick which Mac the tablet talks to.
function Discovery.pick_reconnect(hubs, macs, host, ip)
    local current = macs:at_host(host)
    if not current then
        return nil
    end
    local found
    for __, hub in ipairs(hubs) do
        if hub.fingerprint == current.fingerprint then
            if hub.ip == ip then
                -- The Mac still answers at the saved address.
                return nil
            end
            found = found or hub
        end
    end
    if not found then
        return nil
    end
    return found, current
end

return Discovery
