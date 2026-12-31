--[[
Smoke test of the Draw menu entries that need Wi-Fi, with Wi-Fi off, as
main.lua runs them over the stand-ins of tests/smoke_env.lua: Sync notes
now (sync_now.lua), from the menu over an open note and from the notes
list, and Test connection, Pair with Mac and Find the Mac on this network.
A dialog with Cancel waits above the note while KOReader turns Wi-Fi on,
so nothing is drawn meanwhile and the screen never starts waiting for the
network in the middle of a stroke; Cancel runs nothing; a Wi-Fi that is
still busy or does not come on is said. Sending and testing are
stand-ins that record what was on the screen. Only the top widget is
ever pressed. Run on its own:

  luajit tests/smoke_wifi_off.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_wifi_off.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local SyncClient = require("kobodraw.sync")

local plugin = KoboDraw:new{}
local shared = plugin.shared
local UIManager = Env.UIManager
local pen_tap, press_top = Env.pen_tap, Env.press_top

local HOST = "192.168.1.20"

-- Paired with one Mac at HOST. Sync notes now sees TLS support. Nothing
-- uses the stand-in, since the sending is a stand-in too and the stroke
-- connection of an open note stays quiet.
SyncClient.waitEvent = function() end
shared.net = { socket = shared.net.socket, ssl = {} }
shared.macs:add{ fingerprint = string.rep("ab", 32), token = "t", hub = "Studio", host = HOST }
shared.settings:set("hub_host", HOST)

-- Each sending records whether a stroke was going on and what was on top.
local pushes = {}
SyncClient.sync = function(_, o)
    local c = Canvas.current()
    pushes[#pushes + 1] = { ids = o.ids, pen_down = c and c.pen.down or false, top = Env.top() }
    return { ok = true, sent = 1, total = 1, mac = { hub = "Studio" } }
end

-- Each connection test records the same.
local tests = {}
SyncClient.test_connection = function()
    local c = Canvas.current()
    tests[#tests + 1] = { pen_down = c and c.pen.down or false }
    return { ok = true, mac = { hub = "Studio" } }
end

-- KOReader turning Wi-Fi on (smoke_env.lua).
local koreader_wifi = Env.koreader_wifi

-- Fails unless the canvas lies under the top widget.
local function above_canvas(c, label)
    local stack = UIManager._window_stack
    local at
    for i, entry in ipairs(stack) do
        if entry.widget == c then
            at = i
        end
    end
    T.truthy(at and at < #stack, label .. ": not above the note")
end

-- Closes whatever a case left on the screen.
local function clear_screen()
    while Env.top() do
        UIManager:close(Env.top())
    end
    Env.tick()
end

-- The Sync notes now entry of the Draw menu; it keeps the menu open.
local function tap_sync_now()
    for _, item in ipairs(plugin:draw_menu()) do
        if item.text == "Sync notes now" then
            T.truthy(item.keep_menu_open, "the menu stays open")
            item.callback()
            Env.tick()
            return
        end
    end
    error("no Sync notes now in the Draw menu")
end

local WAITING = "Waiting for Wi-Fi to send notes to Studio…"

T.case("from the menu over a note with Wi-Fi off: a dialog waits above the note and the notes never go mid-stroke", function()
    pushes = {}
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    Env.stroke({ 150, 300, 190, 320, 230, 340 })
    local count = #c.note.elements
    Env.NetworkMgr.wifi = false
    local wifi = koreader_wifi()
    Env.open_menu(c)
    tap_sync_now()
    T.eq(wifi.asked, 1)
    T.eq(Env.top(), wifi.info, "KOReader's message on top")
    -- The pen closes KOReader's message, which the canvas takes for a
    -- toast; the waiting dialog under it stays.
    pen_tap(300, 600)
    local waiting = Env.top()
    T.eq(waiting.kind, "buttons")
    T.eq(waiting.title, WAITING)
    T.truthy(waiting.modal, "the waiting dialog is modal")
    T.eq(waiting.dismissable, false, "only Cancel closes it")
    above_canvas(c, "the waiting dialog")
    -- A stroke goes to the dialog: nothing is drawn, nothing is sent.
    Env.stroke({ 150, 500, 200, 520, 250, 540 })
    T.eq(#c.note.elements, count, "nothing drawn while waiting")
    T.eq(#pushes, 0, "nothing before Wi-Fi is on")
    -- Wi-Fi comes up while the pen touches the screen: no stroke is going
    -- on while the notes go.
    Env.pen_down(300, 600, 1000)
    wifi.up()
    T.eq(#pushes, 1, "sent once connected")
    T.eq(pushes[1].pen_down, false, "no stroke going on while sending")
    T.falsy(Env.shown(waiting), "the waiting dialog closed")
    T.eq(Env.top().text, "Sent 1 note to Studio at " .. HOST .. ".")
    Env.pen_up(300, 600)
    Env.tick()
    T.eq(#c.note.elements, count)
    clear_screen()
    Env.check_errors()
end)

T.case("Cancel while waiting sends nothing, also when Wi-Fi comes up later", function()
    pushes = {}
    clear_screen()
    Env.NetworkMgr.wifi = false
    local wifi = koreader_wifi()
    tap_sync_now()
    -- A finger closes KOReader's message.
    UIManager:close(wifi.info)
    Env.tick()
    T.eq(Env.top().title, WAITING)
    press_top("Cancel")
    T.eq(Env.top(), nil)
    wifi.up()
    T.eq(#pushes, 0, "nothing sent after Cancel")
    T.eq(Env.top(), nil, "and nothing shown")
    Env.check_errors()
end)

T.case("Send to Mac in the notes list with Wi-Fi off: the dialog waits above the list", function()
    pushes = {}
    clear_screen()
    Env.NetworkMgr.wifi = false
    local wifi = koreader_wifi()
    local note = shared.store:list()[1]
    plugin:show_browser()
    Env.tick()
    Env.hold_item(note.name)
    press_top("Send to Mac")
    T.eq(Env.top(), wifi.info)
    UIManager:close(wifi.info)
    Env.tick()
    T.eq(Env.top().title, WAITING)
    T.truthy(Env.top().modal)
    wifi.up()
    T.eq(#pushes, 1)
    T.same(pushes[1].ids, { note.id })
    clear_screen()
    Env.check_errors()
end)

T.case("Wi-Fi still busy or not coming on: one message says no notes were sent", function()
    pushes = {}
    clear_screen()
    local InfoMessage = require("ui/widget/infomessage")
    Env.NetworkMgr.wifi = false
    -- Another attempt still going on: KOReader drops this one silently.
    function Env.NetworkMgr.turnOnWifiAndWaitForConnection() return nil end
    tap_sync_now()
    T.eq(Env.top().text, "Wi-Fi is still connecting from an earlier request, so nothing was sent. Try again in a moment.")
    T.eq(#UIManager._window_stack, 1, "the message alone")
    clear_screen()
    -- A failure KOReader did not explain: ours.
    function Env.NetworkMgr.turnOnWifiAndWaitForConnection() return false end
    tap_sync_now()
    T.eq(Env.top().text, "Wi-Fi did not connect, so no notes were sent. Check Wi-Fi and try again.")
    T.eq(#UIManager._window_stack, 1, "the message alone")
    clear_screen()
    -- A failure KOReader explained: its message alone.
    local said
    function Env.NetworkMgr.turnOnWifiAndWaitForConnection()
        said = InfoMessage:new{ text = "No known networks found." }
        UIManager:show(said)
        return false
    end
    tap_sync_now()
    T.eq(Env.top(), said)
    T.eq(#UIManager._window_stack, 1, "KOReader's message alone")
    clear_screen()
    T.eq(#pushes, 0)
    Env.check_errors()
end)

T.case("KOReader giving up on Wi-Fi closes the waiting dialog: its error stays alone, over the note", function()
    pushes = {}
    clear_screen()
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    pen_tap(300, 600)
    T.eq(Env.top(), c)
    Env.NetworkMgr.wifi = false
    local wifi = koreader_wifi()
    tap_sync_now()
    pen_tap(300, 600)
    local waiting = Env.top()
    T.eq(waiting.title, WAITING)
    Env.advance(44)
    T.eq(Env.top(), waiting, "still waiting while KOReader tries")
    wifi.give_up()
    Env.advance(1.5)
    T.falsy(Env.shown(waiting), "the waiting dialog closed")
    T.eq(Env.top(), wifi.error, "KOReader's error on top")
    T.eq(UIManager._window_stack[#UIManager._window_stack - 1].widget, c, "right over the note: no second message")
    -- Wi-Fi coming up later after all sends nothing.
    Env.NetworkMgr.wifi = true
    Env.advance(5)
    T.eq(#pushes, 0)
    pen_tap(300, 600)
    T.eq(Env.top(), c, "the pen closes KOReader's error")
    Env.check_errors()
end)

T.case("an attempt that ends without a word closes the waiting dialog with ours; one that connected after all sends", function()
    pushes = {}
    clear_screen()
    Env.NetworkMgr.wifi = false
    local wifi = koreader_wifi()
    tap_sync_now()
    UIManager:close(wifi.info)
    Env.tick()
    local waiting = Env.top()
    T.eq(waiting.title, WAITING)
    wifi.end_quietly()
    Env.advance(1.5)
    T.falsy(Env.shown(waiting))
    T.eq(Env.top().text, "Wi-Fi did not connect, so no notes were sent. Check Wi-Fi and try again.")
    T.eq(#UIManager._window_stack, 1, "the message alone")
    clear_screen()
    -- Connected, but KOReader's call back got lost: the notes go.
    wifi = koreader_wifi()
    tap_sync_now()
    UIManager:close(wifi.info)
    Env.tick()
    Env.NetworkMgr.wifi = true
    Env.NetworkMgr.pending_connection = false
    Env.advance(1.5)
    T.eq(#pushes, 1, "sent once")
    T.eq(Env.top().text, "Sent 1 note to Studio at " .. HOST .. ".")
    clear_screen()
    Env.check_errors()
end)

T.case("Test connection, Pair with Mac and Find the Mac over a note with Wi-Fi off: the same waiting dialog", function()
    clear_screen()
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    -- The stroke connection says it has no TLS support; the pen closes that.
    pen_tap(300, 600)
    T.eq(Env.top(), c)
    local count = #c.note.elements
    Env.NetworkMgr.wifi = false
    local entries = {
        { run = function() plugin:test_connection() end, title = "Waiting for Wi-Fi to test the connection…" },
        { run = function() plugin:pair_with_mac() end, title = "Waiting for Wi-Fi to pair with a Mac…" },
        { run = function() plugin:find_mac() end, title = "Waiting for Wi-Fi to look for Macs on this network…" },
    }
    for _, entry in ipairs(entries) do
        local wifi = koreader_wifi()
        Env.open_menu(c)
        entry.run()
        Env.tick()
        T.eq(wifi.asked, 1, entry.title)
        T.eq(Env.top(), wifi.info, "KOReader's message on top")
        pen_tap(300, 600)
        local waiting = Env.top()
        T.eq(waiting.title, entry.title)
        T.truthy(waiting.modal, "the waiting dialog is modal")
        above_canvas(c, entry.title)
        Env.stroke({ 150, 500, 200, 520, 250, 540 })
        T.eq(#c.note.elements, count, "nothing drawn while waiting")
        press_top("Cancel")
        T.eq(Env.top().name, "top menu", "back to the menu")
        wifi.up()
        T.eq(Env.top().name, "top menu", "nothing runs after Cancel")
        T.eq(shared.pair_run, nil)
        Env.close_menu(Env.top())
        Env.NetworkMgr.wifi = false
    end
    T.eq(#tests, 0)
    -- Once Wi-Fi is up the test runs, with no stroke going on.
    local wifi = koreader_wifi()
    plugin:test_connection()
    Env.tick()
    pen_tap(300, 600)
    Env.pen_down(300, 600, 1000)
    wifi.up()
    T.eq(#tests, 1)
    T.eq(tests[1].pen_down, false, "no stroke going on while testing")
    Env.pen_up(300, 600)
    Env.tick()
    T.eq(#c.note.elements, count)
    clear_screen()
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
