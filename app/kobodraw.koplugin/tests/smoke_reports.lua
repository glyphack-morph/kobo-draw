-- The tablet report menu action and the quiet report catch-up after a
-- successful Sync notes now, with a fake hub under the real main.lua.

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then script = io.popen("pwd"):read("*l") .. "/" .. script end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 300, h = 400 }
local T = require("helper")
T.file("smoke_reports.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local SyncClient = require("kobodraw.sync")
local Reports = require("kobodraw.reports")
local plugin = KoboDraw:new{}
local shared = plugin.shared
shared.settings:set("hub_host", "127.0.0.1")
Env.NetworkMgr.wifi = true

local old_missing, old_send, old_push = SyncClient.missing, SyncClient.send_report, SyncClient.push_notes
SyncClient.missing = function() return nil end
local kinds = {}
SyncClient.send_report = function(opts)
    kinds[#kinds + 1] = opts.kind
    return { ok = true, mac = { hub = "Fake Mac" }, path = "/reports/" .. opts.kind .. ".txt" }
end
SyncClient.push_notes = function() return { ok = true, sent = 1, total = 1, mac = { hub = "Fake Mac" } } end

T.case("Send logs to the Mac menu entry sends a log and shows the Mac path", function()
    plugin:new_note()
    T.truthy(Canvas.current(), "a note remains open during the report action")
    local item = Env.settings_item(plugin, "Send logs to the Mac")
    T.truthy(item and item.callback, "menu entry exists")
    item.callback()
    T.eq(kinds[1], "log")
    T.truthy(Env.top().text:find("/reports/log.txt", 1, true), Env.top().text)
    T.truthy(Env.top().modal, "result stays above an open note")
    Env.dismiss(Env.top().kind)
    T.truthy(Canvas.current(), "the note remains open after sending")
end)

T.case("Sync notes now sends a waiting report once after success", function()
    assert(Reports.save("waiting report", "speed"))
    plugin:sync_notes()
    T.eq(kinds[2], "speed")
    T.truthy(Env.top().text:find("1 report sent to the Mac", 1, true), Env.top().text)
    Env.dismiss(Env.top().kind)
    plugin:sync_notes()
    T.eq(#kinds, 2, "the already sent report is not sent again")
    Env.dismiss(Env.top().kind)
    T.same(Reports.pending(), {})
end)

T.case("Send logs to the Mac keeps the newest five logs on the tablet", function()
    for day = 1, 6 do
        local f = assert(io.open(string.format("%s/log-202601%02d-100000.txt", Reports.dir(), day), "wb"))
        f:write("old log")
        f:close()
    end
    Env.settings_item(plugin, "Send logs to the Mac").callback()
    Env.dismiss(Env.top().kind)
    local logs = 0
    for name in io.popen("ls " .. string.format("%q", Reports.dir())):lines() do
        if name:match("^log%-") then logs = logs + 1 end
    end
    T.eq(logs, 5)
end)

SyncClient.missing, SyncClient.send_report, SyncClient.push_notes = old_missing, old_send, old_push
Env.check_errors()
os.exit(T.report() and 0 or 1)
