--[[
Smoke test of finding the Mac on the network: the real main.lua over the
stand-ins of tests/smoke_env.lua, with a fake UDP socket where fake hubs
answer the search, and a fake TCP socket and LuaSec for the pairing
connection. Covers Pair with Mac without an address and with an address
that does not answer, and the Find the Mac on this network entry of the
Hub address menu, also over an open note. Run on its own:

  luajit tests/smoke_discovery.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 300, h = 400 }

local T = require("helper")
T.file("smoke_discovery.lua")

local Fakes = require("fakes")

-- The hubs on the fake network: { ip, name, fp, pair }. Each answers every
-- request sent to the limited broadcast address.
local network = {}

-- The socket module every part of the plugin uses: UDP from the fakes,
-- TCP from a fake connection that refuses the addresses in `refused`.
local refused = {}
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
            u:answer(Fakes.hub_answer(Fakes.nonce_of(data), { fp = hub.fp, name = hub.name, pair = hub.pair }), hub.ip)
        end
    end
end

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")

local plugin = KoboDraw:new{}
local shared = plugin.shared
shared.net.ssl = Fakes.ssl()
Env.NetworkMgr.wifi = true

local FP, OTHER = Fakes.FINGERPRINT, Fakes.OTHER_FINGERPRINT
local THIRD = string.rep("ef", 32)

-- Runs the pairing session's main loop passes, as UIManager would.
local function poll_sessions(n)
    for _ = 1, n or 5 do
        for z in pairs(Env.UIManager.zmq) do
            z:waitEvent()
        end
        Env.tick()
    end
end

-- The text of the newest message box since widget index `from`.
local function last_info(from)
    local infos = Env.widgets_of("info", from)
    return infos[#infos] and infos[#infos].text
end

-- Ends a pairing in progress, if any, through its Cancel button.
local function cancel_pairing()
    if shared.pair_run then
        Env.press("Cancel")
    end
    Env.dismiss("info")
end

local function reset(host)
    cancel_pairing()
    shared.settings:set("hub_host", host or "")
    shared.settings:set("hub_history", nil)
    shared.settings:set("hub_port", 8788)
    refused = {}
    network = {}
end

T.case("Pair with Mac without an address pairs with the one Mac that has pairing open", function()
    reset("")
    network = {
        { ip = "192.168.1.20", name = "Desk Mac", fp = FP, pair = true },
        { ip = "192.168.1.30", name = "Closed Mac", fp = OTHER, pair = false },
    }
    local from = #Env.widgets + 1
    plugin:pair_with_mac()
    Env.tick()
    T.truthy((last_info(from) or ""):find("Looking", 1, true), "a message says the tablet is looking")
    T.eq(shared.pair_run, nil)
    Env.advance(2.5)
    T.truthy(shared.pair_run, "pairing started without asking")
    T.eq(shared.pair_run.host, "192.168.1.20")
    T.eq(shared.pair_run.session.connector.ip, "192.168.1.20")
    local code = Env.widgets_of("confirm", from)[1]
    T.truthy(code and Env.top() == code, "the code is on top")
    -- The exchange itself is unchanged; here it ends as if the Mac took
    -- the code.
    local run = shared.pair_run
    run.session.on_done({ ok = true, pairing = { token = string.rep("5", 64), fingerprint = FP, hub = "Desk Mac" } })
    Env.tick()
    T.eq(shared.pair_run, nil)
    T.eq(shared.settings:get("hub_host"), "192.168.1.20", "the address found becomes the hub address")
    T.eq(shared.settings:hub_history()[1], "192.168.1.20")
    T.eq(shared.macs:find(FP).host, "192.168.1.20")
    T.truthy((last_info(from) or ""):find("Paired with Desk Mac", 1, true))
    Env.dismiss("info")
    Env.check_errors()
end)

T.case("several Macs with pairing open: the user picks one by name and address", function()
    reset("")
    network = {
        { ip = "192.168.1.20", name = "Desk Mac", fp = FP, pair = true },
        { ip = "192.168.1.21", name = "Laptop", fp = THIRD, pair = true },
    }
    local from = #Env.widgets + 1
    plugin:pair_with_mac()
    Env.advance(2.5)
    T.eq(shared.pair_run, nil, "no pairing before a pick")
    local picker = Env.widgets_of("buttons", from)[1]
    T.truthy(picker and Env.top() == picker, "the list is on top")
    T.truthy(picker.modal)
    Env.press("Laptop at 192.168.1.21 (not paired)")
    T.truthy(shared.pair_run)
    T.eq(shared.pair_run.session.connector.ip, "192.168.1.21")
    cancel_pairing()
    T.eq(shared.pair_run, nil)
    Env.check_errors()
end)

T.case("no Mac with pairing open: the usual message and a hint to open pairing on the Mac", function()
    reset("")
    network = { { ip = "192.168.1.20", name = "Desk Mac", fp = FP, pair = false } }
    local from = #Env.widgets + 1
    plugin:pair_with_mac()
    Env.advance(2.5)
    T.eq(shared.pair_run, nil)
    local text = last_info(from)
    T.truthy(text:find("Set the hub address first.", 1, true), text)
    T.truthy(text:find("Open pairing on the Mac first", 1, true), text)
    Env.dismiss("info")
    -- Nothing answers at all, as with a hub from before discovery.
    network = {}
    from = #Env.widgets + 1
    plugin:pair_with_mac()
    Env.advance(2.5)
    text = last_info(from)
    T.truthy(text:find("No Mac answered", 1, true), text)
    T.truthy(text:find("Open pairing on the Mac first", 1, true), text)
    Env.dismiss("info")
    Env.check_errors()
end)

T.case("an address that does not answer: the network is asked and the Mac there paired with", function()
    reset("192.168.1.5")
    refused["192.168.1.5"] = true
    network = { { ip = "192.168.1.20", name = "Desk Mac", fp = FP, pair = true } }
    local from = #Env.widgets + 1
    plugin:pair_with_mac()
    T.truthy(shared.pair_run)
    T.eq(shared.pair_run.session.connector.ip, "192.168.1.5", "the address set is tried first")
    poll_sessions(5)
    T.eq(shared.pair_run, nil)
    Env.advance(2.5)
    T.truthy(shared.pair_run, "pairing with the Mac found")
    T.eq(shared.pair_run.session.connector.ip, "192.168.1.20")
    T.eq(#Env.widgets_of("info", from) > 0, true)
    cancel_pairing()
    T.eq(shared.settings:get("hub_host"), "192.168.1.5", "a cancelled pairing changes no address")
    -- And when nothing is found the message says why the address failed.
    network = {}
    from = #Env.widgets + 1
    plugin:pair_with_mac()
    poll_sessions(5)
    Env.advance(2.5)
    local text = last_info(from)
    T.truthy(text:find("Could not reach the hub", 1, true), text)
    T.truthy(text:find("Open pairing on the Mac first", 1, true), text)
    Env.dismiss("info")
    Env.check_errors()
end)

T.case("a second tap on Pair with Mac while it looks for a Mac shows one list, not two", function()
    reset("")
    network = {
        { ip = "192.168.1.20", name = "Desk Mac", fp = FP, pair = true },
        { ip = "192.168.1.21", name = "Laptop", fp = THIRD, pair = true },
    }
    local from = #Env.widgets + 1
    plugin:pair_with_mac()
    Env.advance(1)
    plugin:pair_with_mac()
    Env.advance(2)
    T.eq(#Env.widgets_of("buttons", from), 1)
    T.eq(shared.pair_search, false, "the search is over")
    Env.press("Cancel")
    Env.check_errors()
end)

T.case("a Mac that answers at the address set but is not ready to pair asks no network", function()
    reset("192.168.1.5")
    network = { { ip = "192.168.1.20", name = "Desk Mac", fp = FP, pair = true } }
    local udps = #socket.udps
    local from = #Env.widgets + 1
    plugin:pair_with_mac()
    local run = shared.pair_run
    T.truthy(run)
    run.session.on_done({ ok = false, reason = "not_armed" })
    Env.tick()
    Env.advance(2.5)
    T.eq(shared.pair_run, nil)
    T.eq(#socket.udps, udps, "no search")
    T.eq(#Env.widgets_of("buttons", from), 0)
    local text = last_info(from)
    T.truthy(text:find("The Mac is not ready to pair", 1, true), text)
    T.eq(shared.settings:get("hub_host"), "192.168.1.5")
    Env.dismiss("info")
    Env.check_errors()
end)

-- The item of the Hub address menu whose text starts with `label`.
local function hub_menu_item(label)
    local items = plugin:fill_hub_items({})
    for _, item in ipairs(items) do
        local text = item.text or (item.text_func and item.text_func())
        if text and text:sub(1, #label) == label then
            return item, items
        end
    end
    error("no item " .. label)
end

T.case("Find the Mac on this network lists the Macs and picking one sets the address", function()
    reset("192.168.1.5")
    shared.macs:add({ fingerprint = FP, token = string.rep("5", 64), hub = "Desk Mac", host = "192.168.1.5" })
    network = {
        { ip = "192.168.1.20", name = "Desk Mac", fp = FP, pair = false },
        { ip = "192.168.1.21", name = "Laptop", fp = THIRD, pair = false },
    }
    local item = hub_menu_item("Find the Mac on this network")
    T.truthy(item.keep_menu_open)
    local from = #Env.widgets + 1
    local updated = 0
    item.callback({ updateItems = function() updated = updated + 1 end })
    Env.advance(2.5)
    local picker = Env.widgets_of("buttons", from)[1]
    T.truthy(picker and Env.top() == picker)
    T.truthy(Env.find_button("Laptop at 192.168.1.21 (not paired)"))
    Env.press("Desk Mac at 192.168.1.20 (paired)")
    T.eq(shared.settings:get("hub_host"), "192.168.1.20")
    T.eq(shared.settings:hub_history()[1], "192.168.1.20")
    T.eq(shared.sync.host, "192.168.1.20")
    T.eq(updated, 1, "the menu shows the new address")
    -- Nothing found: a message says what to check.
    network = {}
    from = #Env.widgets + 1
    hub_menu_item("Find the Mac on this network").callback(nil)
    Env.advance(2.5)
    local text = last_info(from)
    T.truthy(text:find("No Mac answered", 1, true), text)
    Env.dismiss("info")
    Env.check_errors()
end)

T.case("over an open note the list of Macs comes up above the note", function()
    reset("192.168.1.5")
    refused["192.168.1.5"] = true
    network = { { ip = "192.168.1.20", name = "Desk Mac", fp = FP, pair = false } }
    plugin:new_note()
    Env.tick()
    local canvas = Canvas.current()
    T.truthy(canvas and Env.top() == canvas)
    local menu = Env.open_menu(canvas)
    local from = #Env.widgets + 1
    hub_menu_item("Find the Mac on this network").callback(nil)
    Env.close_menu(menu)
    Env.advance(3)
    local picker = Env.widgets_of("buttons", from)[1]
    T.truthy(picker, "the list was shown")
    T.truthy(Env.top() == picker, "the list is above the note")
    Env.press("Desk Mac at 192.168.1.20 (paired)")
    T.eq(shared.settings:get("hub_host"), "192.168.1.20")
    Env.UIManager:close(canvas)
    Env.tick()
    Env.check_errors()
end)

T.case("an open note finds its Mac at a new address and saves it once connected there", function()
    reset("192.168.1.5")
    -- The Mac in use: the one paired at the hub address.
    shared.macs:add({ fingerprint = FP, token = string.rep("5", 64), hub = "Desk Mac", host = "192.168.1.5" })
    refused["192.168.1.5"] = true
    network = { { ip = "192.168.1.40", name = "Desk Mac", fp = FP, pair = false } }
    plugin:new_note()
    Env.tick()
    local canvas = Canvas.current()
    T.truthy(shared.sync.enabled)
    for _ = 1, 40 do
        poll_sessions(1)
        Env.advance(0.1)
    end
    T.eq(tcp_conn.peer_ip, "192.168.1.40")
    T.eq(shared.sync.state, "waiting")
    T.eq(shared.settings:get("hub_host"), "192.168.1.40")
    T.eq(shared.settings:hub_history()[1], "192.168.1.40")
    T.eq(shared.macs:find(FP).seen, "192.168.1.40")
    Env.UIManager:close(canvas)
    Env.tick()
    Env.check_errors()
end)

T.case("Remove the other addresses keeps the address in use and the pairing, and then leaves the menu", function()
    reset("")
    shared.macs:add({ fingerprint = FP, token = string.rep("5", 64), hub = "Desk Mac", host = "192.168.1.5" })
    plugin:use_hub("192.168.1.5")
    plugin:use_hub("192.168.1.7")
    plugin:use_hub("192.168.1.9")
    T.same(shared.settings:hub_history(), { "192.168.1.9", "192.168.1.7", "192.168.1.5" })
    local item, items = hub_menu_item("Remove the other addresses")
    local updated = 0
    item.callback({ updateItems = function() updated = updated + 1 end })
    T.same(shared.settings:hub_history(), { "192.168.1.9" })
    T.eq(shared.settings:get("hub_host"), "192.168.1.9")
    T.eq(updated, 1, "the open menu was drawn again")
    T.truthy(shared.macs:find(FP), "the paired Mac is kept")
    T.eq(shared.macs:find(FP).host, "192.168.1.5", "with the address it was paired at")
    -- The same list the menu shows was filled again, without the entry.
    for _, it in ipairs(items) do
        T.truthy(it.text ~= "Remove the other addresses", "the entry is gone once nothing is left to remove")
        T.truthy(it.text ~= "192.168.1.7" and it.text ~= "192.168.1.5", "the old addresses are gone from the menu")
    end
    local ok = pcall(hub_menu_item, "Remove the other addresses")
    T.falsy(ok, "a new menu has no such entry either")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
