--[[
Finding hubs on the local network, so the tablet does not need the Mac's
address typed again when it changes.

The tablet broadcasts one small UDP datagram to the hub port; every hub
that hears it answers the sender with its certificate fingerprint, the
Mac's name, its TCP port and whether pairing is open. The address of a hub
is the source address of its answer, never anything the answer claims.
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
    return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

-- A Mac's name from an answer: control characters removed, at most
-- NAME_MAX characters, nil when nothing is left.
function Discovery.clean_name(name)
    if type(name) ~= "string" then
        return nil
    end
    name = name:gsub("[%z\1-\31\127]", "")
    local out, n = {}, 0
    for ch in name:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        if n == Discovery.NAME_MAX then
            break
        end
        out[#out + 1] = ch
        n = n + 1
    end
    name = table.concat(out):match("^%s*(.-)%s*$")
    if name == "" then
        return nil
    end
    return name
end

-- Reads an answer to the request with `nonce`. Returns { fingerprint,
-- name, port, pairing }, or nil for anything else: too large, not a JSON
-- object, another kind, version or nonce, a fingerprint that is not 64
-- hex characters, a port outside 1 to 65535.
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
    local port = msg.port
    if type(port) ~= "number" or port % 1 ~= 0 or port < 1 or port > 65535 then
        return nil
    end
    return {
        fingerprint = Tls.normalize_fingerprint(fp),
        name = Discovery.clean_name(msg.name),
        port = port,
        pairing = msg.pair == true,
    }
end

-- The four numbers of a dotted IPv4 address, or nil.
local function octets(ip)
    if type(ip) ~= "string" then
        return nil
    end
    local a, b, c, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    local out = { tonumber(a), tonumber(b), tonumber(c), tonumber(d) }
    for i = 1, 4 do
        if not out[i] or out[i] > 255 then
            return nil
        end
    end
    return out
end

-- The directed broadcast address of the network of `ip` with netmask
-- `mask`, both dotted IPv4: the address with every host bit set. nil for
-- a mask with no host bits or no network bits.
function Discovery.directed_broadcast(ip, mask)
    local a, m = octets(ip), octets(mask)
    if not a or not m then
        return nil
    end
    local out, host_bits, net_bits = {}, false, false
    for i = 1, 4 do
        local inv = 255 - m[i]
        host_bits = host_bits or inv ~= 0
        net_bits = net_bits or m[i] ~= 0
        -- a OR inv, octet by octet: the bits of inv are the low ones of a
        -- contiguous mask, so this is a - (a mod (inv + 1)) + inv.
        out[i] = a[i] - a[i] % (inv + 1) + inv
    end
    if not host_bits or not net_bits then
        return nil
    end
    return table.concat(out, ".")
end

-- The directed broadcast addresses of the tablet's IPv4 networks, read
-- with getifaddrs through the FFI (as KOReader's NetworkMgr does; no
-- shell command). Loopback and interfaces that are down are left out. An
-- empty list when that is not available, for example under plain luajit
-- without KOReader's FFI definitions.
function Discovery.local_broadcasts()
    local ok, result = pcall(function()
        local bit = require("bit")
        local ffi = require("ffi")
        require("ffi/posix_h")
        local C = ffi.C
        local list = ffi.new("struct ifaddrs *[1]")
        if C.getifaddrs(list) ~= 0 then
            return {}
        end
        local out = {}
        local function dotted(sa)
            -- The IPv4 address sits 4 bytes into a sockaddr_in on Linux and
            -- on macOS alike.
            local p = ffi.cast("const uint8_t *", sa) + 4
            return string.format("%d.%d.%d.%d", p[0], p[1], p[2], p[3])
        end
        local ifa = list[0]
        while ifa ~= nil do
            local up = bit.band(ifa.ifa_flags, C.IFF_UP) ~= 0
            local loopback = bit.band(ifa.ifa_flags, C.IFF_LOOPBACK) ~= 0
            if up and not loopback and ifa.ifa_addr ~= nil and ifa.ifa_netmask ~= nil
                and ifa.ifa_addr.sa_family == C.AF_INET then
                local b = Discovery.directed_broadcast(dotted(ifa.ifa_addr), dotted(ifa.ifa_netmask))
                if b then
                    out[#out + 1] = b
                end
            end
            ifa = ifa.ifa_next
        end
        C.freeifaddrs(list[0])
        return out
    end)
    if ok and type(result) == "table" then
        return result
    end
    return {}
end

--[[
Search sends the request and collects answers for LISTEN seconds.

result, handed to on_done once: { hubs = list of { ip, port, fingerprint,
name, pairing }, error = nil }, or { hubs = {}, error } when no socket
could be made or no request could be sent at all (Wi-Fi off). A search
cancelled before it ends calls nothing.
]]
local Search = {}
Search.__index = Search
Discovery.Search = Search

-- opts: socket (LuaSocket), port (the hub port, where the request goes),
-- now() seconds, schedule(delay, fn) and unschedule(fn) (UIManager's),
-- busy() true while the pen is near, broadcasts() list of extra broadcast
-- addresses (default Discovery.local_broadcasts), random(n) bytes, log,
-- on_done(result).
function Search.new(opts)
    local self = setmetatable({
        socket = opts.socket,
        port = opts.port,
        now = opts.now,
        schedule = opts.schedule,
        unschedule = opts.unschedule or function() end,
        busy = opts.busy or function() return false end,
        broadcasts = opts.broadcasts or Discovery.local_broadcasts,
        random = opts.random,
        log = opts.log or function() end,
        on_done = opts.on_done or function() end,
        udp = nil,
        nonce = nil,
        targets = nil,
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

-- Makes the socket and the list of addresses to send to. Returns an
-- error, or nil.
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
    -- Option calls may not exist or may fail on some LuaSocket builds; a
    -- failure only costs answers, never the screen.
    pcall(udp.settimeout, udp, 0)
    pcall(udp.setoption, udp, "broadcast", true)
    self.nonce = Discovery.new_nonce(self.random)
    local targets, seen = { Discovery.LIMITED_BROADCAST }, { [Discovery.LIMITED_BROADCAST] = true }
    local ok_list, extra = pcall(self.broadcasts)
    for __, b in ipairs(ok_list and type(extra) == "table" and extra or {}) do
        if not seen[b] then
            seen[b] = true
            targets[#targets + 1] = b
        end
    end
    self.targets = targets
    self.started = now
    return nil
end

-- Sends the request to every target once. Returns the number of sends
-- that worked and the last error.
function Search:_send_round()
    local data, worked, last_err = Discovery.request(self.nonce), 0, nil
    for __, ip in ipairs(self.targets) do
        local ok, res, err = pcall(self.udp.sendto, self.udp, data, ip, self.port)
        if ok and res then
            worked = worked + 1
        else
            last_err = ok and err or res
        end
    end
    return worked, last_err
end

-- Reads the answers waiting, at most MAX_READS of them.
function Search:_receive()
    local udp = self.udp
    for __ = 1, Discovery.MAX_READS do
        local ok, data, ip, port = pcall(udp.receivefrom, udp, Discovery.MAX_ANSWER + 1)
        if not ok or not data then
            return
        end
        local hub = type(ip) == "string" and port and Discovery.parse_answer(data, self.nonce)
        if hub then
            local key = ip .. " " .. hub.fingerprint .. " " .. hub.port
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
    while self.sent < #Discovery.SENDS and now - self.started >= Discovery.SENDS[self.sent + 1] do
        self.sent = self.sent + 1
        local worked, err = self:_send_round()
        if worked == 0 and self.sent == 1 then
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

function Finder:running()
    return self.search ~= nil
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
-- the paired Mac it belongs to, or nil. With a Mac in use (the paired Mac
-- at `host`) only that Mac's answers count, and none when it also answered
-- from the saved address and port. With no Mac in use, exactly one paired
-- Mac must answer. Answers from hubs this tablet is not paired with never
-- count.
function Discovery.pick_reconnect(hubs, macs, host, ip, port)
    local current = macs:at_host(host)
    local found, mac
    for __, hub in ipairs(hubs) do
        local m = macs:find(hub.fingerprint)
        if m and (not current or m == current) then
            if hub.ip == ip and hub.port == port then
                -- The Mac still answers at the saved address.
                return nil
            end
            if mac and mac ~= m then
                return nil
            end
            found, mac = found or hub, m
        end
    end
    return found, mac
end

return Discovery
