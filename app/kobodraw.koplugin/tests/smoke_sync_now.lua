--[[
Smoke test of Sync notes now (sync_now.lua) as main.lua runs it, over the
stand-ins of tests/smoke_env.lua: with Wi-Fi off, from the Draw menu over
an open note and from the notes list. A dialog with Cancel waits above
the note while KOReader turns Wi-Fi on, so nothing is drawn meanwhile and
the notes never go in the middle of a stroke; Cancel sends nothing; a
Wi-Fi that is still busy or does not come on is said. The sending itself
is a stand-in that records what was on the screen. Only the top widget
is ever pressed. Run on its own:

  luajit tests/smoke_sync_now.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_sync_now.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local SyncClient = require("kobodraw.sync")

local plugin = KoboDraw:new{}
local shared = plugin.shared
local UIManager = Env.UIManager
local pen_tap, press_top = Env.pen_tap, Env.press_top

local HOST = "192.168.1.20"

-- Paired with one Mac at HOST. Sync notes now sees TLS support; the
-- stroke connection does not, so it never tries to connect. Nothing uses
-- the stand-in, since the sending is a stand-in too.
shared.net = { socket = shared.net.socket, ssl = {} }
shared.macs:add{ fingerprint = string.rep("ab", 32), token = "t", hub = "Studio", host = HOST }
shared.settings:set("hub_host", HOST)

-- Each sending records whether a stroke was going on and what was on top.
local pushes = {}
SyncClient.push_notes = function(o)
    local c = Canvas.current()
    pushes[#pushes + 1] = { ids = o.ids, pen_down = c and c.pen.down or false, top = Env.top() }
    return { ok = true, sent = 1, total = 1, mac = { hub = "Studio" } }
end

-- KOReader turning Wi-Fi on: its own message on top until wifi.up().
local function koreader_wifi()
    local InfoMessage = require("ui/widget/infomessage")
    local wifi = { asked = 0 }
    function Env.NetworkMgr.turnOnWifiAndWaitForConnection(_, fn)
        wifi.asked = wifi.asked + 1
        wifi.fn = fn
        wifi.info = InfoMessage:new{ text = "Connecting to Wi-Fi…" }
        UIManager:show(wifi.info)
        return wifi.info
    end
    function wifi.up()
        Env.NetworkMgr.wifi = true
        UIManager:close(wifi.info)
        wifi.fn()
        Env.tick()
    end
    return wifi
end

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

Env.done = true
os.exit(T.report() and 0 or 1)
