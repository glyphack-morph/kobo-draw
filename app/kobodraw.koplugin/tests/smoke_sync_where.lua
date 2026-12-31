--[[
Smoke test of "where to sync": a tap on the sync cell, or Sync notes now,
that finds no Mac answering at the address in use asks which Mac to sync
with (sync_now.lua's pick_mac, the same question a hold on the sync cell
asks), with a button per paired Mac, Find the Mac on this network and
Type an address. The real main.lua runs over the stand-ins of
tests/smoke_env.lua, with a fake TCP socket that refuses the addresses in
`refused`, a fake LuaSec whose certificate depends on the address, and
fake hubs on a fake UDP network for the search. Run on its own:

  luajit tests/smoke_sync_where.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 300, h = 400 }

local T = require("helper")
T.file("smoke_sync_where.lua")

local Fakes = require("fakes")

local DESK, LAPTOP = "192.168.1.5", "192.168.1.9"
local FP, OTHER = Fakes.FINGERPRINT, Fakes.OTHER_FINGERPRINT
local THIRD = string.rep("ef", 32)

-- The hubs on the fake network: { ip, name, fp }.
local network = {}
-- Addresses where nothing answers.
local refused = {}
-- The certificate each address presents.
local certs = {}

local socket = require("socket")
local tcp_mod, tcp_conn = Fakes.socket({ refuse = function(ip) return refused[ip] == true end })
socket.tcp, socket.select = tcp_mod.tcp, tcp_mod.select
Fakes.udp(socket)
socket.on_udp = function(udp)
    udp.on_send = function(u, data, ip)
        if ip ~= "255.255.255.255" then
            return
        end
        for _, hub in ipairs(network) do
            u:answer(Fakes.hub_answer(Fakes.nonce_of(data), { fp = hub.fp, name = hub.name, pair = false }), hub.ip)
        end
    end
end

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local SyncClient = require("kobodraw.sync")

local plugin = KoboDraw:new{}
local shared = plugin.shared
shared.net.ssl = Fakes.ssl({ fingerprint = function(ip) return certs[ip] or FP end })
Env.NetworkMgr.wifi = true

local UIManager = Env.UIManager
local WHERE = "Desk Mac at " .. DESK .. " does not answer. Sync with which Mac?"

-- Runs the sync client's main loop passes, as UIManager would, with time
-- going by.
local function poll(n, step)
    for _ = 1, n or 5 do
        for z in pairs(UIManager.zmq) do
            z:waitEvent()
        end
        Env.advance(step or 0.1)
    end
end

-- The shown dialogs titled `title`.
local function dialogs_titled(title)
    local out = {}
    for _, entry in ipairs(UIManager._window_stack) do
        if entry.widget.title == title then
            out[#out + 1] = entry.widget
        end
    end
    return out
end

-- The button texts of a ButtonDialog, one per row.
local function button_texts(dialog)
    local out = {}
    for _, row in ipairs(dialog.buttons) do
        out[#out + 1] = row[1].text
    end
    return out
end

-- Paired with Desk Mac at DESK, which does not answer, and Laptop at
-- LAPTOP when `two`; an open note.
local function fresh(two)
    while Env.top() do
        UIManager:close(Env.top())
    end
    Env.tick()
    shared.macs:remove(FP)
    shared.macs:remove(OTHER)
    shared.settings:set("hub_history", nil)
    network, refused, certs = {}, { [DESK] = true }, { [DESK] = FP, [LAPTOP] = OTHER }
    shared.macs:add({ fingerprint = FP, token = string.rep("5", 64), hub = "Desk Mac", host = DESK })
    if two then
        shared.macs:add({ fingerprint = OTHER, token = string.rep("6", 64), hub = "Laptop", host = LAPTOP })
    end
    plugin:use_hub(DESK)
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    -- The attempts the note starts on its own fail in the background: the
    -- second begins with the look after two seconds.
    poll(25)
    return c
end

-- The canvas tries the address in use and gets as far as hello.
local function connects_to(ip, label)
    poll(10)
    T.eq(tcp_conn.peer_ip, ip, label)
    T.eq(shared.sync.host, ip, label)
    T.eq(shared.sync.state, "waiting", label)
end

T.case("a background attempt that finds no Mac asks nothing; a tap that finds none asks where, once, above the note", function()
    local c = fresh(false)
    T.eq(shared.sync.state, "offline")
    T.eq(#dialogs_titled(WHERE), 0, "no question after a background attempt")
    T.eq(Env.top(), c)
    c:on_button("sync")
    poll(5)
    local where = Env.top()
    T.eq(where.title, WHERE, "asked after the tap")
    T.truthy(where.modal, "modal, above the note")
    T.same(button_texts(where), {
        "Desk Mac (" .. DESK .. "), in use",
        "Find the Mac on this network",
        "Type an address",
        "Cancel",
    })
    Env.press("Cancel")
    T.eq(Env.top(), c)
    -- The client goes on trying in the background: no second question.
    poll(60, 2)
    T.eq(#dialogs_titled(WHERE), 0, "asked once per tap")
    -- Tapping the Mac in use tries it again and asks again.
    c:on_button("sync")
    poll(5)
    T.eq(Env.top().title, WHERE)
    Env.press("Desk Mac (" .. DESK .. "), in use")
    poll(5)
    T.eq(Env.top().title, WHERE, "the tap from the dialog asks again when it fails too")
    T.eq(#dialogs_titled(WHERE), 1)
    Env.press("Cancel")
    Env.check_errors()
end)

T.case("the question waits until the pen is away, and the stroke is kept", function()
    local c = fresh(false)
    local count = #c.note.elements
    c:on_button("sync")
    Env.pen_down(100, 200)
    for i = 1, 10 do
        Env.pen_move(100 + i * 5, 200 + i * 3)
        poll(1, 0.05)
    end
    T.eq(#dialogs_titled(WHERE), 0, "not while the pen writes")
    Env.pen_up(150, 230)
    Env.advance(0.5)
    T.eq(#dialogs_titled(WHERE), 0, "not while the pen is near")
    Env.advance(1)
    T.eq(Env.top().title, WHERE, "asked once the pen is away")
    T.eq(#c.note.elements, count + 1, "the stroke was kept")
    Env.press("Cancel")
    Env.check_errors()
end)

T.case("picking another paired Mac makes it the one in use and syncs the note with it", function()
    local c = fresh(true)
    Env.stroke({ 100, 200, 130, 220, 160, 240 })
    local stroke = c.note.elements[#c.note.elements]
    c:on_button("sync")
    poll(5)
    Env.advance(1.5)
    local where = Env.top()
    T.eq(where.title, WHERE)
    T.same(button_texts(where), {
        "Desk Mac (" .. DESK .. "), in use",
        "Laptop (" .. LAPTOP .. ")",
        "Find the Mac on this network",
        "Type an address",
        "Cancel",
    })
    Env.press("Laptop (" .. LAPTOP .. ")")
    T.eq(shared.settings:get("hub_host"), LAPTOP)
    connects_to(LAPTOP, "the Mac picked")
    -- Laptop says welcome without knowing the note: the stroke drawn while
    -- Desk Mac did not answer goes to it.
    local before = #tcp_conn.sent
    tcp_conn.inbox = '{"t":"welcome","proto":3,"known":[]}\n'
    poll(10)
    T.eq(shared.sync.state, "ready")
    T.truthy(tcp_conn.sent:sub(before + 1):find(stroke.id, 1, true), "the stroke went to Laptop")
    Env.UIManager:close(c)
    Env.tick()
    Env.check_errors()
end)

T.case("Find the Mac on this network from the question lists the Macs above the note and syncs with the one picked", function()
    local c = fresh(true)
    network = { { ip = LAPTOP, name = "Laptop", fp = OTHER } }
    c:on_button("sync")
    poll(5)
    Env.advance(1.5)
    T.eq(Env.top().title, WHERE)
    local from = #Env.widgets + 1
    Env.press("Find the Mac on this network")
    Env.advance(3)
    local picker = Env.widgets_of("buttons", from)[1]
    T.truthy(picker and Env.top() == picker, "the list of Macs is on top")
    T.truthy(picker.modal)
    Env.press("Laptop at " .. LAPTOP .. " (paired)")
    T.eq(shared.settings:get("hub_host"), LAPTOP)
    connects_to(LAPTOP, "the Mac found")
    Env.UIManager:close(c)
    Env.tick()
    Env.check_errors()
end)

T.case("Type an address from the question opens the Hub address dialog above the note and syncs there", function()
    local c = fresh(true)
    c:on_button("sync")
    poll(5)
    Env.advance(1.5)
    local from = #Env.widgets + 1
    Env.press("Type an address")
    local input = Env.widgets_of("input", from)[1]
    T.truthy(input and Env.top() == input, "the address dialog is on top")
    T.eq(input.title, "Type an address")
    T.truthy(input.modal, "modal, above the note")
    input.typed = " " .. LAPTOP .. " "
    Env.press("Save")
    T.falsy(Env.shown(input))
    T.eq(shared.settings:get("hub_host"), LAPTOP)
    T.eq(shared.settings:hub_history()[1], LAPTOP)
    connects_to(LAPTOP, "the address typed")
    Env.UIManager:close(c)
    Env.tick()
    Env.check_errors()
end)

T.case("a Mac that answers with another certificate keeps its own message and asks nothing", function()
    local c = fresh(false)
    refused[DESK] = nil
    certs[DESK] = THIRD
    local from = #Env.widgets + 1
    c:on_button("sync")
    poll(5)
    Env.advance(1.5)
    T.eq(shared.sync:blocked_reason(), "cert_changed")
    T.eq(#dialogs_titled(WHERE), 0, "no question")
    local infos = Env.widgets_of("info", from)
    T.truthy(#infos > 0 and Env.top() == infos[#infos], "the certificate message is told")
    Env.UIManager:close(c)
    Env.tick()
    Env.check_errors()
end)

T.case("holding the sync cell asks the same question with the same buttons", function()
    local c = fresh(true)
    c:long_press("sync")
    Env.tick()
    local dialog = Env.top()
    T.eq(dialog.title, "Sync with which Mac?")
    T.same(button_texts(dialog), {
        "Desk Mac (" .. DESK .. "), in use",
        "Laptop (" .. LAPTOP .. ")",
        "Find the Mac on this network",
        "Type an address",
        "Cancel",
    })
    Env.press("Laptop (" .. LAPTOP .. ")")
    connects_to(LAPTOP, "the Mac held for")
    Env.UIManager:close(c)
    Env.tick()
    Env.check_errors()
end)

T.case("Sync notes now that finds no Mac asks where; another Mac gets the notes; a broken link only says so", function()
    fresh(true)
    Env.UIManager:close(Canvas.current())
    Env.tick()
    local pushes = {}
    local real_push = SyncClient.sync
    SyncClient.sync = function(self, o)
        pushes[#pushes + 1] = self.host
        if self.host == DESK then
            -- Through the real one: nobody listens there.
            return real_push(self, o)
        end
        if self.host == "10.9.9.9" then
            return { ok = false, kind = "lost", error = "closed", sent = 0 }
        end
        return { ok = true, sent = 1, total = 1, mac = { hub = "Laptop" } }
    end
    plugin:sync_notes()
    Env.tick()
    T.eq(Env.top().title, "Send notes to which Mac?")
    Env.press("Desk Mac (" .. DESK .. "), in use")
    T.eq(Env.top().title, WHERE, "asked where after Desk Mac did not answer")
    T.truthy(Env.top().modal)
    Env.press("Laptop (" .. LAPTOP .. ")")
    T.same(pushes, { DESK, LAPTOP })
    T.eq(Env.top().text, "Sent 1 note to Laptop at " .. LAPTOP .. ".")
    UIManager:close(Env.top())
    -- A Mac that answered and then broke the link: the message alone.
    plugin:use_hub("10.9.9.9")
    plugin:sync_notes()
    Env.tick()
    T.eq(Env.top().title, "Send notes to which Mac?")
    Env.press("10.9.9.9, the address in use")
    T.truthy(Env.top().text and Env.top().text:find("stopped answering", 1, true), "the usual message")
    T.eq(#dialogs_titled("Nothing answers at 10.9.9.9. Sync with which Mac?"), 0)
    UIManager:close(Env.top())
    SyncClient.sync = real_push
    Env.check_errors()
end)

-- Sends the event another plugin sends and returns the one answer.
local function ask_to_send()
    local answers, shown = {}, #Env.widgets
    plugin:onKoboDrawSendNotes(function(result) answers[#answers + 1] = result end)
    T.eq(#answers, 1, "one answer, before the event returns")
    T.eq(#Env.widgets, shown, "nothing shown")
    return answers[1]
end

T.case("another plugin asks to send the notes: nothing is shown, and the answer says how it went", function()
    local c = fresh(true)
    Env.pen_down(100, 200, 1000)
    T.same(ask_to_send(), { ok = false, reason = "busy", sent = 0 }, "the pen is down")
    Env.pen_up(100, 200)
    T.same(ask_to_send(), { ok = false, reason = "busy", sent = 0 }, "the pen is near")
    Env.advance(2)
    T.same(ask_to_send(), { ok = false, reason = "no_answer", sent = 0 }, "an open note does not stop it")
    T.eq(shared.sync.enabled, true, "whose connection goes on trying")
    UIManager:close(c)
    Env.tick()
    while Env.top() do UIManager:close(Env.top()) end
    -- Through the real sending: nobody listens at the address in use.
    T.same(ask_to_send(), { ok = false, reason = "no_answer", sent = 0 })
    local pushed
    local real_push = SyncClient.sync
    local answer = { ok = true, sent = 2, total = 2, mac = { hub = "Desk Mac" } }
    SyncClient.sync = function(self, o)
        pushed, o.host = o, self.host
        return type(answer) == "function" and answer() or answer
    end
    T.same(ask_to_send(), { ok = true, sent = 2 })
    T.eq(pushed.host, DESK, "the Mac in use, with two paired")
    T.eq(pushed.ids, nil, "every note it lacks")
    T.eq(pushed.open_timeout, 2)
    T.eq(shared.sync.held, false)
    for kind, reason in pairs({ connect = "no_answer", denied = "not_paired", unknown_mac = "not_paired",
            cert_changed = "failed", lost = "failed" }) do
        answer = { ok = false, kind = kind, sent = 1 }
        T.same(ask_to_send(), { ok = false, reason = reason, sent = 1 }, kind)
    end
    answer = function() error("a fault") end
    T.same(ask_to_send(), { ok = false, reason = "failed", sent = 0 }, "a fault")
    T.eq(shared.sync.held, false)
    -- Nothing goes out in these.
    pushed = nil
    shared.pair_run = {}
    T.same(ask_to_send(), { ok = false, reason = "busy", sent = 0 }, "pairing")
    shared.pair_run = nil
    local connect = Env.NetworkMgr.runWhenConnected
    Env.NetworkMgr.wifi = false
    Env.NetworkMgr.runWhenConnected = function() error("Wi-Fi asked for") end
    T.same(ask_to_send(), { ok = false, reason = "no_answer", sent = 0 }, "Wi-Fi off")
    Env.NetworkMgr.wifi, Env.NetworkMgr.runWhenConnected = true, connect
    plugin:use_hub("")
    T.same(ask_to_send(), { ok = false, reason = "no_answer", sent = 0 }, "two Macs and no address")
    shared.macs:remove(FP)
    shared.macs:remove(OTHER)
    T.same(ask_to_send(), { ok = false, reason = "not_paired", sent = 0 }, "no Mac")
    T.eq(pushed, nil)
    SyncClient.sync = real_push
end)

Env.done = true
os.exit(T.report() and 0 or 1)
