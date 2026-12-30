local T = require("helper")
local Fakes = require("fakes")
local SyncClient = require("kobodraw.sync")
local P = require("kobodraw.protocol")
local Ink = require("kobodraw.ink")
local codec = require("kobodraw.jsoncodec")
local X = require("kobodraw.excalidraw")

local fake_socket = Fakes.socket
local TOKEN = Fakes.TOKEN

local function sent_lines(conn)
    local out = {}
    for line in conn.sent:gmatch("(.-)\n") do
        out[#out + 1] = codec.decode(line)
    end
    return out
end

-- What a stroke starts with (Canvas:start_stroke).
local function stroke(id, updated)
    return X.freedraw(id, "#1e1e1e", 2, { 0 }, { 0 }, { 0.5 }, 1, updated)
end

-- A client on the fake socket, with a fake LuaSec and the fake hub's
-- pairing unless `extra` says otherwise: extra.ssl replaces the fake LuaSec
-- (false for none), extra.macs replaces the paired Macs.
local function new_client(sock, store, live, extra)
    extra = extra or {}
    local t = 0
    local ssl = extra.ssl
    if ssl == nil then ssl = Fakes.ssl() end
    local c = SyncClient.new{
        socket = sock,
        ssl = ssl or nil,
        macs = extra.macs or Fakes.macs(),
        now = function() return t end,
        store = store,
        live_note = function(id) return live and live.id == id and live or nil end,
    }
    c:set_address("10.0.0.2", 8788)
    c:resolve_host()
    return c, function(dt) t = t + dt end
end

-- A store whose note files are the texts in `raw`, loaded and encoded as
-- Store does.
local function fake_store(summaries, raw)
    return {
        list = function() local out = {} for i, s in ipairs(summaries) do out[i] = { id = s.id, updated = s.updated, sum = s.sum, files = s.files } end return out end,
        read_next = function() return false end,
        read_raw = function(_, id) return raw[id] end,
        load = function(_, id)
            if not raw[id] then
                return nil, "not found", "missing"
            end
            local t, err = codec.decode(raw[id])
            if not t then
                return nil, err, "json"
            end
            local note, derr = Ink.note_from_table(t)
            if not note then
                return nil, derr, "invalid"
            end
            return note
        end,
        encode = function(_, note) return codec.encode(note:to_table()) end,
        loads = function(self, id) return self:load(id) ~= nil end,
    }
end

T.case("hello is the first line and nothing else goes before welcome", function()
    local sock, conn = fake_socket()
    local c = new_client(sock, fake_store({}, {}))
    c:start()
    c:waitEvent()
    T.eq(c.state, "connecting")
    c:waitEvent()
    T.eq(c.state, "waiting")
    T.falsy(c:send({ t = "active", note = "x" }))
    c:waitEvent()
    local lines = sent_lines(conn)
    T.eq(#lines, 1)
    T.same(lines[1], P.hello(TOKEN))
end)

T.case("welcome resends missing and newer notes, live note first", function()
    local sock, conn = fake_socket()
    local live = Ink.new_note{ id = "live", name = "Live", created = 1, updated = 50 }
    local store = fake_store(
        { { id = "old", updated = 10 }, { id = "new", updated = 40 }, { id = "live", updated = 20 } },
        { new = '{"type":"excalidraw",\n"kobodraw":{"id":"new"}}' })
    local c, advance = new_client(sock, store, live)
    c:note_opened(live)
    c:start()
    c:waitEvent(); c:waitEvent()
    conn.inbox = '{"t":"welcome","proto":2,"known":[{"id":"old","updated":10},{"id":"live","updated":20}]}\n'
    for _ = 1, 4 do advance(0.01); c:waitEvent() end
    T.eq(c.state, "ready")
    local lines = sent_lines(conn)
    T.eq(lines[1].t, "hello")
    T.eq(lines[2].t, "active"); T.eq(lines[2].note, "live")
    T.eq(lines[3].t, "view"); T.eq(lines[3].note, "live"); T.eq(lines[3].zoom, 1)
    T.eq(lines[4].t, "note"); T.eq(lines[4].note.kobodraw.id, "live")
    T.eq(lines[5].t, "note"); T.eq(lines[5].note.kobodraw.id, "new")
    T.eq(#lines, 5)
end)

T.case("a note whose file broke after it was listed is not resent", function()
    local sock, conn = fake_socket()
    local raw = { new = '{"type":"excalidraw","kobodraw":{"id":"new"}}', other = '{"type":"excalidraw","kobodraw":{"id":"other"}}' }
    local store = fake_store({ { id = "new", updated = 40 }, { id = "other", updated = 30 } }, raw)
    local c, advance = new_client(sock, store)
    c:start()
    c:waitEvent(); c:waitEvent()
    -- The list (this fake's does not read the files) still names it; the
    -- file is cut short before its turn.
    raw.new = '{"type":"excalidraw","kobodraw":{"id":"new"},"elem'
    conn.inbox = '{"t":"welcome","proto":2,"known":[]}\n'
    for _ = 1, 5 do advance(0.01); c:waitEvent() end
    local ids = {}
    for line in conn.sent:gmatch("(.-)\n") do
        local l = codec.decode(line)
        T.truthy(l, "every line is whole JSON: " .. line)
        if l and l.t == "note" then
            ids[#ids + 1] = l.note.kobodraw.id
        end
    end
    T.same(ids, { "other" })
end)

T.case("stroke points stream in 50 ms batches and end", function()
    local sock, conn = fake_socket()
    local live = Ink.new_note{ id = "n1", created = 1, updated = 1 }
    local c, advance = new_client(sock, fake_store({}, {}), live)
    c:note_opened(live)
    c:start()
    c:waitEvent(); c:waitEvent()
    conn.inbox = '{"t":"welcome","proto":2,"known":[{"id":"n1","updated":1}]}\n'
    c:waitEvent()
    conn.sent = ""
    local buf = P.PointBuffer.new()
    c:stroke_begin("n1", stroke("s1", 5), buf)
    buf:push(10, 10, 0.5)
    c:waitEvent()
    for i = 1, 3 do buf:push(10 + i, 10, 0.5) end
    advance(0.01); c:waitEvent()
    advance(0.05); c:waitEvent()
    buf:push(20, 10, 0.5)
    c:stroke_end(77)
    c:waitEvent()
    local lines = sent_lines(conn)
    T.eq(lines[1].t, "begin"); T.eq(lines[1].el.id, "s1")
    T.eq(lines[2].t, "pts"); T.eq(#lines[2].points, 3)
    T.eq(lines[3].t, "pts"); T.same(lines[3].points[1], { 10, 0 })
    T.eq(lines[4].t, "end"); T.eq(lines[4].updated, 77)
end)

T.case("partial writes keep their offset", function()
    local sock, conn = fake_socket({ send_limit = 7 })
    local c = new_client(sock, fake_store({}, {}))
    c:start()
    for _ = 1, 40 do c:waitEvent() end
    T.eq(conn.sent, P.encode_line(P.hello(TOKEN)))
end)

T.case("refused connection backs off and stays offline", function()
    local sock = fake_socket({ refuse = true })
    local c, advance = new_client(sock, fake_store({}, {}))
    c:start()
    c:waitEvent(); c:waitEvent()
    T.eq(c.state, "offline")
    T.eq(c.next_try, 1)
    advance(0.5); c:waitEvent()
    T.eq(c.state, "offline")
    advance(0.6); c:waitEvent()
    T.eq(c.state, "connecting")
end)

T.case("the status says unreachable only while offline after nobody answered", function()
    local refuse = true
    local sock = fake_socket({ refuse = function() return refuse end })
    local c, advance = new_client(sock, fake_store({}, {}))
    c:start()
    T.eq(c:status().unreachable, false, "not before any attempt")
    c:waitEvent(); c:waitEvent()
    T.eq(c.state, "offline")
    T.eq(c:status().unreachable, true)
    advance(1.1); c:waitEvent()
    T.eq(c.state, "connecting")
    T.eq(c:status().unreachable, false, "a new attempt forgets it")
    c:waitEvent()
    T.eq(c:status().unreachable, true)
    refuse = false
    advance(3); c:waitEvent(); c:waitEvent()
    T.eq(c.state, "waiting")
    T.eq(c:status().unreachable, false, "connected")
end)

T.case("a Mac that answers but fails the handshake or the certificate is not unreachable", function()
    local c = new_client(fake_socket(), fake_store({}, {}), nil,
        { ssl = Fakes.ssl({ handshake_error = "handshake failure" }) })
    c:start()
    c:waitEvent(); c:waitEvent()
    T.eq(c.state, "offline")
    T.eq(c:status().unreachable, false)
    c = new_client(fake_socket(), fake_store({}, {}), nil, { ssl = Fakes.ssl({ fingerprint = string.rep("ef", 32) }) })
    c:start()
    c:waitEvent(); c:waitEvent()
    T.eq(c.state, "blocked")
    T.eq(c:status().unreachable, false)
end)

T.case("view messages are throttled and the last one always goes", function()
    local sock, conn = fake_socket()
    local live = Ink.new_note{ id = "n1", created = 1, updated = 1 }
    local c, advance = new_client(sock, fake_store({}, {}), live)
    c:note_opened(live)
    c:start()
    c:waitEvent(); c:waitEvent()
    conn.inbox = '{"t":"welcome","proto":2,"known":[{"id":"n1","updated":1}]}\n'
    c:waitEvent()
    conn.sent = ""
    for _ = 1, 10 do c:send_view(live, false); advance(0.05) end
    c:send_view(live, true)
    c:waitEvent()
    local lines = sent_lines(conn)
    T.eq(#lines, 4)
    T.eq(lines[4].t, "view"); T.eq(lines[4].zoom, 1)
    T.truthy(lines[4].scrollX ~= nil)
end)

local function ready_client()
    local sock, conn = fake_socket()
    local live = Ink.new_note{ id = "n1", created = 1, updated = 1 }
    local c, advance = new_client(sock, fake_store({}, {}), live)
    c:note_opened(live)
    c:start()
    c:waitEvent(); c:waitEvent()
    conn.inbox = '{"t":"welcome","proto":2,"known":[{"id":"n1","updated":1}]}\n'
    c:waitEvent()
    T.eq(c.state, "ready")
    return c, conn, live, advance
end

T.case("a reset connection while receiving counts as a disconnect", function()
    local c, conn = ready_client()
    conn.recv_error = "connection reset by peer"
    c:waitEvent()
    T.eq(c.state, "offline")
    T.truthy(conn.closed)
end)

T.case("a send error other than timeout counts as a disconnect", function()
    local c, conn, live = ready_client()
    conn.send_error = "No route to host"
    c:send({ t = "active", note = live.id })
    c:waitEvent()
    T.eq(c.state, "offline")
end)

T.case("a message that cannot be encoded is dropped, the rest go out", function()
    local c, conn, live = ready_client()
    conn.sent = ""
    c:send({ t = "view", note = live.id, scrollX = 0 / 0, scrollY = 0, zoom = 1 })
    c:send({ t = "active", note = live.id })
    c:waitEvent()
    local lines = sent_lines(conn)
    T.eq(#lines, 1)
    T.eq(lines[1].t, "active")
    T.eq(c.state, "ready")
end)

T.case("a host name is looked up once, not on every reconnect", function()
    local sock = fake_socket({ refuse = true })
    local t = 0
    local c = SyncClient.new{
        socket = sock,
        ssl = Fakes.ssl(),
        macs = Fakes.macs(),
        now = function() return t end,
        store = fake_store({}, {}),
    }
    c:set_address("hub.lan", 8788)
    T.truthy(c:resolve_host())
    T.truthy(c:resolve_host())
    T.eq(sock.lookups, 1)
    c:start()
    for _ = 1, 5 do
        c:waitEvent(); c:waitEvent()
        t = t + 11
    end
    T.eq(sock.lookups, 1)
    c:set_address("nowhere.lan", 8788)
    T.falsy(c:resolve_host())
    c:waitEvent()
    T.eq(c.state, "offline")
end)

T.case("reconnect drops the old socket and tries again at once", function()
    local c, conn = ready_client()
    c:reconnect()
    T.truthy(conn.closed)
    T.eq(c.state, "offline")
    T.eq(c.next_try, 0)
end)

T.case("mark_offline closes the socket", function()
    local c, conn = ready_client()
    c:mark_offline()
    T.truthy(conn.closed)
    T.eq(c.state, "offline")
end)

T.case("welcome.hover turns hover streaming on", function()
    local sock, conn = fake_socket()
    local c = new_client(sock, fake_store({}, {}))
    c:start()
    c:waitEvent(); c:waitEvent()
    T.falsy(c:wants_hover())
    conn.inbox = '{"t":"welcome","proto":2,"known":[],"hover":true}\n'
    c:waitEvent()
    T.eq(c.state, "ready")
    T.truthy(c:wants_hover())
end)

T.case("the screen size is sent after welcome and again when it changes", function()
    local sock, conn = fake_socket()
    local c = new_client(sock, fake_store({}, {}))
    c:set_screen(1264, 1680)
    c:start()
    c:waitEvent(); c:waitEvent()
    conn.inbox = '{"t":"welcome","proto":2,"known":[]}\n'
    c:waitEvent(); c:waitEvent()
    local lines = sent_lines(conn)
    T.same(lines[#lines], { t = "screen", w = 1264, h = 1680 })
    c:set_screen(1680, 1264)
    c:waitEvent()
    lines = sent_lines(conn)
    T.same(lines[#lines], { t = "screen", w = 1680, h = 1264 })
end)

T.case("hover is off when welcome does not mention it", function()
    local c = ready_client()
    T.falsy(c:wants_hover())
end)

T.case("hover_on toggles hover streaming", function()
    local c, conn = ready_client()
    conn.inbox = '{"t":"hover_on","on":true}\n'
    c:waitEvent()
    T.truthy(c:wants_hover())
    conn.inbox = '{"t":"hover_on","on":false}\n'
    c:waitEvent()
    T.falsy(c:wants_hover())
end)

T.case("a disconnect turns hover streaming off", function()
    local c, conn = ready_client()
    conn.inbox = '{"t":"hover_on","on":true}\n'
    c:waitEvent()
    T.truthy(c:wants_hover())
    c:reconnect()
    T.falsy(c.hover_wanted)
    T.falsy(c:wants_hover())
end)

T.case("a background line goes to on_background", function()
    local c, conn = ready_client()
    local got = {}
    c.on_background = function(msg) got[#got + 1] = msg end
    conn.inbox = '{"t":"background","note":"n1","rev":3,"w":1264,"h":1680}\n'
        .. '{"t":"background","note":"n1","rev":4,"cleared":true}\n'
        .. '{"t":"background","note":"n1","error":"The Mac screen picture needs the Hammerspoon overlay on the Mac."}\n'
    c:waitEvent()
    T.eq(#got, 3)
    T.eq(got[1].note, "n1")
    T.eq(got[1].w, 1264); T.eq(got[1].h, 1680); T.eq(got[1].rev, 3)
    T.eq(got[2].cleared, true); T.eq(got[2].rev, 4)
    T.eq(got[3].error, "The Mac screen picture needs the Hammerspoon overlay on the Mac.")
end)

T.case("a background line without a handler is ignored", function()
    local c, conn = ready_client()
    conn.inbox = '{"t":"background","note":"n1","rev":4,"cleared":true}\n'
    c:waitEvent()
    T.eq(c.state, "ready")
end)

T.case("status is reported once per change, not on every pass", function()
    local c = ready_client()
    local seen = {}
    c.on_status = function(s) seen[#seen + 1] = s.state .. ":" .. s.queued end
    for _ = 1, 5 do c:waitEvent() end
    T.same(seen, { "ready:0" })
    c:stop()
    T.same(seen, { "ready:0", "off:0" })
    -- What PageNotes.send_after asks: was the hub there, is anything new.
    T.eq(c.was_ready, true)
    T.eq(c.unsent, false)
    c:send_saved("n")
    T.eq(c.unsent, true)
    c:stop()
    T.eq(c.was_ready, false)
    T.eq(c.unsent, true, "still")
end)

T.case("stopped with a note still to go whole, or before the comparison, something is unsent", function()
    local c = ready_client()
    c.busy = function() return true end
    c:send_saved("n1")
    c:waitEvent()
    c:stop()
    T.eq(c.was_ready, true)
    T.eq(c.unsent, true, "a note waited for the pen")
    c = ready_client()
    c.welcome = { known = {} }
    c:stop()
    T.eq(c.unsent, true, "the notes were not compared yet")
end)

local function ready_client(live, store, busy)
    local sock, conn = fake_socket()
    local c, advance = new_client(sock, store, live)
    c.busy = busy or function() return false end
    if live then c:note_opened(live) end
    c:start()
    c:waitEvent(); c:waitEvent()
    conn.inbox = '{"t":"welcome","proto":2,"known":[]}\n'
    advance(0.01); c:waitEvent()
    return c, conn, advance
end

T.case("a hub that gives no sums gets the open note after welcome even when it has the same time", function()
    local sock, conn = fake_socket()
    local live = Ink.new_note{ id = "live", name = "Live", created = 1, updated = 50 }
    local c, advance = new_client(sock, fake_store({ { id = "live", updated = 50 } }, {}), live)
    c:note_opened(live)
    c:start()
    c:waitEvent(); c:waitEvent()
    conn.inbox = '{"t":"welcome","proto":2,"known":[{"id":"live","updated":50}]}\n'
    for _ = 1, 4 do advance(0.01); c:waitEvent() end
    local lines = sent_lines(conn)
    T.eq(lines[#lines].t, "note")
    T.eq(lines[#lines].note.kobodraw.id, "live")
end)

T.case("changes to the open note made on the computer go to on_remote", function()
    local live = Ink.new_note{ id = "live", name = "Live", created = 1, updated = 50 }
    local c, conn, advance = ready_client(live)
    local got = {}
    c.on_remote = function(msg) got[#got + 1] = msg end
    conn.inbox = '{"t":"update","note":"live","el":{"id":"m1","type":"rectangle"}}\n'
        .. '{"t":"delete","note":"live","ids":["s1"]}\n'
        .. '{"t":"note","note":{"type":"excalidraw","kobodraw":{"id":"live"}}}\n'
        .. '{"t":"update","note":"other","el":{"id":"m2","type":"rectangle"}}\n'
    advance(0.01); c:waitEvent()
    T.eq(#got, 3)
    T.eq(got[1].t, "update"); T.eq(got[1].el.id, "m1")
    T.eq(got[2].t, "delete"); T.eq(got[2].ids[1], "s1")
    T.eq(got[3].t, "note"); T.eq(got[3].note.kobodraw.id, "live")
end)

T.case("changes from the hub wait while the pen is near and keep their order", function()
    local live = Ink.new_note{ id = "live", name = "Live", created = 1, updated = 50 }
    local near = true
    local c, conn, advance = ready_client(live, nil, function() return near end)
    local got = {}
    c.on_remote = function(msg) got[#got + 1] = msg.el.id end
    conn.inbox = '{"t":"update","note":"live","el":{"id":"m1","type":"rectangle"}}\n{"t":"hover_on","on":true}\n'
    advance(0.01); c:waitEvent()
    T.eq(#got, 0)
    T.truthy(c.hover_wanted)
    near = false
    conn.inbox = '{"t":"update","note":"live","el":{"id":"m2","type":"rectangle"}}\n'
    advance(0.01); c:waitEvent()
    T.eq(table.concat(got, ","), "m1,m2")
end)

T.case("changes from the hub to notes that are not open go to the store, one write per note", function()
    local writes = {}
    local store = fake_store({}, {})
    store.apply_remote = function(_, id, msgs)
        local kinds = {}
        for i, m in ipairs(msgs) do kinds[i] = m.t end
        writes[#writes + 1] = id .. ":" .. table.concat(kinds, "+")
    end
    local c, conn, advance = ready_client(nil, store)
    conn.inbox = '{"t":"note","note":{"type":"excalidraw","kobodraw":{"id":"shelved"}}}\n'
        .. '{"t":"update","note":"other","el":{"id":"m0","type":"rectangle"}}\n'
        .. '{"t":"update","note":"shelved","el":{"id":"m1","type":"rectangle"}}\n'
        .. '{"t":"delete","note":"shelved","ids":["m1"]}\n'
        -- An id is a file name: one that leaves the notes folder is not.
        .. '{"t":"update","note":"../other","el":{"id":"m2","type":"rectangle"}}\n'
        .. '{"t":"note","note":{"type":"excalidraw","kobodraw":{"id":"a/b"}}}\n'
    advance(0.01); c:waitEvent()
    T.eq(table.concat(writes, ","), "shelved:note+update+delete,other:update")
end)

-- A client connected with `live` open, to a hub whose welcome lists `known`,
-- and the store's notes `summaries` with the texts `raw`. Third: runs
-- passes and returns the lines the tablet sent since the last time, but
-- for active, view and hello lines.
local function agreed_client(live, known, summaries, raw)
    local sock, conn = fake_socket()
    local c, advance = new_client(sock, fake_store(summaries or {}, raw or {}), live)
    c:note_opened(live)
    c:start()
    c:waitEvent(); c:waitEvent()
    local function welcome(list)
        conn.inbox = conn.inbox .. codec.encode(codec.object({ proto = 3, sums = true, known = codec.array(list) }))
            :gsub("^{", '{"t":"welcome",') .. "\n"
    end
    welcome(known)
    local seen = 0
    local function sent(dt)
        for _ = 1, 5 do advance(dt or 0.01); c:waitEvent() end
        local out, all = {}, sent_lines(conn)
        for i = seen + 1, #all do
            local m = all[i]
            if m.t ~= "active" and m.t ~= "view" and m.t ~= "hello" then out[#out + 1] = m end
        end
        seen = #all
        return out
    end
    return c, conn, sent, welcome
end

local function kinds(lines)
    local out = {}
    for i, m in ipairs(lines) do
        out[i] = m.t == "note" and "note " .. m.note.kobodraw.id or m.t
    end
    return table.concat(out, ",")
end

local function live_note()
    local note = Ink.new_note{ id = "live", name = "Live", created = 1, updated = 50 }
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 100) }))
    note.updated = 50
    return note
end

T.case("notes the hub holds the same are not sent, at the welcome or when they open", function()
    local live = live_note()
    local c, _, sent, welcome = agreed_client(live, { { id = "live", updated = 50, sum = live:sum() },
        { id = "p4", updated = 1, sum = "0:811c9dc5" } }, { { id = "live", updated = 50, sum = "stale" },
        { id = "p4", updated = 1, sum = "0:811c9dc5" } })
    T.eq(kinds(sent()), "")
    c:note_opened(Ink.new_note{ id = "p4", created = 1, updated = 1 })
    c:note_opened(live)
    T.eq(kinds(sent()), "")
    -- No whole copy with time either, also after a change told by lines.
    live:touch(60)
    c:note_changed(live)
    T.eq(kinds(sent(30)), "touch")
    T.eq(kinds(sent(30)), "")
    -- A new note goes whole once, before it is active.
    local fresh = Ink.new_note{ id = "fresh", created = 1, updated = 70 }
    c:note_opened(fresh)
    T.eq(kinds(sent()), "note fresh")
    c:note_opened(live)
    c:note_opened(fresh)
    T.eq(kinds(sent()), "")
    -- Asked to connect while connected: hello again, and a fresh compare.
    c:connect_now()
    T.eq(kinds(sent()), "")
    welcome({ { id = "live", updated = 60, sum = "1:00000000" }, { id = "p4", updated = 1, sum = "0:811c9dc5" } })
    T.eq(kinds(sent()), "note live")
end)

T.case("connect_now while connected says hello again on the same connection", function()
    local live = live_note()
    local c, conn, sent = agreed_client(live, { { id = "live", updated = 50, sum = live:sum() } })
    sent()
    conn.sent = ""
    c:connect_now()
    c:waitEvent()
    T.same(sent_lines(conn), { P.hello(TOKEN) })
    T.falsy(conn.closed)
end)

T.case("a note the Mac changed goes at the welcome though its own time is the same", function()
    local live = live_note()
    local raw = { p4 = '{"type":"excalidraw","kobodraw":{"id":"p4"},"elements":[]}' }
    local _, __, sent = agreed_client(live, { { id = "live", updated = 50, sum = "1:00000000" },
        { id = "p4", updated = 1, sum = "2:00000000" }, { id = "p5", updated = 1, sum = "0:811c9dc5" } },
        { { id = "live", updated = 50, sum = live:sum() }, { id = "p4", updated = 1, sum = "0:811c9dc5" },
            { id = "p5", updated = 1, sum = "0:811c9dc5" } }, raw)
    T.eq(kinds(sent()), "note live,note p4")
end)

T.case("the comparison waits for the pen and counts the changes that came before the welcome", function()
    local live = live_note()
    local c, conn, sent, welcome = agreed_client(live, { { id = "live", updated = 50, sum = live:sum() } })
    c.on_remote = function(msg) live:apply_remote(msg) end
    sent()
    local near = true
    c.busy = function() return near end
    local mac = X.box("m1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 200)
    local after = live_note()
    after:put_remote(mac)
    conn.inbox = conn.inbox .. codec.encode(codec.object({ note = "live", el = mac })):gsub("^{", '{"t":"update",') .. "\n"
    welcome({ { id = "live", updated = 50, sum = after:sum() } })
    local list, listed = c.store.list, 0
    c.store.list = function(...) listed = listed + 1 return list(...) end
    T.eq(kinds(sent()), "")
    T.eq(listed, 0, "no note is read while the pen is near")
    near = false
    T.eq(kinds(sent()), "", "the change is in before the comparison")
    T.eq(listed, 1)
    T.truthy(live.by_id.m1)
end)

T.case("notes the index lacks are read one in each pass before the comparison", function()
    local live = live_note()
    local c, conn, _, welcome = agreed_client(live, { { id = "live", updated = 50, sum = live:sum() } })
    local left = 3
    c.store.read_next = function()
        if left == 0 then return false end
        left = left - 1
        return true
    end
    welcome({})
    for want = 2, 0, -1 do
        c:waitEvent()
        T.eq(left, want)
        T.falsy(conn.sent:find('"t":"note"', 1, true), "nothing goes before")
    end
    c:waitEvent(); c:waitEvent()
    T.truthy(conn.sent:find('"t":"note"', 1, true))
end)

T.case("a change no line tells sends the note whole, once", function()
    local live = live_note()
    local raw = { p4 = '{"type":"excalidraw","kobodraw":{"id":"p4"},"elements":[]}' }
    local c, _, sent = agreed_client(live, { { id = "live", updated = 50, sum = live:sum() },
        { id = "p4", updated = 1, sum = "0:811c9dc5" } }, { { id = "p4", updated = 1, sum = "0:811c9dc5" } }, raw)
    T.eq(kinds(sent()), "")
    c:send_saved("p4")
    c:send_saved("p4")
    c:send_saved("live")
    T.eq(kinds(sent()), "note p4,note live")
    T.eq(kinds(sent()), "")
    -- It opens before its turn: whole then, and not again.
    c:send_saved("live")
    c:note_opened(live)
    T.eq(kinds(sent()), "note live")
end)

T.case("touch goes once for each new time, a rename as a line of its own", function()
    local live = live_note()
    local c, _, sent = agreed_client(live, { { id = "live", updated = 50, sum = live:sum() } })
    sent()
    live.updated = 60
    c:note_changed(live)
    c:note_changed(live)
    local lines = sent()
    T.same(lines, { { t = "touch", note = "live", updated = 60 } })
    live.updated = 61
    c:note_changed(live)
    T.eq(kinds(sent()), "touch")
    live.name, live.updated = "Other", 62
    c:note_renamed(live)
    T.same(sent(), { { t = "rename", note = "live", name = "Other" }, { t = "touch", note = "live", updated = 62 } })
    -- One the hub is not known to hold goes whole, with its name.
    local fresh = Ink.new_note{ id = "fresh", created = 1, updated = 70 }
    c:note_changed(fresh)
    T.eq(kinds(sent()), "")
end)

T.case("changes to a note that is not open wait while the pen is near", function()
    local writes = 0
    local store = fake_store({}, {})
    store.apply_remote = function() writes = writes + 1 end
    local near = true
    local c, conn, advance = ready_client(nil, store)
    c.busy = function() return near end
    conn.inbox = '{"t":"update","note":"shelved","el":{"id":"m1","type":"rectangle"}}\n'
    advance(0.01); c:waitEvent()
    T.eq(writes, 0)
    near = false
    advance(0.01); c:waitEvent()
    T.eq(writes, 1)
end)

T.case("a cancelled stroke is deleted on the hub only when the hub heard of it", function()
    local live = Ink.new_note{ id = "live", name = "Live", created = 1, updated = 50 }
    local c, conn, advance = ready_client(live)
    local points = P.PointBuffer.new()
    points:push(1, 2, 0.5)
    c:stroke_begin("live", stroke("s1", 5), points)
    c:stroke_cancel()
    advance(0.1); c:waitEvent()
    local before = #sent_lines(conn)
    c:stroke_begin("live", stroke("s2", 6), points)
    advance(0.1); c:waitEvent()
    c:stroke_cancel()
    advance(0.1); c:waitEvent()
    local lines = sent_lines(conn)
    T.eq(#lines, before + 2)
    T.eq(lines[#lines - 1].t, "begin")
    T.eq(lines[#lines].t, "delete"); T.eq(lines[#lines].ids[1], "s2"); T.eq(lines[#lines].at, 7)
    c:stroke_end(9)
    advance(0.1); c:waitEvent()
    T.eq(#sent_lines(conn), before + 2)
end)

-- TLS, tokens and the blocked state.

local function passes(c, n, advance, dt)
    for __ = 1, n do
        if advance then advance(dt or 0.05) end
        c:waitEvent()
    end
end

-- Makes every later wrap of `ssl` show a certificate with fingerprint fp.
local function answer_with(ssl, fp)
    local wrap = ssl.wrap
    ssl.wrap = function(tcp, params)
        local wrapped = wrap(tcp, params)
        if wrapped then
            wrapped.getpeercertificate = function()
                return { digest = function() return fp end }
            end
        end
        return wrapped
    end
end

local SECOND = { token = string.rep("9", 64), fingerprint = Fakes.OTHER_FINGERPRINT, hub = "Office Mac", host = "10.0.0.9" }

T.case("nothing is sent until the TLS handshake finishes, then hello with the token", function()
    local sock, conn = fake_socket()
    local ssl = Fakes.ssl({ handshake = { "wantread", "wantwrite", "wantread" } })
    local c, advance = new_client(sock, fake_store({}, {}), nil, { ssl = ssl })
    c:start()
    passes(c, 4, advance)
    T.eq(c.state, "connecting")
    T.eq(conn.sent, "")
    passes(c, 1, advance)
    T.eq(c.state, "waiting")
    T.eq(conn.handshakes, 4)
    local lines = sent_lines(conn)
    T.eq(#lines, 1)
    T.eq(lines[1].t, "hello"); T.eq(lines[1].proto, 3); T.eq(lines[1].token, TOKEN)
end)

T.case("a handshake that fails backs off and tries again", function()
    local sock, conn = fake_socket()
    local c, advance = new_client(sock, fake_store({}, {}), nil, { ssl = Fakes.ssl({ handshake_error = "handshake failure" }) })
    c:start()
    passes(c, 2, advance, 0.01)
    T.eq(c.state, "offline")
    T.truthy(conn.closed)
    T.eq(c:status().reason, nil)
    passes(c, 2, advance, 1)
    T.eq(sock.opened, 2)
end)

T.case("any paired Mac's certificate is accepted and its own token is sent", function()
    local sock, conn = fake_socket()
    local ssl = Fakes.ssl({ fingerprint = Fakes.OTHER_FINGERPRINT })
    local macs = Fakes.macs({ Fakes.pairing(), SECOND })
    local c, advance = new_client(sock, fake_store({}, {}), nil, { ssl = ssl, macs = macs })
    c:start()
    passes(c, 2, advance)
    T.eq(c.state, "waiting")
    T.eq(sent_lines(conn)[1].token, SECOND.token)
    T.eq(c.mac.hub, "Office Mac")
    T.eq(macs:find(SECOND.fingerprint).seen, Fakes.HOST)
    T.eq(macs:at_host(Fakes.HOST).hub, "Office Mac")
end)

T.case("switching addresses between two paired Macs needs no new pairing", function()
    local sock, conn = fake_socket()
    local ssl = Fakes.ssl()
    local macs = Fakes.macs({ Fakes.pairing(), SECOND })
    local c, advance = new_client(sock, fake_store({}, {}), nil, { ssl = ssl, macs = macs })
    c:start()
    passes(c, 2, advance)
    T.eq(sent_lines(conn)[1].token, TOKEN)
    answer_with(ssl, SECOND.fingerprint)
    conn.sent = ""
    c:set_address("10.0.0.9", 8788)
    c:resolve_host()
    passes(c, 2, advance)
    T.eq(c.state, "waiting")
    T.eq(sent_lines(conn)[1].token, SECOND.token)
    answer_with(ssl, Fakes.FINGERPRINT)
    conn.sent = ""
    c:set_address(Fakes.HOST, 8788)
    c:resolve_host()
    passes(c, 2, advance)
    T.eq(sent_lines(conn)[1].token, TOKEN)
    T.eq(macs:count(), 2)
end)

T.case("an unknown certificate where a Mac was paired is a changed certificate", function()
    local sock, conn = fake_socket()
    local ssl = Fakes.ssl({ fingerprint = string.rep("ef", 32) })
    local c, advance = new_client(sock, fake_store({}, {}), nil, { ssl = ssl })
    local seen = {}
    c.on_status = function(st) seen[#seen + 1] = st.state .. ":" .. tostring(st.reason) end
    c:start()
    passes(c, 2, advance)
    T.eq(c.state, "blocked")
    T.eq(c:status().reason, "cert_changed")
    T.eq(c:blocked_reason(), "cert_changed")
    T.eq(conn.sent, "")
    T.truthy(conn.closed)
    T.eq(seen[#seen], "blocked:cert_changed")
    passes(c, 5, advance, 30)
    c:connect_now()
    c:reconnect()
    passes(c, 3, advance)
    T.eq(sock.opened, 1)
    c:stop()
    c:start()
    T.eq(c.state, "blocked")
end)

T.case("an unknown certificate at an address with no paired Mac says so", function()
    local sock = fake_socket()
    local ssl = Fakes.ssl({ fingerprint = string.rep("ef", 32) })
    local c, advance = new_client(sock, fake_store({}, {}), nil, { ssl = ssl })
    c:set_address("10.0.0.50", 8788)
    c:resolve_host()
    c:start()
    passes(c, 2, advance)
    T.eq(c.state, "blocked")
    T.eq(c:status().reason, "unknown_mac")
end)

T.case("retry tries once more after an unknown certificate, and only once", function()
    local sock = fake_socket()
    local ssl = Fakes.ssl({ fingerprint = string.rep("ef", 32) })
    local c, advance = new_client(sock, fake_store({}, {}), nil, { ssl = ssl })
    c:start()
    passes(c, 2, advance)
    T.eq(c:status().reason, "cert_changed")
    c:retry()
    T.eq(c.state, "offline")
    passes(c, 2, advance)
    T.eq(sock.opened, 2)
    T.eq(c:status().reason, "cert_changed")
    passes(c, 5, advance, 30)
    T.eq(sock.opened, 2)
    answer_with(ssl, Fakes.FINGERPRINT)
    c:retry()
    passes(c, 2, advance)
    T.eq(c.state, "waiting")
end)

T.case("a new hub address lifts a stop caused by an unknown certificate", function()
    local sock = fake_socket()
    local c, advance = new_client(sock, fake_store({}, {}), nil, { ssl = Fakes.ssl({ fingerprint = string.rep("ef", 32) }) })
    c:start()
    passes(c, 2, advance)
    T.eq(c.state, "blocked")
    c:set_address("10.0.0.3", 8788)
    T.eq(c.state, "offline")
    T.eq(c:status().reason, nil)
end)

T.case("a new pairing lifts the stop and is used at once", function()
    local sock, conn = fake_socket()
    local macs = Fakes.macs()
    local c, advance = new_client(sock, fake_store({}, {}), nil, { ssl = Fakes.ssl({ fingerprint = Fakes.OTHER_FINGERPRINT }), macs = macs })
    c:start()
    passes(c, 2, advance)
    T.eq(c.state, "blocked")
    macs:add({ token = SECOND.token, fingerprint = SECOND.fingerprint, hub = "New Mac", host = Fakes.HOST })
    c:pairings_changed()
    T.eq(c.state, "offline")
    passes(c, 2, advance)
    T.eq(c.state, "waiting")
    T.eq(sent_lines(conn)[1].token, SECOND.token)
end)

T.case("a denied token forgets that Mac, stops connecting and drops the rest of the input", function()
    local sock, conn = fake_socket()
    local macs = Fakes.macs({ Fakes.pairing(), SECOND })
    local c, advance = new_client(sock, fake_store({}, {}), nil, { macs = macs })
    local got = {}
    c.on_background = function(msg) got[#got + 1] = msg end
    c:start()
    passes(c, 2, advance)
    T.eq(c.state, "waiting")
    local saves = macs.saves
    conn.inbox = '{"t":"denied","reason":"unknown_token"}\n{"t":"background","note":"n1","rev":1,"w":1,"h":1}\n'
    passes(c, 1, advance)
    T.eq(c.state, "blocked")
    T.eq(c:status().reason, "denied")
    T.truthy(conn.closed)
    T.eq(#got, 0)
    T.eq(macs:find(Fakes.FINGERPRINT), nil)
    T.truthy(macs:find(SECOND.fingerprint))
    T.eq(macs.saves, saves + 1)
    c:retry()
    passes(c, 5, advance, 30)
    T.eq(sock.opened, 1)
    T.eq(c:status().reason, "denied")
end)

T.case("a forgotten tablet is cut off while connected", function()
    local c, conn = ready_client()
    conn.inbox = '{"t":"denied","reason":"forgotten"}\n'
    c:waitEvent()
    T.eq(c.state, "blocked")
    T.eq(c:status().reason, "denied")
    T.eq(c.macs:count(), 0)
    T.falsy(c:send({ t = "active", note = "n1" }))
end)

T.case("without a paired Mac nothing connects and the status says not paired", function()
    local sock = fake_socket()
    local macs = Fakes.macs({})
    local c, advance = new_client(sock, fake_store({}, {}), nil, { macs = macs })
    T.eq(c:blocked_reason(), "not_paired")
    c:start()
    passes(c, 3, advance)
    T.eq(c.state, "blocked")
    T.eq(c:status().reason, "not_paired")
    T.eq(sock.opened, 0)
    macs:add(Fakes.pairing())
    c:pairings_changed()
    passes(c, 2, advance)
    T.eq(c.state, "waiting")
end)

T.case("without LuaSec nothing connects and the status says so", function()
    local sock = fake_socket()
    local c, advance = new_client(sock, fake_store({}, {}), nil, { ssl = false })
    c:start()
    passes(c, 3, advance)
    T.eq(c.state, "blocked")
    T.eq(c:status().reason, "no_tls")
    T.eq(sock.opened, 0)
end)

T.case("hold closes the connection and keeps it closed until release", function()
    local c, conn, advance = ready_client()
    c:hold()
    T.truthy(conn.closed)
    T.eq(c.state, "offline")
    for __ = 1, 5 do advance(30); c:waitEvent() end
    T.eq(c.state, "offline")
    c:release()
    advance(0.01); c:waitEvent(); c:waitEvent()
    T.eq(c.state, "waiting")
end)

T.case("background lines wait while the pen is near and come after the pen lifts", function()
    local near = true
    local c, conn, advance = ready_client(nil, nil, function() return near end)
    local got = {}
    c.on_background = function(msg) got[#got + 1] = msg.rev end
    conn.inbox = '{"t":"background","note":"n1","rev":1794390000123,"w":1264,"h":1680}\n'
    advance(0.01); c:waitEvent()
    T.eq(#got, 0)
    near = false
    advance(0.01); c:waitEvent()
    T.eq(#got, 1)
    T.eq(got[1], 1794390000123)
end)

-- Background images on their own connection.

local function image_reply(head, body)
    return codec.encode(head) .. "\n" .. (body or "")
end

-- A ready client whose next blocking connection answers with `reply`.
local function client_for_fetch(reply, extra)
    local sock, conn = fake_socket()
    local c, advance = new_client(sock, fake_store({}, {}), nil, extra)
    c:start()
    passes(c, 2, advance)
    conn.inbox = '{"t":"welcome","proto":3,"known":[]}\n'
    passes(c, 1, advance)
    T.eq(c.state, "ready")
    conn.sent = ""
    conn.reads = {}
    conn.inbox = reply
    return c, conn, sock
end

T.case("get_background sends the token and reads exactly size bytes after the header", function()
    local body = string.rep("\137PNG\r\n\26\n", 20000)
    local reply = image_reply({ t = "image", note = "n1", rev = 5, type = "image/png", size = #body, w = 1264, h = 1680 }, body)
    local c, conn = client_for_fetch(reply .. "extra bytes after the image")
    local link_before = c.link
    local image, failure = c:fetch_background("n1", 3)
    T.eq(failure, nil)
    T.eq(#image.data, #body)
    T.eq(image.data, body)
    T.eq(image.type, "image/png")
    T.eq(image.rev, 5); T.eq(image.w, 1264); T.eq(image.h, 1680)
    T.same(sent_lines(conn)[1], { t = "get_background", note = "n1", rev = 3, token = TOKEN })
    T.eq(conn.reads[1], "*l")
    for i = 2, #conn.reads do
        T.truthy(conn.reads[i] <= SyncClient.IMAGE_PIECE)
    end
    T.truthy(#conn.reads >= 4)
    T.eq(conn.inbox, "extra bytes after the image")
    T.truthy(conn.closed)
    T.eq(c.link, link_before)
end)

T.case("a background rev of Unix milliseconds goes out and comes back as plain digits", function()
    local rev = 1794390000123
    local reply = image_reply({ t = "image", note = "n1", rev = rev + 1, type = "image/png", size = 3, w = 1, h = 1 }, "abc")
    local c, conn = client_for_fetch(reply)
    local image = c:fetch_background("n1", rev)
    T.truthy(conn.sent:find('"rev":1794390000123}', 1, true), conn.sent)
    T.falsy(conn.sent:find("e+", 1, true))
    T.eq(image.rev, rev + 1)
end)

T.case("a rev that is not a whole number is not requested", function()
    local c, conn = client_for_fetch("")
    local image, failure = c:fetch_background("n1", 1.5)
    T.eq(image, nil)
    T.eq(failure.kind, "bad_reply")
    T.eq(conn.sent, "")
end)

T.case("a short image fails as lost", function()
    local reply = image_reply({ t = "image", note = "n1", rev = 5, type = "image/png", size = 1000, w = 1, h = 1 }, string.rep("x", 999))
    local c = client_for_fetch(reply)
    local image, failure = c:fetch_background("n1", 5)
    T.eq(image, nil)
    T.eq(failure.kind, "lost")
    T.truthy(failure.error:find("999 of 1000", 1, true))
end)

T.case("no image stored on the hub fails as missing", function()
    local c = client_for_fetch(image_reply({ t = "image", note = "n1", error = "no background" }))
    local image, failure = c:fetch_background("n1", 5)
    T.eq(image, nil)
    T.eq(failure.kind, "missing")
    T.eq(c.state, "ready")
end)

T.case("an image header with a bad size is a bad reply", function()
    for __, size in ipairs({ 0, -5, 1.5, SyncClient.MAX_IMAGE + 1 }) do
        local c = client_for_fetch(image_reply({ t = "image", note = "n1", rev = 1, size = size }))
        local image, failure = c:fetch_background("n1", 1)
        T.eq(image, nil)
        T.eq(failure.kind, "bad_reply")
    end
end)

T.case("a denied background request forgets the Mac and stops the stroke connection", function()
    local c, conn = client_for_fetch('{"t":"denied","reason":"forgotten"}\n')
    local image, failure = c:fetch_background("n1", 1)
    T.eq(image, nil)
    T.eq(failure.kind, "denied")
    T.eq(c.state, "blocked")
    T.eq(c:status().reason, "denied")
    T.eq(c.macs:count(), 0)
    T.truthy(conn.closed)
end)

T.case("an unknown certificate on the background connection stops everything", function()
    local sock, conn = fake_socket()
    local ssl = Fakes.ssl()
    local c, advance = new_client(sock, fake_store({}, {}), nil, { ssl = ssl })
    c:start()
    passes(c, 2, advance)
    conn.inbox = '{"t":"welcome","proto":3,"known":[]}\n'
    passes(c, 1, advance)
    answer_with(ssl, string.rep("ef", 32))
    conn.sent = ""
    local image, failure = c:fetch_background("n1", 1)
    T.eq(image, nil)
    T.eq(failure.kind, "cert_changed")
    T.eq(conn.sent, "")
    T.eq(c.state, "blocked")
    T.eq(c:status().reason, "cert_changed")
end)

-- The settings test.

local function test_with(reply, extra)
    extra = extra or {}
    local sock, conn = fake_socket(extra.socket)
    conn.inbox = reply or ""
    local ssl = extra.ssl
    if ssl == nil then ssl = Fakes.ssl(extra.ssl_opts) end
    local macs = extra.macs or Fakes.macs()
    local result = SyncClient.test_connection{
        net = { socket = sock, ssl = ssl or nil },
        host = extra.host or Fakes.HOST,
        port = 8788,
        macs = macs,
        timeout = 3,
    }
    return result, conn, macs
end

T.case("the settings test says hello with the token and counts the notes", function()
    local result, conn = test_with('{"t":"welcome","proto":3,"known":[{"id":"a","updated":1},{"id":"b","updated":2}]}\n')
    T.truthy(result.ok)
    T.eq(result.notes, 2)
    T.eq(result.proto, 3)
    T.eq(result.mac.hub, "Test Mac")
    T.same(sent_lines(conn)[1], P.hello(TOKEN))
    T.truthy(conn.closed)
end)

T.case("the settings test uses the token of the Mac that answered", function()
    local macs = Fakes.macs({ Fakes.pairing(), SECOND })
    local result, conn = test_with('{"t":"welcome","proto":3,"known":[]}\n',
        { macs = macs, host = "10.0.0.9", ssl_opts = { fingerprint = SECOND.fingerprint } })
    T.truthy(result.ok)
    T.eq(result.mac.hub, "Office Mac")
    T.eq(sent_lines(conn)[1].token, SECOND.token)
end)

T.case("the settings test reports denied and forgets that Mac", function()
    local result, __, macs = test_with('{"t":"denied","reason":"unknown_token"}\n')
    T.eq(result.kind, "denied")
    T.eq(macs:count(), 0)
end)

T.case("the settings test reports unknown certificates, a missing pairing and other failures", function()
    local result, conn = test_with("", { ssl_opts = { fingerprint = string.rep("ef", 32) } })
    T.eq(result.kind, "cert_changed")
    T.eq(conn.sent, "")
    T.eq(test_with("", { host = "10.0.0.50", ssl_opts = { fingerprint = string.rep("ef", 32) } }).kind, "unknown_mac")
    T.eq(test_with("", { macs = Fakes.macs({}) }).kind, "not_paired")
    T.eq(test_with("", { ssl = false }).kind, "no_tls")
    T.eq(test_with("", { socket = { refuse = true } }).kind, "connect")
    T.eq(test_with("").kind, "lost")
    T.eq(test_with("not json\n").kind, "bad_reply")
    T.eq(test_with('{"t":"ack"}\n').kind, "bad_reply")
end)

-- A round (SyncClient:sync): agreeing on every note while the screen waits.

-- A store with notes { id, updated } whose files hold a minimal document.
-- Merged copies from the hub are recorded in `merged`.
local function push_store(notes)
    local raw = {}
    for _, n in ipairs(notes) do
        raw[n.id] = '{"type":"excalidraw","kobodraw":{"id":"' .. n.id .. '","updated":' .. n.updated .. '}}'
    end
    local store = fake_store(notes, raw)
    store.merged, store.raw = {}, raw
    store.apply_remote = function(self, id)
        self.merged[#self.merged + 1] = id
        return true
    end
    return store
end

local function three_notes()
    return push_store({ { id = "a", updated = 5 }, { id = "b", updated = 9 }, { id = "c", updated = 3 } })
end

-- A round with the fake hub `hub` (Fakes.hub), on a clock that only moves
-- while the client sleeps. extra: ids, limit, open_timeout, live (the open
-- note), store, macs, ssl, ssl_opts, socket, host; before(c, conn) runs
-- first. Returns the result, the connection and { client, sock, hub, time,
-- store, macs, counted }.
local function round_with(hub, extra)
    extra = extra or {}
    local sock, conn = fake_socket(extra.socket)
    local ssl = extra.ssl
    if ssl == nil then ssl = Fakes.ssl(extra.ssl_opts) end
    local got = { sock = sock, hub = Fakes.hub(conn, hub), store = extra.store or three_notes(),
        macs = extra.macs or Fakes.macs() }
    local c, advance = new_client(sock, got.store, extra.live, { ssl = ssl, macs = got.macs })
    if extra.host then c:set_address(extra.host, 8788) end
    sock.on_sleep = advance
    got.client, c.hub = c, got.hub
    if extra.before then extra.before(c, conn) end
    local from = c.now()
    local result = c:sync{ open_timeout = extra.open_timeout or 3, ids = extra.ids, limit = extra.limit,
        on_count = function(n, mac) got.counted = { n = n, hub = mac.hub } end }
    got.time = c.now() - from
    return result, conn, got
end

-- The kinds of the lines the hub heard, a whole note with its id.
local function heard(hub)
    return kinds(hub.heard)
end

T.case("a round sends every note the hub lacks or has older, newest first, and leaves the client off", function()
    local result, conn, got = round_with({ known = { { id = "a", updated = 5 }, { id = "c", updated = 1 } } })
    T.truthy(result.ok, tostring(result.error))
    T.eq(result.total, 2)
    T.eq(result.sent, 2)
    T.eq(result.merged, 0)
    T.eq(result.mac.hub, "Test Mac")
    T.same(got.counted, { n = 2, hub = "Test Mac" })
    -- The second hello asks whether both sides agree now.
    T.eq(heard(got.hub), "hello,note b,note c,hello")
    T.same(got.hub.heard[1], P.hello(TOKEN))
    T.truthy(conn.closed)
    T.eq(got.client.state, "off")
    T.eq(got.client.enabled, false)
    T.eq(got.client.round, nil)
    T.eq(got.sock.opened, 1)
end)

T.case("a round with nothing to send says hello, sends no note and closes", function()
    local result, conn, got = round_with({ known = { { id = "a", updated = 5 }, { id = "b", updated = 9 },
        { id = "c", updated = 3 } } })
    T.truthy(result.ok)
    T.eq(result.total, 0)
    T.eq(result.sent, 0)
    T.same(got.counted, { n = 0, hub = "Test Mac" })
    T.eq(heard(got.hub), "hello")
    T.truthy(conn.closed)
end)

T.case("limit ends a round: the kind is time, and what was answered counts", function()
    local hub = { answer = function(id) return id ~= "b" and "" or nil end }
    hub.welcome = function(n)
        return n == 1 and '{"t":"welcome","proto":3,"known":[]}\n' or ""
    end
    local result, conn, got = round_with(hub, { limit = 4 })
    T.falsy(result.ok)
    T.eq(result.kind, "time")
    T.eq(result.sent, 1)
    T.eq(result.total, 3)
    T.eq(got.hub.notes[1], "b", "the newest first")
    T.near(got.time, 4, 0.1)
    T.truthy(conn.closed)
end)

T.case("ids go whole even when the hub has them, and only once", function()
    local result, _, got = round_with({ sums = true, known = { { id = "a", updated = 5, sum = "0:811c9dc5" } } },
        { ids = { "a" }, store = push_store({ { id = "a", updated = 5, sum = "0:811c9dc5" } }) })
    T.truthy(result.ok)
    T.eq(result.sent, 1)
    T.eq(result.ids_sent, true)
    T.eq(result.sums, true)
    T.eq(heard(got.hub), "hello,note a,hello")
    -- The others that differ go along.
    result, _, got = round_with({ known = { { id = "a", updated = 5 }, { id = "b", updated = 9 } } }, { ids = { "a" } })
    T.eq(heard(got.hub), "hello,note c,note a,hello")
    T.eq(result.sent, 2)
    T.eq(result.ids_sent, true)
    T.eq(result.sums, false)
end)

T.case("a merged copy confirms the note and goes into the store, with those of other notes", function()
    local result, _, got = round_with({ answer = function()
        return '{"t":"hover_on","on":true}\n{"t":"update","note":"a","el":{}}\n'
            .. '{"t":"note","note":{"type":"excalidraw","kobodraw":{"id":"z"}}}\n'
            .. '{"t":"note","note":{"type":"excalidraw","kobodraw":{"id":"a"}}}\n'
    end }, { store = push_store({ { id = "a", updated = 5 } }) })
    T.truthy(result.ok)
    T.eq(result.sent, 1)
    T.eq(result.merged, 1)
    T.same(got.store.merged, { "a", "z" })
end)

-- A round with a store whose note "a" has the picture PIC of its page.
local PIC = string.rep("ab", 20)
local function push_picture(hub, extra)
    extra = extra or {}
    local png = Fakes.png(3, 2, "page")
    extra.store = push_store({ { id = "a", updated = 5 } })
    extra.store.has_file = function(_, id, file) return id == "a" and file == PIC end
    extra.store.read_file = function() return png, "image/png" end
    hub.files, hub.need = true, { { note = "a", file = PIC }, { note = "z", file = PIC } }
    local result, conn, got = round_with(hub, extra)
    return result, conn, got, png
end

T.case("the pictures the hub lacks go in the round, after the notes, and are counted", function()
    local result, conn, got, png = push_picture({})
    T.truthy(result.ok, tostring(result.error))
    T.eq(result.sent, 1)
    T.eq(result.pictures, 1, "the hub's other wish is not here")
    T.eq(heard(got.hub), "hello,note a,hello,put_file")
    T.eq(conn.sent:sub(-#png), png, "its bytes")
    -- A note sent before without its picture: only the picture goes.
    result = push_picture({ known = { { id = "a", updated = 5 } } })
    T.truthy(result.ok, tostring(result.error))
    T.eq(result.sent, 0)
    T.eq(result.pictures, 1)
end)

T.case("a picture that does not go ends the round, so it is tried again; it takes no more time than is left", function()
    local result, conn, got = push_picture({}, { before = function(_, conn)
        local send = conn.send
        function conn:send(data, i)
            if data:find('"put_file"', 1, true) then return nil, "closed", 0 end
            return send(self, data, i)
        end
    end })
    T.falsy(result.ok)
    T.eq(result.kind, "lost")
    T.eq(result.sent, 1)
    T.truthy(got.time < 1, "no wait for another try")
    -- A picture whose sending takes all the time there is.
    local timeouts = {}
    result, conn = push_picture({}, { limit = 4, before = function(c, conn)
        local send = conn.send
        function conn:send(data, i)
            if data:find('"put_file"', 1, true) then
                timeouts[#timeouts + 1] = self.timeout
                c.net.socket.sleep(self.timeout)
                return nil, "timeout", 0
            end
            return send(self, data, i)
        end
    end })
    T.falsy(result.ok)
    T.eq(result.kind, "time")
    T.eq(#timeouts, 1)
    T.truthy(timeouts[1] <= 4 and timeouts[1] > 3, "no wait longer than what was left")
    T.truthy(conn.closed)
end)

T.case("a note whose file is gone is skipped and not counted", function()
    local result, _, got = round_with({}, { ids = { "gone", "a" }, store = push_store({ { id = "a", updated = 5 } }) })
    T.truthy(result.ok)
    T.eq(result.total, 1)
    T.eq(result.sent, 1)
    T.eq(result.unreadable, 0)
    T.eq(result.ids_sent, false)
    T.same(got.hub.notes, { "a" })
end)

T.case("a note whose file broke after the check is never sent, and the result counts it", function()
    local store = three_notes()
    -- Cut short after it was listed.
    store.raw.b = '{"type":"excalidraw","kobodraw":{"id":"b"},"elements":[{"id":"x"'
    local result, _, got = round_with({}, { store = store })
    T.truthy(result.ok)
    T.eq(result.sent, 2)
    T.eq(result.total, 2)
    T.eq(result.unreadable, 1)
    T.same(got.hub.notes, { "a", "c" })
end)

T.case("what goes is the note as loaded, not the bytes of its file: the hub refuses an element twice", function()
    local store = push_store({ { id = "a", updated = 5 } })
    local el = '{"id":"r1","type":"rectangle","x":0,"y":0,"width":5,"height":5,"updated":7}'
    store.raw.a = '{"type":"excalidraw","kobodraw":{"id":"a","updated":5},"elements":[' .. el .. "," .. el .. "]}"
    local result, _, got = round_with({}, { store = store })
    T.truthy(result.ok)
    T.eq(#got.hub.heard[2].note.elements, 1, "one element per id, as the tablet keeps the note")
end)

T.case("a round uses the token of the Mac that answered", function()
    local result, _, got = round_with({}, { macs = Fakes.macs({ Fakes.pairing(), SECOND }), host = "10.0.0.9",
        ssl_opts = { fingerprint = SECOND.fingerprint } })
    T.truthy(result.ok)
    T.eq(result.mac.hub, "Office Mac")
    T.eq(got.hub.heard[1].token, SECOND.token)
    T.eq(got.macs:at_host("10.0.0.9").hub, "Office Mac")
end)

T.case("a connection that breaks mid way reports how many notes went", function()
    local conn
    local result, _, got = round_with({ on_line = function(msg)
        if msg.t == "note" and msg.note.kobodraw.id == "a" then conn.recv_error = "closed" end
    end }, { before = function(_, link) conn = link end })
    T.falsy(result.ok)
    T.eq(result.kind, "lost")
    T.eq(result.total, 3)
    T.eq(result.sent, 1)
    T.eq(result.mac.hub, "Test Mac")
    T.truthy(conn.closed)
    T.eq(got.client.state, "off")
end)

T.case("a hub that only sends other lines runs out of time", function()
    local result, _, got = round_with({ welcome = function(n)
        return n == 1 and '{"t":"welcome","proto":3,"known":[]}\n' or ""
    end, answer = function() return "" end }, { before = function(c, conn)
        local sleep = c.net.socket.on_sleep
        c.net.socket.on_sleep = function(s)
            sleep(s)
            conn.inbox = conn.inbox .. '{"t":"hover_on","on":true}\n'
        end
    end })
    T.falsy(result.ok)
    T.eq(result.kind, "lost")
    T.eq(result.error, "no answer in time")
    T.eq(result.sent, 0)
    T.near(got.time, SyncClient.FETCH_TOTAL, 1)
end)

T.case("a note the hub never answers does not hold the round: it is lost, the others count", function()
    local result, _, got = round_with({ answer = function(id) return id == "b" and "" or nil end })
    T.falsy(result.ok)
    T.eq(result.kind, "lost")
    T.eq(result.error, "the hub did not take 1 note")
    T.eq(result.sent, 2)
    T.eq(result.total, 3)
    T.eq(got.hub.hellos, SyncClient.MAX_COMPARES)
    T.truthy(got.time < 1)
end)

T.case("a denied token in a round forgets that Mac", function()
    local result, _, got = round_with({ answer = function() return '{"t":"denied","reason":"forgotten"}\n' end })
    T.eq(result.kind, "denied")
    T.eq(got.macs:count(), 0)
    T.eq(got.client.state, "off")
end)

T.case("a round fails like the settings test before anything is sent", function()
    local result, conn = round_with({}, { ssl_opts = { fingerprint = string.rep("ef", 32) } })
    T.eq(result.kind, "cert_changed")
    T.eq(conn.sent, "")
    T.eq(round_with({}, { host = "10.0.0.50", ssl_opts = { fingerprint = string.rep("ef", 32) } }).kind, "unknown_mac")
    T.eq(round_with({}, { macs = Fakes.macs({}) }).kind, "not_paired")
    T.eq(round_with({}, { ssl = false }).kind, "no_tls")
    T.eq(round_with({}, { ssl_opts = { handshake_error = "handshake failure" } }).kind, "tls")
    T.eq(round_with({}, { host = "nowhere.lan" }).kind, "connect")
    T.eq(round_with({ welcome = function() return '{"t":"denied","reason":"unknown_token"}\n' end }).kind, "denied")
    local got
    result, _, got = round_with({}, { socket = { refuse = true } })
    T.eq(result.kind, "connect")
    T.eq(got.sock.opened, 1, "one attempt")
end)

T.case("a stop the user may lift gets one more try in a round, another does not", function()
    local ssl = Fakes.ssl({ fingerprint = string.rep("ef", 32) })
    local result, _, got = round_with({}, { ssl = ssl })
    T.eq(result.kind, "cert_changed")
    T.eq(got.client:sync().kind, "cert_changed")
    T.eq(got.sock.opened, 2, "tried again")
    answer_with(ssl, Fakes.FINGERPRINT)
    T.truthy(got.client:sync().ok)
    got.client.block = "denied"
    T.eq(got.client:sync().kind, "denied")
    T.eq(got.sock.opened, 3)
end)

T.case("a Mac that does not answer costs about open_timeout, at each step", function()
    -- Nothing listens and nothing refuses.
    local result, conn, got = round_with({}, { open_timeout = 2, before = function(c)
        c.net.socket.select = function() return {}, {} end
    end })
    T.eq(result.kind, "connect")
    T.near(got.time, 2, 0.1)
    T.eq(got.client.state, "off")
    -- A TLS handshake that never ends; a hub that never answers hello.
    result, _, got = round_with({}, { open_timeout = 2, ssl_opts = { stuck = true } })
    T.eq(result.kind, "lost")
    T.near(got.time, 2, 0.1)
    result, conn, got = round_with({ mute = true }, { open_timeout = 2 })
    T.eq(result.kind, "lost")
    T.near(got.time, 2, 0.1)
    T.truthy(conn.closed)
    -- The same on the connection of an open note, whose Mac went away.
    local live = live_note()
    result, _, got = round_with({}, { open_timeout = 2, live = live, before = function(c, link)
        c:note_opened(live)
        c:start()
        for _ = 1, 9 do c:waitEvent() end
        T.eq(c.state, "ready")
        link.send = function(_, data) return #data end
    end })
    T.eq(result.kind, "lost")
    T.near(got.time, 2, 0.1)
    T.eq(got.client.state, "offline", "an open note goes on trying")
end)

T.case("a round without network, or with a fault in it, leaves the client off", function()
    local result, _, got = round_with({}, { before = function(c) c.is_online = function() return false end end })
    T.eq(result.kind, "connect")
    T.eq(got.sock.opened, 0)
    local c = got.client
    c.is_online = function() return true end
    c.store.list = function() error("a fault", 0) end
    local ok, err = pcall(c.sync, c)
    T.falsy(ok)
    T.eq(err, "a fault")
    T.eq(c.state, "off")
    T.eq(c.round, nil)
end)

T.case("a round with a note open uses its connection, hands it the Mac's changes and leaves it ready", function()
    local live = live_note()
    local store = push_store({ { id = "a", updated = 5, sum = "0:811c9dc5" } })
    local got_remote = {}
    local result, conn, got = round_with({ sums = true }, { live = live, store = store, before = function(c)
        c.on_remote = function(msg) got_remote[#got_remote + 1] = msg.note.kobodraw.id end
        c:note_opened(live)
        c:start()
        for _ = 1, 9 do c:waitEvent() end
        T.eq(c.state, "ready")
        T.truthy(c.agreed.live and c.agreed.a)
        -- The Mac changes both; the hub answers with its merged copies.
        local hub = c.hub
        for _, k in ipairs(hub.known) do k.sum = "1:00000000" end
        hub.heard, hub.notes = {}, {}
        hub.answer = function(id)
            return hub.line("note", { note = { type = "excalidraw", kobodraw = { id = id } } })
        end
    end })
    T.truthy(result.ok, tostring(result.error))
    T.eq(result.sent, 2)
    T.eq(result.merged, 2)
    T.same(got_remote, { "live" })
    T.same(store.merged, { "a" })
    T.eq(got.sock.opened, 1, "no second connection")
    T.falsy(conn.closed)
    T.eq(got.client.state, "ready")
    T.eq(got.client.enabled, true)
end)

-- A round with a note open whose connection is dead by then: reading fails
-- until a new connection is opened, or for good with `stays_dead`.
local function round_on_dead_connection(stays_dead)
    local live = live_note()
    return round_with({ sums = true }, { live = live, store = push_store({}), before = function(c, conn)
        c:note_opened(live)
        c:start()
        for _ = 1, 9 do c:waitEvent() end
        T.eq(c.state, "ready")
        conn.recv_error = "closed"
        local sock = c.net.socket
        local tcp = sock.tcp
        sock.tcp = function()
            if not stays_dead then conn.recv_error = nil end
            return tcp()
        end
    end })
end

T.case("a round with a note open whose connection was dead opens a new one and agrees there", function()
    local result, conn, got = round_on_dead_connection(false)
    T.truthy(result.ok, tostring(result.kind) .. " " .. tostring(result.error))
    T.eq(got.sock.opened, 2, "one new connection")
    T.eq(got.hub.hellos, 2, "hello when the note opened and on the new connection")
    T.eq(got.client.state, "ready")
    T.eq(got.client.enabled, true)
end)

T.case("a round opens a new connection only once: when that breaks too the round is lost", function()
    local result, conn, got = round_on_dead_connection(true)
    T.falsy(result.ok)
    T.eq(result.kind, "lost")
    T.eq(got.sock.opened, 2)
    T.eq(got.client.enabled, true, "the open note goes on trying by itself")
end)

T.case("a round leaves what send_after asks as it was, but with every note agreed on nothing is unsent", function()
    local _, __, got = round_with({ mute = true }, { before = function(c) c.was_ready, c.unsent = true, true end })
    T.eq(got.client.was_ready, true)
    T.eq(got.client.unsent, true, "nothing went")
    got.hub.mute = nil
    T.truthy(got.client:sync().ok)
    T.eq(got.client.was_ready, true)
    T.eq(got.client.unsent, false)
end)

T.case("with a hub that gives no sums the open note goes once in a round", function()
    local live = live_note()
    local result, _, got = round_with({ known = { { id = "live", updated = 50 } } }, { live = live,
        store = push_store({ { id = "live", updated = 50 } }), before = function(c)
            c:note_opened(live)
            c:start()
        end })
    T.truthy(result.ok)
    T.same(got.hub.notes, { "live" })
    T.eq(result.sent, 1)
end)

T.case("a whole note waits until the ones before it left the tablet", function()
    local notes = {}
    for i = 1, 6 do notes[i] = { id = "n" .. i, updated = i } end
    local store = push_store(notes)
    local pad = string.rep("x", 100 * 1024)
    for i = 1, 6 do
        store.raw["n" .. i] = '{"type":"excalidraw","kobodraw":{"id":"n' .. i .. '","updated":' .. i
            .. '},"elements":[{"id":"t","type":"text","x":0,"y":0,"width":5,"height":5,"fontSize":20,"text":"' .. pad .. '"}]}'
    end
    local most = 0
    local result, _, got = round_with({}, { store = store, socket = { send_limit = 8 * 1024 }, before = function(c)
        local flush = c._flush
        c._flush = function(self)
            most = math.max(most, self.out.bytes)
            return flush(self)
        end
    end })
    T.truthy(result.ok, tostring(result.error))
    T.eq(result.sent, 6)
    T.truthy(most > #pad and most < 2.7 * #pad, "at most one note beyond the room: " .. most)
    T.eq(#got.hub.notes, 6)
end)

-- Speed reports: plain text sent on a short connection of their own.

local function report_with(reply, extra)
    extra = extra or {}
    local sock, conn = fake_socket(extra.socket)
    conn.inbox = reply or ""
    local macs = extra.macs or Fakes.macs()
    local t = 0
    local result = SyncClient.send_report{
        net = { socket = sock, ssl = Fakes.ssl() },
        host = Fakes.HOST,
        port = 8788,
        macs = macs,
        timeout = 3,
        now = function() t = t + 1 return t end,
        kind = "speed",
        text = extra.text or "report text\n",
    }
    return result, conn, macs
end

local WELCOME_REPORTS = '{"t":"welcome","proto":3,"known":[],"reports":true}\n'

T.case("a speed report goes after hello and the hub says where it saved it", function()
    local result, conn = report_with(WELCOME_REPORTS
        .. '{"t":"ack","note":"x","updated":1}\n'
        .. '{"t":"report_saved","kind":"speed","file":"speed-1.txt","path":"/data/reports/speed-1.txt"}\n')
    T.truthy(result.ok)
    T.eq(result.path, "/data/reports/speed-1.txt")
    T.eq(result.file, "speed-1.txt")
    T.eq(result.mac.hub, "Test Mac")
    local lines = sent_lines(conn)
    T.same(lines[1], P.hello(TOKEN))
    T.same(lines[2], { t = "report", kind = "speed", text = "report text\n" })
end)

T.case("a speed report is refused when too large, by an old hub, or when the hub fails to save it", function()
    local result, conn = report_with(WELCOME_REPORTS, { text = string.rep("x", SyncClient.MAX_REPORT + 1) })
    T.eq(result.kind, "too_large")
    T.eq(conn.sent, "")
    result, conn = report_with('{"t":"welcome","proto":3,"known":[]}\n')
    T.eq(result.kind, "unsupported")
    T.eq(#sent_lines(conn), 1)
    T.eq(report_with(WELCOME_REPORTS .. '{"t":"report_saved","kind":"speed","error":"disk full"}\n').error,
        "disk full")
    T.eq(report_with(WELCOME_REPORTS).kind, "lost")
    local denied, __, macs = report_with(WELCOME_REPORTS .. '{"t":"denied","reason":"unknown_token"}\n')
    T.eq(denied.kind, "denied")
    T.eq(macs:count(), 0)
end)

-- Clips: the selection sent to the Mac.

-- A client with the live note open whose hub answered `welcome`, after
-- one pass: the hub knows nothing yet, so the live note waits to be
-- resent.
local function clip_client(welcome)
    local sock, conn = fake_socket()
    local live = Ink.new_note{ id = "live", name = "Live", created = 1, updated = 50 }
    local c, advance = new_client(sock, fake_store({}, {}), live)
    c.busy = function() return false end
    c:note_opened(live)
    c:start()
    c:waitEvent(); c:waitEvent()
    conn.inbox = welcome .. "\n"
    advance(0.01); c:waitEvent()
    return c, conn, live, advance
end

T.case("the welcome says whether the hub saves clips; a disconnect forgets it", function()
    local c = clip_client('{"t":"welcome","proto":3,"known":[],"clips":true}')
    T.truthy(c:takes_clips())
    c:reconnect()
    T.falsy(c:takes_clips())
    local old = clip_client('{"t":"welcome","proto":3,"known":[]}')
    T.falsy(old:takes_clips(), "a hub from before clips")
end)

T.case("the welcome says whether the hub keeps places; the tablet remembers it for that Mac", function()
    local old = clip_client('{"t":"welcome","proto":3,"known":[]}')
    T.falsy(old:takes_frames(), "a hub from before places")
    old:reconnect()
    T.falsy(old:takes_frames(), "still known while not connected")
    local new = clip_client('{"t":"welcome","proto":3,"known":[],"frames":true}')
    T.truthy(new:takes_frames())
end)

T.case("a clip request goes out after the note, numbered, with its ids", function()
    local c, conn, live, advance = clip_client('{"t":"welcome","proto":3,"known":[],"clips":true}')
    -- The open note still waits in the resend list: it goes first.
    local req = c:send_clip(live, { "a", "b" })
    T.eq(req, 1)
    T.eq(c:send_clip(live, { "c" }), 2)
    for _ = 1, 4 do advance(0.01); c:waitEvent() end
    local lines = sent_lines(conn)
    local kinds, snapshots = {}, 0
    for _, l in ipairs(lines) do
        kinds[#kinds + 1] = l.t
        if l.t == "note" then snapshots = snapshots + 1 end
    end
    local text = table.concat(kinds, ",")
    T.truthy(text:find("note,clip,clip", 1, true), text)
    T.eq(snapshots, 1, "the note went once")
    local first = lines[#lines - 1]
    T.eq(first.note, "live"); T.eq(first.req, 1); T.same(first.ids, { "a", "b" })
    T.eq(lines[#lines].req, 2)
end)

T.case("no clip request while the hub is not ready", function()
    local sock = fake_socket()
    local live = Ink.new_note{ id = "live", name = "Live", created = 1, updated = 50 }
    local c = new_client(sock, fake_store({}, {}), live)
    T.eq(c:send_clip(live, { "a" }), nil)
    T.eq(#c.queue, 0)
end)

T.case("a clip_saved line goes to on_clip", function()
    local c, conn = clip_client('{"t":"welcome","proto":3,"known":[],"clips":true}')
    local got = {}
    c.on_clip = function(msg) got[#got + 1] = msg end
    conn.inbox = '{"t":"clip_saved","note":"live","req":1,"file":"Live 2026-12-09 10-00-00.svg"}\n'
        .. '{"t":"clip_saved","note":"live","req":2,"error":"none of the selected elements is on the Mac"}\n'
    c:waitEvent()
    T.eq(#got, 2)
    T.eq(got[1].file, "Live 2026-12-09 10-00-00.svg"); T.eq(got[1].req, 1)
    T.eq(got[2].error, "none of the selected elements is on the Mac")
    c.on_clip = nil
    conn.inbox = '{"t":"clip_saved","note":"live","req":3}\n'
    c:waitEvent()
    T.eq(c.state, "ready", "without a handler it is ignored")
end)
