local T = require("helper")
local Fakes = require("fakes")
local Discovery = require("kobodraw.discovery")
local SyncClient = require("kobodraw.sync")
local codec = require("kobodraw.jsoncodec")

local NONCE = "0123456789abcdef"
local FP = Fakes.FINGERPRINT
local OTHER = Fakes.OTHER_FINGERPRINT

-- The search part.

T.case("the request is one small JSON object with the version and a nonce", function()
    T.eq(Discovery.request(NONCE), '{"t":"kobodraw_find","v":1,"n":"0123456789abcdef"}')
    local nonce = Discovery.new_nonce(function(n) return string.rep("\1\171", n / 2) end)
    T.eq(nonce, "01ab01ab01ab01ab")
    local fallback = Discovery.new_nonce(function() return nil end)
    T.truthy(fallback:match("^%x+$") and #fallback == 16)
end)

T.case("an answer gives fingerprint, name and whether pairing is open; its port is not read", function()
    local hub = Discovery.parse_answer(Fakes.hub_answer(NONCE, { fp = string.rep("AB", 32), pair = true }), NONCE)
    T.same(hub, { fingerprint = FP, name = "Test Mac", pairing = true })
    local plain = Discovery.parse_answer(Fakes.hub_answer(NONCE, { name = "Desk\7 Mac\n" }), NONCE)
    T.eq(plain.name, "Desk Mac")
    T.eq(plain.pairing, false)
    local long = Discovery.parse_answer(Fakes.hub_answer(NONCE, { name = string.rep("é", 100) }), NONCE)
    T.eq(long.name, string.rep("é", 64))
    T.truthy(Discovery.parse_answer(Fakes.hub_answer(NONCE, { port = "anything" }), NONCE))
end)

T.case("a name keeps only valid UTF-8 without control, format or odd space characters", function()
    local clean = Discovery.clean_name
    T.eq(clean("Desk\0 Mac\31\127"), "Desk Mac", "C0 and DEL")
    T.eq(clean("Desk\194\133 Mac\194\159"), "Desk Mac", "C1 (U+0085, U+009F)")
    -- Right-to-left override, isolates, marks and the Arabic letter mark.
    T.eq(clean("Desk \226\128\174caM\226\128\172 \226\129\166x\226\129\169\226\128\143\216\156"), "Desk caM x")
    T.eq(clean("A\226\128\139B\239\187\191C\194\173D"), "ABCD", "zero width space, BOM, soft hyphen")
    T.eq(clean("A\194\160B\227\128\128C\226\128\168D"), "ABCD", "no-break and wide spaces, line separator")
    T.eq(clean("A\128B\255C\192\175D"), "ABCD", "stray bytes and an overlong slash")
    T.eq(clean("A\237\160\128B"), "AB", "a surrogate")
    T.eq(clean("A\226\130"), "A", "a cut sequence")
    T.eq(clean("Café 🍎 Mac"), "Café 🍎 Mac", "printable characters stay")
    T.eq(clean("  \226\128\174  "), nil, "nothing left")
    T.eq(clean(string.rep("\226\128\174a", 100)), string.rep("a", 64), "the cap counts kept characters")
    T.eq(clean(42), nil)
end)

T.case("garbage, other kinds, versions and nonces, and oversized answers are ignored", function()
    local bad = {
        "hello", "", "[1,2]", "{", "null",
        Fakes.hub_answer(NONCE, { t = "kobodraw_find" }),
        Fakes.hub_answer(NONCE, { v = 2 }),
        Fakes.hub_answer("ffffffffffffffff"),
        Fakes.hub_answer(NONCE, { fp = "abcd" }),
        Fakes.hub_answer(NONCE, { fp = string.rep("zz", 32) }),
        Fakes.hub_answer(NONCE, { pad = string.rep("x", 600) }),
    }
    for i, data in ipairs(bad) do
        T.eq(Discovery.parse_answer(data, NONCE), nil, "answer " .. i)
    end
    T.eq(Discovery.parse_answer(nil, NONCE), nil)
end)

-- A search on a fake UDP socket and a fake scheduler. answer(udp, data,
-- ip, port) is called for every datagram sent.
local function new_search(opts)
    opts = opts or {}
    local sched = Fakes.scheduler()
    local sock = Fakes.udp(nil, opts.udp)
    local result
    local search = Discovery.Search.new{
        socket = sock,
        port = 8788,
        now = sched.now,
        schedule = sched.schedule,
        unschedule = sched.unschedule,
        busy = opts.busy,
        random = function(n) return string.rep("\1", n) end,
        on_done = function(r) result = r end,
    }
    sock.on_udp = function(udp)
        udp.on_send = opts.answer
    end
    return search, sock, sched, function() return result end
end

T.case("a search sends to the limited broadcast three times, then reports the hubs", function()
    local search, sock, sched, result = new_search{
        answer = function(udp, data)
            -- One hub answers every copy of the request it hears.
            udp:answer(Fakes.hub_answer(Fakes.nonce_of(data), { ip = "6.6.6.6" }), "192.168.1.20")
        end,
    }
    search:start()
    T.eq(#sock.udps, 0, "nothing is opened before the first tick")
    sched.run()
    local udp = sock.udps[1]
    T.eq(udp.timeout, 0)
    T.eq(udp.options.broadcast, true)
    T.eq(#udp.sent, 1)
    T.eq(udp.sent[1].ip, "255.255.255.255")
    T.eq(udp.sent[1].port, 8788)
    T.eq(udp.sent[1].data, '{"t":"kobodraw_find","v":1,"n":"0101010101010101"}')
    sched.advance(0.6)
    T.eq(#udp.sent, 2)
    sched.advance(0.5)
    T.eq(#udp.sent, 3)
    T.eq(result(), nil, "still listening")
    sched.advance(1)
    local r = result()
    T.truthy(r, "done after the listening time")
    T.eq(r.error, nil)
    T.eq(#r.hubs, 1, "the same hub answering three times is one hub")
    -- The address is where the answer came from, not what it claims.
    T.eq(r.hubs[1].ip, "192.168.1.20")
    T.eq(r.hubs[1].fingerprint, FP)
    T.eq(r.hubs[1].port, nil)
    T.eq(#udp.sent, 3)
    T.truthy(udp.closed)
    T.eq(#sched.tasks, 0)
end)

T.case("an answer from another port than the one searched is dropped", function()
    local search, _, sched, result = new_search{
        answer = function(udp, data)
            local n = Fakes.nonce_of(data)
            udp:answer(Fakes.hub_answer(n, { fp = OTHER }), "192.168.1.30", 9999)
            udp:answer(Fakes.hub_answer(n, { port = 9000 }), "192.168.1.20", 8788)
        end,
    }
    search:start()
    sched.advance(2.1)
    local hubs = result().hubs
    T.eq(#hubs, 1)
    T.eq(hubs[1].ip, "192.168.1.20", "the port field in an answer changes nothing")
end)

T.case("garbage and oversized datagrams are skipped and the rest still count", function()
    local search, sock, sched, result = new_search{
        answer = function(udp, data)
            local n = Fakes.nonce_of(data)
            udp:answer("not json", "192.168.1.9")
            udp:answer(Fakes.hub_answer(n, { pad = string.rep("x", 2000) }), "192.168.1.10")
            udp:answer(Fakes.hub_answer("aaaaaaaaaaaaaaaa"), "192.168.1.11")
            udp:answer(Fakes.hub_answer(n, { fp = OTHER, name = "Other Mac" }), "192.168.1.12")
        end,
    }
    search:start()
    sched.advance(2.1)
    local hubs = result().hubs
    T.eq(#hubs, 1)
    T.eq(hubs[1].ip, "192.168.1.12")
    T.eq(hubs[1].name, "Other Mac")
    T.truthy(sock.udps[1].closed)
end)

T.case("a poll reads at most MAX_READS datagrams and a search keeps at most MAX_HUBS hubs", function()
    local search, sock, sched, result = new_search{
        answer = function(udp, data)
            for i = 1, 20 do
                udp:answer(Fakes.hub_answer(Fakes.nonce_of(data)), "192.168.1." .. (100 + i))
            end
        end,
    }
    search:start()
    sched.run()
    T.eq(#sock.udps[1].inbox, 20 - Discovery.MAX_READS, "the rest waits for the next tick")
    sched.advance(2.1)
    T.eq(#result().hubs, Discovery.MAX_HUBS)
end)

T.case("no answer ends with no hubs and no error", function()
    local search, _, sched, result = new_search{}
    search:start()
    sched.advance(1.9)
    T.eq(result(), nil)
    sched.advance(0.3)
    T.same(result(), { hubs = {} })
end)

T.case("a send error (Wi-Fi off) ends the search at once with the error", function()
    local search, sock, sched, result = new_search{ udp = { send_error = "Network is unreachable" } }
    search:start()
    sched.run()
    T.eq(result().error, "Network is unreachable")
    T.eq(#result().hubs, 0)
    T.truthy(sock.udps[1].closed)
    T.eq(#sched.tasks, 0)
end)

T.case("no UDP socket, or a broadcast option that fails, never raise", function()
    local search, _, sched, result = new_search{ udp = { no_udp = "no sockets" } }
    search:start()
    sched.run()
    T.eq(result().error, "no sockets")
    local s2, sock2, sched2, result2 = new_search{ udp = { option_error = "not supported" },
        answer = function(udp, data) udp:answer(Fakes.hub_answer(Fakes.nonce_of(data)), "192.168.1.20") end }
    s2:start()
    sched2.advance(2.1)
    T.eq(#result2().hubs, 1)
    T.eq(#sock2.udps[1].sent, 3)
end)

T.case("a socket whose timeout cannot be set is closed and the search ends with an error", function()
    local search, sock, sched, result = new_search{ udp = { timeout_error = "bad timeout" } }
    search:start()
    sched.run()
    T.truthy(result().error:find("bad timeout", 1, true))
    T.eq(#result().hubs, 0)
    T.eq(#sock.udps[1].sent, 0, "nothing is sent")
    T.truthy(sock.udps[1].closed)
    T.eq(#sched.tasks, 0)
end)

T.case("nothing runs while the pen is near", function()
    local near = true
    local search, sock, sched, result = new_search{ busy = function() return near end }
    search:start()
    sched.advance(5)
    T.eq(#sock.udps, 0, "no socket while the pen is near")
    T.eq(result(), nil)
    near = false
    sched.advance(0.15)
    T.eq(#sock.udps[1].sent, 1)
    near = true
    sched.advance(0.5)
    T.eq(#sock.udps[1].sent, 1, "no repeat while the pen is near")
    T.eq(result(), nil, "no result handed out while the pen is near")
    near = false
    sched.advance(0.15)
    T.eq(#sock.udps[1].sent, 2, "the send that came due goes out")
    sched.advance(2)
    T.truthy(result())
end)

T.case("after a pen hold longer than the listening time no more requests go out", function()
    local near = false
    local search, sock, sched, result = new_search{ busy = function() return near end }
    search:start()
    sched.run()
    T.eq(#sock.udps[1].sent, 1)
    near = true
    sched.advance(5)
    near = false
    sched.advance(0.15)
    T.eq(#sock.udps[1].sent, 1, "sends 2 and 3 would close unanswered in the same tick")
    T.truthy(result())
    T.truthy(sock.udps[1].closed)
end)

T.case("a cancelled search closes its socket and reports nothing", function()
    local search, sock, sched, result = new_search{}
    search:start()
    sched.run()
    search:cancel()
    sched.advance(3)
    T.truthy(sock.udps[1].closed)
    T.eq(result(), nil)
    T.eq(#sched.tasks, 0)
end)

-- The finder shares one search.

local function new_finder(sock_opts, busy)
    local sched = Fakes.scheduler()
    local sock = Fakes.udp(nil, sock_opts)
    local finder = Discovery.Finder.new{
        socket = sock, now = sched.now, schedule = sched.schedule, unschedule = sched.unschedule, busy = busy,
    }
    return finder, sock, sched
end

T.case("a second caller joins the search in progress; a search for another port is refused meanwhile", function()
    local finder, sock, sched = new_finder()
    local got = {}
    T.truthy(finder:find(8788, function(r) got[#got + 1] = r end))
    sched.advance(0.5)
    T.truthy(finder:find(8788, function(r) got[#got + 1] = r end))
    T.eq(finder:find(9000, function() end), nil)
    sched.advance(2)
    T.eq(#sock.udps, 1, "one search at a time")
    T.eq(#got, 2)
    T.truthy(finder:find(9000, function() end), "once it ended another port can be searched")
    sched.run()
    T.eq(sock.udps[2].sent[1].port, 9000)
end)

T.case("the search stops when every caller cancelled", function()
    local finder, sock, sched = new_finder()
    local called = false
    local a = finder:find(8788, function() called = true end)
    local b = finder:find(8788, function() called = true end)
    sched.run()
    a.cancel()
    T.falsy(sock.udps[1].closed, "one caller still waits")
    b.cancel()
    T.truthy(sock.udps[1].closed)
    sched.advance(3)
    T.falsy(called)
    T.truthy(finder:find(9000, function() end), "nothing runs any more")
end)

-- Choosing the hub to reconnect to.

local function hubs(...)
    local out = {}
    for i, h in ipairs({ ... }) do
        out[i] = { ip = h[1], fingerprint = h[2], name = "Mac" }
    end
    return out
end

T.case("the Mac in use is found at another address; other hubs do not count", function()
    local macs = Fakes.macs()
    local hub, mac = Discovery.pick_reconnect(hubs({ "10.0.0.7", OTHER }, { "10.0.0.8", FP }), macs, "10.0.0.2", "10.0.0.2")
    T.eq(hub.ip, "10.0.0.8")
    T.eq(mac.fingerprint, FP)
    T.eq(Discovery.pick_reconnect(hubs({ "10.0.0.7", OTHER }), macs, "10.0.0.2", "10.0.0.2"), nil)
    T.eq(Discovery.pick_reconnect(hubs({ "10.0.0.2", FP }, { "10.0.0.8", FP }), macs, "10.0.0.2", "10.0.0.2"),
        nil, "the Mac still answers at the saved address")
end)

T.case("with no Mac in use no answer is used, not even from the one paired Mac", function()
    local other = { token = string.rep("8", 64), fingerprint = OTHER, hub = "Other", host = "10.0.0.3" }
    local macs = Fakes.macs({ Fakes.pairing(), other })
    T.eq(Discovery.pick_reconnect(hubs({ "10.0.0.8", FP }), macs, "10.0.0.50", "10.0.0.50"), nil)
    T.eq(Discovery.pick_reconnect(hubs({ "10.0.0.8", FP }), Fakes.macs(), "10.0.0.50", "10.0.0.50"), nil)
    -- The Mac in use is the one at the address; the other paired Mac's
    -- answer does not count.
    T.eq(Discovery.pick_reconnect(hubs({ "10.0.0.9", OTHER }), macs, "10.0.0.2", "10.0.0.2"), nil)
end)

-- The sync client asks the network.

-- A sync client whose saved address 10.0.0.2 does not answer, with a
-- finder on a fake UDP socket where `hubs` answer every request sent to
-- 255.255.255.255: a list of { ip, fp }. extra: refuse(ip) (default: only
-- 10.0.0.2 refuses), fingerprint(ip) (the certificate at each address,
-- default the paired one), handshake (soft errors before each handshake
-- ends, read when the connection is opened), macs, host, busy, udp (fake
-- UDP options).
local function lost_mac(hub_list, extra)
    extra = extra or {}
    local sched = Fakes.scheduler()
    local sock, conn = Fakes.socket({ refuse = extra.refuse or function(ip) return ip == "10.0.0.2" end })
    Fakes.udp(sock, extra.udp)
    sock.on_udp = function(udp)
        udp.on_send = function(u, data, ip)
            if ip ~= "255.255.255.255" then
                return
            end
            for _, h in ipairs(hub_list) do
                u:answer(Fakes.hub_answer(Fakes.nonce_of(data), { fp = h[2] }), h[1])
            end
        end
    end
    local busy = extra.busy or function() return false end
    local finder = Discovery.Finder.new{
        socket = sock, now = sched.now, schedule = sched.schedule, unschedule = sched.unschedule, busy = busy,
    }
    local saved = {}
    local macs = extra.macs or Fakes.macs()
    local c = SyncClient.new{
        socket = sock,
        ssl = Fakes.ssl({ fingerprint = extra.fingerprint, handshake = extra.handshake }),
        macs = macs,
        now = sched.now,
        busy = busy,
        finder = finder,
        on_address = function(host) saved[#saved + 1] = host end,
    }
    c:set_address(extra.host or "10.0.0.2", 8788)
    c:resolve_host()
    -- Runs the client's main loop passes and the scheduled ticks for dt
    -- seconds.
    local function run(dt)
        local target = sched.t + dt
        repeat
            c:waitEvent()
            sched.advance(0.05)
        until sched.t >= target - 1e-9
        c:waitEvent()
    end
    return c, { sock = sock, conn = conn, sched = sched, saved = saved, macs = macs, run = run }
end

-- Soft errors that keep a handshake going for about n main loop passes.
local function slow(n)
    local list = {}
    for i = 1, n do
        list[i] = "wantread"
    end
    return list
end

T.case("the Mac in use found at a new address is used, and saved only after the handshake there", function()
    local c, env = lost_mac({ { "10.0.0.7", FP } }, { handshake = slow(3) })
    c:start()
    c:waitEvent()
    T.eq(env.conn.peer_ip, "10.0.0.2", "the saved address is tried first")
    env.run(1.9)
    T.eq(#env.sock.udps, 1, "the network was asked once")
    T.eq(env.conn.peer_ip, "10.0.0.2")
    env.sched.advance(0.15)
    c:waitEvent()
    T.eq(env.conn.peer_ip, "10.0.0.7", "the answer's source address is tried at once")
    T.eq(c.state, "connecting")
    T.eq(c.host, "10.0.0.2", "nothing is saved before the handshake")
    T.eq(#env.saved, 0)
    T.eq(env.macs.saves, 0)
    for _ = 1, 5 do c:waitEvent() end
    T.eq(c.state, "waiting")
    T.same(env.saved, { "10.0.0.7" })
    T.eq(c.host, "10.0.0.7")
    T.eq(c.ip, "10.0.0.7")
    T.eq(c.port, 8788, "the port searched on, never one from the answer")
    T.eq(env.macs:find(FP).seen, "10.0.0.7")
    T.eq(codec.decode(env.conn.sent:match("^(.-)\n")).token, Fakes.TOKEN)
    T.eq(c.block, nil)
end)

T.case("after the move the next reconnect goes straight to the new address, the Mac in use there", function()
    local c, env = lost_mac({ { "10.0.0.7", FP } })
    c:start()
    env.run(2.5)
    T.eq(c.state, "waiting")
    T.same(env.saved, { "10.0.0.7" })
    T.eq(env.macs:at_host("10.0.0.7").fingerprint, FP, "the Mac in use at the new address")
    local connects = #env.conn.connects
    c:reconnect()
    c:waitEvent()
    T.eq(env.conn.connects[connects + 1], "10.0.0.7", "no search needed to get there")
    for _ = 1, 3 do c:waitEvent() end
    T.eq(c.state, "waiting")
    T.eq(c.hint, nil)
    T.eq(#env.saved, 1, "nothing new to save")
end)

T.case("a move found while the pen is down is used at once but saved once the pen lifts", function()
    local near = false
    local c, env = lost_mac({ { "10.0.0.7", FP } }, { busy = function() return near end, handshake = slow(3) })
    c:start()
    env.run(2.05)
    T.eq(env.conn.peer_ip, "10.0.0.7")
    T.eq(c.state, "connecting")
    near = true
    for _ = 1, 5 do c:waitEvent() end
    T.eq(c.state, "waiting")
    T.eq(c.host, "10.0.0.7", "the switch happens at once")
    T.eq(#env.saved, 0, "no settings written while the pen is down")
    T.eq(env.macs.saves, 0)
    near = false
    c:waitEvent()
    T.same(env.saved, { "10.0.0.7" })
    T.eq(env.macs.saves, 1)
    T.eq(env.macs:find(FP).seen, "10.0.0.7")
end)

T.case("an address typed while a found one waits for the pen keeps the typed one", function()
    local near = false
    local c, env = lost_mac({ { "10.0.0.7", FP } }, { busy = function() return near end })
    c:start()
    env.run(2.05)
    near = true
    for _ = 1, 5 do c:waitEvent() end
    T.eq(c.host, "10.0.0.7")
    c:set_address("10.0.0.9", 8788)
    near = false
    c:waitEvent()
    T.eq(#env.saved, 0)
    T.eq(env.macs.saves, 0)
end)

T.case("an answer from a hub this tablet is not paired with is ignored", function()
    local c, env = lost_mac({ { "10.0.0.7", OTHER } })
    c:start()
    env.run(3)
    for _, ip in ipairs(env.conn.connects) do
        T.eq(ip, "10.0.0.2")
    end
    T.eq(c.host, "10.0.0.2")
    T.eq(#env.saved, 0)
end)

T.case("a fake answer with the right fingerprint leaves the saved address and raises no block", function()
    -- The address in the answer belongs to someone else, whose certificate
    -- is not the Mac's.
    local c, env = lost_mac({ { "10.0.0.66", FP } }, {
        fingerprint = function(ip) return ip == "10.0.0.66" and OTHER or FP end,
    })
    c:start()
    env.run(2.5)
    T.eq(env.conn.connects[#env.conn.connects], "10.0.0.66")
    T.eq(c.state, "offline")
    T.eq(c.block, nil)
    T.eq(c:blocked_reason(), nil)
    T.eq(c.host, "10.0.0.2")
    T.eq(c.ip, "10.0.0.2")
    T.eq(#env.saved, 0)
    T.eq(env.macs.saves, 0)
    T.eq(env.macs:find(FP).host, Fakes.HOST)
    -- The next attempt goes to the saved address again, after the back
    -- off, and asks again.
    env.run(6)
    local tried_saved = false
    for i = 3, #env.conn.connects do
        tried_saved = tried_saved or env.conn.connects[i] == "10.0.0.2"
    end
    T.truthy(tried_saved)
    T.eq(#env.sock.udps, 2)
end)

T.case("a fake answer pointing at a refusing or a different paired Mac's address changes nothing either", function()
    local other = { token = string.rep("8", 64), fingerprint = OTHER, hub = "Other", host = "10.0.0.3" }
    local c, env = lost_mac({ { "10.0.0.3", FP } }, {
        macs = Fakes.macs({ Fakes.pairing(), other }),
        fingerprint = function(ip) return ip == "10.0.0.3" and OTHER or FP end,
    })
    c:start()
    env.run(2.5)
    T.eq(env.conn.connects[#env.conn.connects], "10.0.0.3")
    T.eq(c.block, nil)
    T.eq(c.host, "10.0.0.2")
    T.eq(#env.saved, 0)
    local c2, env2 = lost_mac({ { "10.0.0.66", FP } }, {
        refuse = function(ip) return ip == "10.0.0.2" or ip == "10.0.0.66" end,
    })
    c2:start()
    env2.run(2.5)
    T.eq(env2.conn.connects[#env2.conn.connects], "10.0.0.66")
    T.eq(c2.state, "offline")
    T.eq(c2.block, nil)
    T.eq(c2.host, "10.0.0.2")
end)

T.case("no answer keeps trying the saved address with the usual back off", function()
    local c, env = lost_mac({})
    c:start()
    env.run(4)
    for _, ip in ipairs(env.conn.connects) do
        T.eq(ip, "10.0.0.2")
    end
    T.eq(c.block, nil)
    -- One search per attempt at most: attempts at 0, 1 and 3 seconds.
    T.eq(#env.conn.connects, 3)
    T.truthy(#env.sock.udps <= #env.conn.connects)
end)

T.case("a send error (Wi-Fi off) only costs the search", function()
    local c, env = lost_mac({ { "10.0.0.7", FP } }, { udp = { send_error = "Network is unreachable" } })
    c:start()
    env.run(2.5)
    for _, ip in ipairs(env.conn.connects) do
        T.eq(ip, "10.0.0.2")
    end
    T.eq(c.state, "offline")
    T.eq(c.block, nil)
end)

T.case("while the pen is near the search waits; the hint is used once it is away", function()
    local near = true
    local c, env = lost_mac({ { "10.0.0.7", FP } }, { busy = function() return near end })
    c:start()
    env.run(5)
    T.eq(#env.sock.udps, 0, "no search while the pen is near")
    near = false
    env.run(2.5)
    T.eq(c.host, "10.0.0.7")
    T.eq(c.state, "waiting")
end)

T.case("with no Mac in use the one paired Mac that answers is not switched to", function()
    local c, env = lost_mac({ { "10.0.0.7", FP } }, {
        host = "10.0.0.50",
        refuse = function(ip) return ip == "10.0.0.50" end,
    })
    c:start()
    env.run(4)
    T.truthy(#env.sock.udps >= 1, "the network was asked")
    for _, ip in ipairs(env.conn.connects) do
        T.eq(ip, "10.0.0.50")
    end
    T.eq(c.host, "10.0.0.50")
    T.eq(c.hint, nil)
    T.eq(#env.saved, 0)
end)

T.case("while connected to the saved address an answer changes nothing", function()
    local c, env = lost_mac({ { "10.0.0.7", FP } }, { refuse = function() return false end, handshake = slow(10) })
    c:start()
    env.run(0.2)
    T.truthy(env.sock.udps[1], "the search runs while the saved address connects")
    env.run(3)
    T.truthy(env.sock.udps[1].closed, "connecting ended the search")
    T.eq(c.hint, nil, "no hint stored")
    T.eq(c.host, "10.0.0.2")
    T.eq(c.state, "waiting")
    for _, ip in ipairs(env.conn.connects) do
        T.eq(ip, "10.0.0.2")
    end
end)

-- A client whose saved address 10.0.0.2 takes a long handshake that times
-- out, while the network says the Mac is at 10.0.0.7: the hint arrives
-- while that attempt still runs. Handshakes after that one are quick.
local function hint_while_connecting()
    local handshake = slow(400)
    local c, env = lost_mac({ { "10.0.0.7", FP } }, { refuse = function() return false end, handshake = handshake })
    c:start()
    env.run(2.2)
    for k in pairs(handshake) do
        handshake[k] = nil
    end
    return c, env
end

T.case("a hint that arrives while the saved address still connects is tried when that attempt fails", function()
    local c, env = hint_while_connecting()
    T.eq(c.state, "connecting")
    T.eq(env.conn.peer_ip, "10.0.0.2")
    T.eq(c.hint.ip, "10.0.0.7")
    env.run(3.5)
    T.eq(env.conn.connects[#env.conn.connects], "10.0.0.7")
    T.eq(c.state, "waiting")
    T.eq(c.host, "10.0.0.7")
end)

T.case("a stored hint is dropped with the connection: network down, reconnect, new address, stop", function()
    local actions = {
        mark_offline = function(c) c:mark_offline() end,
        reconnect = function(c) c:reconnect() end,
        set_address = function(c) c:set_address("10.0.0.9", 8788) end,
        stop = function(c) c:stop() end,
    }
    for name, act in pairs(actions) do
        local c = hint_while_connecting()
        T.truthy(c.hint, name)
        act(c)
        T.eq(c.hint, nil, name)
    end
end)

T.case("a running search ends with stop, hold, a block, new pairings, a new address and a connection", function()
    local cases = {
        stop = { act = function(c) c:stop() end },
        hold = { act = function(c) c:hold() end },
        pairings_changed = { act = function(c) c:pairings_changed() end },
        set_address = { act = function(c) c:set_address("10.0.0.9", 8788) end },
        -- The saved address answers with a certificate of no paired Mac.
        block = { extra = { refuse = function() return false end, handshake = slow(10),
            fingerprint = function() return OTHER end } },
        connected = { extra = { refuse = function() return false end, handshake = slow(10) } },
    }
    for name, case in pairs(cases) do
        local c, env = lost_mac({ { "10.0.0.7", FP } }, case.extra)
        c:start()
        env.run(0.2)
        local udp = env.sock.udps[1]
        T.truthy(udp and not udp.closed, name .. ": the search runs")
        if case.act then
            case.act(c)
        else
            env.run(1)
        end
        T.truthy(udp.closed, name .. ": the search was cancelled")
        -- Its ticks would have ended it with the answer by now; no main
        -- loop pass runs, so no new search starts.
        env.sched.advance(3)
        T.eq(c.hint, nil, name .. ": the answer never arrives")
    end
end)
