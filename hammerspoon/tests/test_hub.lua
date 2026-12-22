-- Tests for KoboDraw.spoon/hub.lua with a fake hs that runs no shell
-- command: starting, stopping and restarting the hub process, and the panel.
-- Run from the project folder: luajit hammerspoon/tests/test_hub.lua

local here = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local SPOON = here .. "../KoboDraw.spoon/"

local passed, failed = 0, 0

local function case(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("  ok   " .. name)
    else
        failed = failed + 1
        print("  FAIL " .. name .. "\n       " .. tostring(err))
    end
end

local function check(cond, text)
    if not cond then error(text or "check failed", 2) end
end

-- A fake Mac: processes that the shell commands start and stop, and
-- timers on a clock that only moves in run.
local mac

local function newMac()
    -- procs are the processes, each with its command line as pgrep -f
    -- sees it and when it started in os.time seconds; binaryModified is
    -- when the hub binary was last written; settings is what hs.settings
    -- keeps across config reloads.
    -- refuse, when set, is what a hub writes to its log before it exits
    -- at once instead of starting; alerts are the alerts shown; clashes
    -- counts the hubs that exited at once because a port was taken.
    mac = { now = 0, timers = {}, procs = {}, exitSeconds = 0, commands = {},
        binaryModified = os.time() - 1000, settings = {}, alerts = {}, clashes = 0, infoOK = true,
        hotkeys = {}, sessions = {}, menuIcons = 0, scripts = {}, requests = {} }
end

-- Starts a process with the command line cmdline that listens on the
-- TCP ports in the list ports, if any. Process ids start at 101.
local function spawn(cmdline, ports)
    mac.procs[#mac.procs + 1] = { cmdline = cmdline, started = os.time(), pid = tostring(100 + #mac.procs + 1),
        ports = ports or {} }
end

-- A hub stops listening at once when it is told to stop, then saves and
-- exports pending notes before it exits.
local function stop(p)
    p.ports = {}
    p.exitAt = math.min(p.exitAt or math.huge, mac.now + mac.exitSeconds)
end

-- Whether a process has exited by now on the fake clock.
local function exited(p)
    return p.exitAt ~= nil and p.exitAt <= mac.now
end

-- The number of processes running.
local function hubs()
    local n = 0
    for _, p in ipairs(mac.procs) do
        if not exited(p) then n = n + 1 end
    end
    return n
end

-- The running processes whose command line matches an extended regular
-- expression, the way pgrep and pkill read their pattern, oldest first.
local function matching(pattern)
    local out = {}
    for _, p in ipairs(mac.procs) do
        if not exited(p) then
            local check = io.popen("printf '%s\\n' '" .. p.cmdline .. "' | grep -Eq " .. pattern .. " && echo yes")
            if check:read("a") == "yes\n" then out[#out + 1] = p end
            check:close()
        end
    end
    return out
end

-- The running process that listens on port, if any.
local function listener(port)
    for _, p in ipairs(mac.procs) do
        if not exited(p) then
            for _, q in ipairs(p.ports) do
                if q == port then return p end
            end
        end
    end
    return nil
end

-- The process with the id pid, if it runs.
local function process(pid)
    for _, p in ipairs(mac.procs) do
        if p.pid == pid and not exited(p) then return p end
    end
    return nil
end

-- A config reload: Hammerspoon stops every timer of the old config.
local function reload()
    mac.timers = {}
end

local function later(seconds, fn)
    local t = { at = mac.now + seconds, fn = fn }
    mac.timers[#mac.timers + 1] = t
    return t
end

-- Moves the clock on by seconds, running every timer that comes due.
local function run(seconds)
    local stop = mac.now + seconds
    while true do
        local next = nil
        for _, t in ipairs(mac.timers) do
            if t.fn and t.at <= stop and (not next or t.at < next.at) then next = t end
        end
        if not next then break end
        mac.now = next.at
        local fn = next.fn
        if next.every then next.at = next.at + next.every else next.fn = nil end
        fn()
    end
    mac.now = stop
end

local function timerObject(t)
    return { stop = function() t.fn = nil end, running = function() return t.fn ~= nil end }
end

-- Hammerspoon runs Lua 5.4; json.lua needs utf8.char when it loads and
-- Util.cleanText utf8.len and utf8.offset (ASCII is enough here).
utf8 = utf8 or { char = function() return "\239\191\189" end, len = function(text) return #text end,
    offset = function(_, n) return n end }

hs = {
    execute = function(command)
        mac.commands[#mac.commands + 1] = command
        -- help info: hub is "missing", "old" (prints its usage without
        -- info) or nil, a hub that knows info.
        if command:match(" help info 2>&1$") then
            if mac.hub == "missing" then return "sh: kobodraw-hub: No such file or directory\n", false end
            if mac.hub == "old" then return "Usage:\n  kobodraw-hub [flags]                 run the hub\n", true end
            return "Usage: kobodraw-hub info -json [flags]\n", true
        end
        if command:match(" info %-json") then
            if mac.infoOutput then return mac.infoOutput, mac.infoOK end
            local http = command:match("%-http '([^']*)'") or mac.http or "127.0.0.1:8787"
            local tcp = command:match("%-tcp '([^']*)'") or ":8788"
            local data = command:match("%-data '([^']*)'") or "/Users/me/Library/Application Support/kobo-draw"
            local httpPort = http:match(":(%d+)$") or "8787"
            local tcpPort = tcp:match(":(%d+)$") or "8788"
            return string.format('{"data":%q,"token_file":%q,"http":%q,"ws":%q,"tcp_port":%s,"reports":%q}',
                data, data .. "/local-token", http, "ws://127.0.0.1:" .. httpPort .. "/ws", tcpPort, data .. "/reports"), true
        end
        local pattern = command:match("pgrep %-o %-f ('.-')%)") or command:match("^pgrep %-f ('.-') >/dev/null$")
            or command:match("^pkill %-f ('.-')$") or command:match("^pgrep %-lf ('.-')$")
        if command:match("^ps %-o etime= ") then
            local p = matching(pattern)[1]
            if not p then return "", false end
            local age = os.time() - p.started
            return string.format("%02d:%02d:%02d\n", math.floor(age / 3600), math.floor(age / 60) % 60, age % 60), true
        end
        if command:match("^pgrep %-lf ") then
            local lines = {}
            for _, p in ipairs(matching(pattern)) do lines[#lines + 1] = p.pid .. " " .. p.cmdline .. "\n" end
            return table.concat(lines), #lines > 0
        end
        if command:match("^pgrep ") then
            return "", #matching(pattern) > 0
        end
        if command:match("^pkill ") then
            local procs = matching(pattern)
            for _, p in ipairs(procs) do stop(p) end
            return "", #procs > 0
        end
        local port = command:match("^lsof %-nP %-t %-iTCP:(%d+) %-sTCP:LISTEN$")
        if port then
            local p = listener(port)
            return p and p.pid .. "\n" or "", p ~= nil
        end
        local pid = command:match("^kill %-TERM (%d+)$")
        if pid then
            local p = process(pid)
            if p then stop(p) end
            return "", p ~= nil
        end
        if command:match("^kill") then error("ran " .. command) end
        if command:match("^nohup ") and mac.refuse then
            local log = io.open(command:match(">> '(.-)' 2>&1"), "a")
            log:write("2026/12/14 09:00:01 " .. mac.refuse .. "\n")
            log:close()
        elseif command:match("^nohup ") then
            -- The hub's command line: nohup runs the binary with the
            -- options after it. A hub whose port is taken exits at once.
            local bin = command:match("^nohup '(.-)'")
            local args = command:match("^nohup '.-'(.-) >>") or ""
            local cmdline = bin .. args:gsub(" '([^']*)'", " %1")
            local ports = { cmdline:match("%-http %S-(%d+)%f[%s%z]") or "8787", cmdline:match("%-tcp %S-(%d+)%f[%s%z]") or "8788" }
            if listener(ports[1]) or listener(ports[2]) then
                mac.clashes = mac.clashes + 1
            else
                spawn(cmdline, ports)
            end
        end
        return "", true
    end,
    timer = {
        doAfter = function(seconds, fn) return timerObject(later(seconds, fn)) end,
        doEvery = function(seconds, fn)
            local t = later(seconds, fn)
            t.every = seconds
            return timerObject(t)
        end,
    },
    http = { doAsyncRequest = function(url, method, _, _, callback)
        mac.requests[#mac.requests + 1] = { url = url, method = method, answer = callback }
    end },
    screen = {
        allScreens = function() return { hs.screen.mainScreen() } end,
        mainScreen = function() return { frame = function() return { x = 0, y = 25, w = 1440, h = 875 } end } end,
    },
    canvas = {
        windowLevels = { floating = 3 },
        new = function()
            return { appendElements = function() end, imageFromCanvas = function() return {} end, delete = function() end }
        end,
    },
    menubar = { new = function()
        mac.menuIcons = mac.menuIcons + 1
        return { setIcon = function() end, setTooltip = function() end,
            setClickCallback = function(_, fn) mac.clickIcon = fn end,
            delete = function() mac.menuIcons = mac.menuIcons - 1 end }
    end },
    -- The state goes to the page as the Lua table itself.
    json = { encode = function(state)
        mac.state = state
        local keys = {}
        for key, value in pairs(state) do keys[#keys + 1] = key .. "=" .. tostring(value) end
        table.sort(keys)
        return table.concat(keys, ",")
    end },
    webview = {
        usercontent = { new = function()
            return { setCallback = function(_, fn) mac.fromPage = function(action, value)
                fn({ body = { action = action, value = value } })
            end end }
        end },
        new = function(rect)
            local view = { rect = rect, shown = false }
            mac.view = view
            for _, name in ipairs({ "windowStyle", "level", "behaviorAsLabels", "allowTextEntry", "closeOnEscape", "shadow" }) do
                view[name] = function() end
            end
            function view:html(page) self.page = page end
            function view:windowCallback(fn) self.callback = fn end
            function view:show() self.shown = true end
            function view:hide() self.shown = false end
            function view:isVisible() return self.shown end
            function view:alpha(value) self.opacity = value end
            function view:frame(frame)
                self.rect = frame or self.rect
                return self.rect
            end
            function view:evaluateJavaScript(script) mac.scripts[#mac.scripts + 1] = script end
            return view
        end,
    },
    settings = {
        get = function(key) return mac.settings[key] end,
        set = function(key, value) mac.settings[key] = value end,
        clear = function(key) mac.settings[key] = nil end,
    },
    fs = {
        attributes = function(path, name)
            if name == "modification" then return mac.binaryModified end
            local file = name == "size" and io.open(path, "r")
            if not file then return nil end
            local size = file:seek("end")
            file:close()
            return size
        end,
    },
    alert = { show = function(text) mac.alerts[#mac.alerts + 1] = text end },
    configdir = "/nonexistent",
    hotkey = { bind = function(mods, key, fn)
        mac.hotkeys[#mac.hotkeys + 1] = key
        mac.pressHotkey = fn
        return { delete = function() end }
    end },
}

-- A fresh copy of hub.lua with the parts it imports.
local function loadHub()
    local parts = {}
    local function import(name)
        if parts[name] == nil then
            parts[name] = assert(loadfile(SPOON .. name .. ".lua"))(import)
        end
        return parts[name]
    end
    return import("hub")
end

local function started()
    local out = {}
    for _, c in ipairs(mac.commands) do
        if c:match("^nohup ") then out[#out + 1] = c end
    end
    return out
end

case("hub flags are mapped generically and info supplies the token folder and endpoints", function()
    newMac()
    local Hub = loadHub()
    check(Hub.start({
        bin = "/bin/kobodraw-hub", log = "/tmp/hub log", data = "/notes folder",
        custom_name = "value with spaces and 'quote", enabled = true, disabled = false,
        book_pages = "all", obsidian = false,
    }), "hub did not start")
    local infoCommand, runCommand = mac.commands[2], started()[1]
    for _, command in ipairs({ infoCommand, runCommand }) do
        check(command:find("-custom-name 'value with spaces and '\\''quote'", 1, true), command)
        check(command:find("-book-pages 'all'", 1, true), command)
        check(command:find("-data '/notes folder'", 1, true), command)
        check(command:find("-enabled", 1, true), command)
        check(command:find("-disabled=false", 1, true), command)
        check(command:find("-obsidian=false", 1, true), command)
        check(not command:find("-bin", 1, true) and not command:find("-log", 1, true), command)
    end
    check(infoCommand:find(" info %-json"), infoCommand)
    check(Hub.token:path() == "/notes folder/local-token", Hub.token:path())
    check(Hub.info().ws == "ws://127.0.0.1:8787/ws", Hub.info().ws)
    check(runCommand:find(">> '/tmp/hub log' 2>&1", 1, true), runCommand)
    check(Hub.openReports(), "reports folder did not open")
    local reportsCommand = mac.commands[#mac.commands]
    check(reportsCommand:find("reports %-open %-data '/notes folder' %-reports '/notes folder/reports'"), reportsCommand)
end)

case("missing hub info is reported once and prevents starting the hub", function()
    newMac()
    mac.infoOK, mac.infoOutput = false, "unknown command info"
    local printed = {}
    local realPrint = print
    print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
    local Hub = loadHub()
    local startedNow, err = Hub.start({ bin = "/old/kobodraw-hub" })
    print = realPrint
    check(not startedNow and err and err:find("unknown command info", 1, true), "hub info failure: " .. tostring(err))
    check(#started() == 0 and hubs() == 0, "hub started without info")
    check(#printed == 1 and printed[1]:find("unknown command info", 1, true), table.concat(printed, " | "))
end)

case("Restart hub starts the hub again when the old one takes seconds to exit", function()
    newMac()
    local Hub = loadHub()
    check(Hub.start({ bin = "/bin/kobodraw-hub", export = "/notes" }), "first start")
    mac.exitSeconds = 3
    Hub.restart()
    run(15)
    check(hubs() == 1, "hubs running: " .. hubs())
    local s = started()
    check(#s == 2 and s[2]:find("-export '/notes'", 1, true), "second start: " .. tostring(s[2]))
end)

case("Restart hub starts the hub again when the old one exits at once", function()
    newMac()
    local Hub = loadHub()
    Hub.start({ bin = "/bin/kobodraw-hub" })
    Hub.restart()
    run(15)
    check(hubs() == 1 and #started() == 2, "hubs " .. hubs() .. ", starts " .. #started())
end)

case("a second start while the hub runs starts nothing", function()
    newMac()
    local Hub = loadHub()
    check(Hub.start({ bin = "/bin/kobodraw-hub" }), "first start")
    check(not Hub.start({ bin = "/bin/kobodraw-hub" }), "second start")
    check(hubs() == 1, "hubs running: " .. hubs())
end)

case("Restart hub leaves alone a hub the Spoon did not start (hub = false)", function()
    newMac()
    local Hub = loadHub()
    spawn("/bin/kobodraw-hub")
    Hub.restart()
    run(15)
    check(hubs() == 1, "hubs running: " .. hubs())
    for _, c in ipairs(mac.commands) do
        check(not c:match("^pkill ") and not c:match("^nohup "), "ran " .. c)
    end
end)

case("a hub from a binary whose path has ( ), + or . in it is found running", function()
    newMac()
    local Hub = loadHub()
    local bin = "/Users/me/Dropbox (Personal)/c++/.local/kobodraw-hub"
    check(Hub.start({ bin = bin }), "first start")
    check(Hub.running(bin), "the running hub was not found")
    check(not Hub.start({ bin = bin }), "a second hub was started")
end)

case("Restart hub waits as long as the old hub takes to save before it exits", function()
    newMac()
    local Hub = loadHub()
    Hub.start({ bin = "/bin/kobodraw-hub" })
    mac.exitSeconds = 40
    Hub.restart()
    run(60)
    check(hubs() == 1 and #started() == 2, "hubs " .. hubs() .. ", starts " .. #started())
end)

case("a config reload while Restart hub waits still starts the hub once the old one exits", function()
    newMac()
    local Hub = loadHub()
    Hub.start({ bin = "/bin/kobodraw-hub" })
    mac.exitSeconds = 5
    Hub.restart()
    run(1)
    reload()
    check(not loadHub().start({ bin = "/bin/kobodraw-hub" }), "a second hub was started while the old one saved")
    run(30)
    check(hubs() == 1 and #started() == 2, "hubs " .. hubs() .. ", starts " .. #started())
end)

case("Restart hub twice while the old hub saves starts one hub", function()
    newMac()
    local Hub = loadHub()
    Hub.start({ bin = "/bin/kobodraw-hub" })
    mac.exitSeconds = 5
    Hub.restart()
    run(1)
    Hub.restart()
    run(60)
    check(hubs() == 1 and #started() == 2, "hubs " .. hubs() .. ", starts " .. #started())
end)

case("a start finds a hub older than its binary and restarts it", function()
    newMac()
    local Hub = loadHub()
    Hub.start({ bin = "/bin/kobodraw-hub" })
    mac.procs[1].started, mac.binaryModified = os.time() - 100, os.time() - 10
    reload()
    Hub = loadHub()
    Hub.start({ bin = "/bin/kobodraw-hub" })
    run(15)
    check(hubs() == 1 and #started() == 2, "hubs " .. hubs() .. ", starts " .. #started())
    -- The new hub is newer than its binary: the next start leaves it.
    reload()
    loadHub().start({ bin = "/bin/kobodraw-hub" })
    run(15)
    check(#started() == 2, "starts " .. #started())
end)

case("kobodraw-hub pair, or another subcommand, is no running hub", function()
    newMac()
    local Hub = loadHub()
    spawn("/bin/kobodraw-hub pair")
    check(not Hub.running("/bin/kobodraw-hub"), "a subcommand was taken for the hub")
    check(Hub.start({ bin = "/bin/kobodraw-hub" }), "the hub was not started")
end)

case("a hub that refuses to start says why in an alert and the console", function()
    newMac()
    local log = os.tmpname()
    local file = io.open(log, "w")
    file:write("2026/12/14 08:00:00 shutting down\n")
    file:close()
    mac.refuse = "another kobodraw-hub (process 42) is running with the data folder /d; stop it first"
    local Hub = loadHub()
    local printed = {}
    local realPrint = print
    print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
    Hub.start({ bin = "/bin/kobodraw-hub", log = log })
    Hub.announce()
    run(3)
    print = realPrint
    os.remove(log)
    local want = "the hub did not start: " .. mac.refuse
    check(#mac.alerts == 1 and mac.alerts[1]:find(want, 1, true), "alerts: " .. table.concat(mac.alerts, " | "))
    check(table.concat(printed, "\n"):find(want, 1, true), "console: " .. table.concat(printed, " | "))
end)

case("a hub that starts shows no failure", function()
    newMac()
    local log = os.tmpname()
    local Hub = loadHub()
    Hub.start({ bin = "/bin/kobodraw-hub", log = log })
    Hub.announce()
    run(3)
    os.remove(log)
    check(#mac.alerts == 0, "alerts: " .. table.concat(mac.alerts, " | "))
end)

-- The command lines of the running processes.
local function running()
    local out = {}
    for _, p in ipairs(mac.procs) do
        if not exited(p) then out[#out + 1] = p.cmdline end
    end
    return table.concat(out, " | ")
end

case("a start stops a hub from another path that has the ports, waits for it, then starts its own", function()
    newMac()
    spawn("/old/place/kobodraw-hub -export /notes", { "8787", "8788" })
    mac.exitSeconds = 30
    local Hub = loadHub()
    check(not Hub.start({ bin = "/bin/kobodraw-hub" }), "started a hub while the old one still runs")
    run(20)
    check(#started() == 0, "started a hub while the old one still saves: " .. running())
    run(30)
    check(running() == "/bin/kobodraw-hub" and #started() == 1 and mac.clashes == 0,
        "running: " .. running() .. ", starts " .. #started() .. ", port clashes " .. mac.clashes)
end)

case("Restart hub stops a hub from another path that has the ports", function()
    newMac()
    local Hub = loadHub()
    Hub.start({ bin = "/bin/kobodraw-hub", http = "localhost:9797", tcp = ":9798" })
    mac.procs[1].exitAt = mac.now
    spawn("/Users/me/old bin/kobodraw-hub -tcp :9798", { "9798" })
    mac.exitSeconds = 5
    Hub.restart()
    run(30)
    check(running() == "/bin/kobodraw-hub -http localhost:9797 -tcp :9798" and mac.clashes == 0,
        "running: " .. running() .. ", port clashes " .. mac.clashes)
end)

case("a config reload while a hub from another path still saves starts the hub once it exits", function()
    newMac()
    spawn("/old/place/kobodraw-hub", { "8787", "8788" })
    mac.exitSeconds = 30
    loadHub().start({ bin = "/bin/kobodraw-hub" })
    run(1)
    reload()
    check(not loadHub().start({ bin = "/bin/kobodraw-hub" }), "a hub was started while the old one saved")
    run(10)
    check(#started() == 0, "a hub was started while the old one saved: " .. running())
    run(30)
    check(running() == "/bin/kobodraw-hub" and #started() == 1, "running: " .. running() .. ", starts " .. #started())
end)

case("another program on the hub's port, or a hub on other ports, is never stopped", function()
    newMac()
    spawn("/usr/bin/python3 -m http.server 8787", { "8787" })
    spawn("/old/place/kobodraw-hub -http localhost:7000 -tcp :7001", { "7000", "7001" })
    local Hub = loadHub()
    Hub.start({ bin = "/bin/kobodraw-hub" })
    Hub.restart()
    run(30)
    check(running() == "/usr/bin/python3 -m http.server 8787 | /old/place/kobodraw-hub -http localhost:7000 -tcp :7001",
        "running: " .. running())
end)

case("a hub binary too old to know info is never run: no hub starts in the foreground", function()
    newMac()
    mac.hub = "old"
    local Hub = loadHub()
    local startedNow, err = Hub.start({ bin = "/old/kobodraw-hub" })
    check(not startedNow and err:find("installer again", 1, true), tostring(err))
    for _, c in ipairs(mac.commands) do
        check(not c:find("info -json", 1, true) and not c:match("^nohup "), "ran " .. c)
    end
end)

case("kobodraw-hub info runs with a time limit", function()
    newMac()
    loadHub().start({ bin = "/bin/kobodraw-hub" })
    check(mac.commands[2]:match("^/usr/bin/perl %-e 'alarm shift; exec @ARGV' %d+ '/bin/kobodraw%-hub' info %-json"),
        mac.commands[2])
end)

case("Restart hub after hub = false leaves the user's own hub alone", function()
    newMac()
    spawn("/bin/kobodraw-hub", { "8787", "8788" })
    local Hub = loadHub()
    Hub.start(false)
    check(Hub.info() ~= nil, "no info with hub = false")
    Hub.restart()
    run(15)
    check(hubs() == 1, "hubs running: " .. hubs())
    for _, c in ipairs(mac.commands) do
        check(not c:match("^pkill ") and not c:match("^nohup ") and not c:match("^kill "), "ran " .. c)
    end
end)

case("an older running hub without a ready text still gets a ready line", function()
    newMac()
    local data = os.tmpname()
    os.remove(data)
    os.execute("mkdir " .. data)
    local file = io.open(data .. "/local-token", "w")
    file:write("secret\n")
    file:close()
    local Hub = loadHub()
    Hub.start({ bin = "/bin/kobodraw-hub", data = data })
    local realRequest = hs.http.doAsyncRequest
    hs.http.doAsyncRequest = function(_, _, _, _, callback) callback(200, '{"device_connected":false}') end
    local printed = {}
    local realPrint = print
    print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
    local ok, err = pcall(Hub.announce)
    print = realPrint
    hs.http.doAsyncRequest = realRequest
    os.execute("rm -r " .. data)
    check(ok, tostring(err))
    check(table.concat(printed, "\n"):find("the hub answers at", 1, true), table.concat(printed, " | "))
end)

-- A fresh KoboDraw Spoon whose overlay session is a stub that records its
-- url in mac.sessions. Returns the Spoon and its Hub part.
local function loadSpoon()
    local obj = assert(loadfile(SPOON .. "init.lua"))()
    local Session = obj._debug.import("session")
    Session.new = function(settings)
        local fake = { settings = settings, connection = { status = "connecting" }, stopped = false }
        function fake.start() mac.sessions[#mac.sessions + 1] = fake end
        function fake.stop() fake.stopped = true end
        fake.visible = false
        fake.pairing = obj._debug.import("pairing").new(function() return true end)
        function fake:setVisible(visible) self.visible = visible end
        function fake:status()
            return { running = true, connection = "connected", visible = self.visible, note = "n1", name = "Notes",
                frame = { visible = false }, pairSeconds = self.pairing:secondsLeft() }
        end
        return fake
    end
    return obj, obj._debug.import("hub")
end

-- The overlay sessions that run.
local function liveSessions()
    local out = {}
    for _, s in ipairs(mac.sessions) do
        if not s.stopped then out[#out + 1] = s end
    end
    return out
end

-- Whether Hub.announce asks the hub for its status.
local function announcing()
    for _, t in ipairs(mac.timers) do
        if t.fn and t.every == 1 then return true end
    end
    return false
end

case("run starts the hub, the overlay, the hotkey and the ready block", function()
    newMac()
    local obj = loadSpoon()
    obj:run({ hub = { bin = "/bin/kobodraw-hub" } })
    check(hubs() == 1, "hubs running: " .. hubs())
    local live = liveSessions()
    check(#live == 1 and live[1].settings.url == "ws://127.0.0.1:8787/ws", "overlay sessions: " .. #live)
    check(#mac.hotkeys == 1 and mac.hotkeys[1] == "p", "hotkeys: " .. #mac.hotkeys)
    check(announcing(), "no ready block")
    check(#mac.alerts == 0, "alerts: " .. table.concat(mac.alerts, " | "))
end)

case("run with the hub already running starts the overlay, the hotkey and the ready block", function()
    newMac()
    spawn("/bin/kobodraw-hub", { "8787", "8788" })
    local obj = loadSpoon()
    obj:run({ hub = { bin = "/bin/kobodraw-hub" } })
    check(hubs() == 1 and #started() == 0, "hubs " .. hubs() .. ", starts " .. #started())
    check(#liveSessions() == 1 and #mac.hotkeys == 1 and announcing(), "overlay, hotkey or ready block missing")
end)

case("run with hub = false starts no hub but the overlay, the hotkey and the ready block", function()
    newMac()
    local obj = loadSpoon()
    obj:run({ hub = false })
    check(#started() == 0, "a hub was started")
    check(#liveSessions() == 1 and #mac.hotkeys == 1 and announcing(), "overlay, hotkey or ready block missing")
end)

case("run with hub = false and no hub binary uses the overlay url", function()
    newMac()
    mac.hub = "missing"
    local obj = loadSpoon()
    obj:run({ hub = false, overlay = { url = "ws://127.0.0.1:9000/ws" } })
    local live = liveSessions()
    check(#live == 1 and live[1].settings.url == "ws://127.0.0.1:9000/ws", "overlay sessions: " .. #live)
    check(#mac.alerts == 0 and #mac.hotkeys == 1, "alerts: " .. table.concat(mac.alerts, " | "))
end)

case("run with a hub that is missing or too old says what to do and still binds the hotkey", function()
    for _, kind in ipairs({ "missing", "old" }) do
        newMac()
        mac.hub = kind
        local obj = loadSpoon()
        obj:run({ hub = { bin = "/bin/kobodraw-hub" } })
        check(#started() == 0 and #liveSessions() == 0, kind .. ": started something")
        check(#mac.alerts == 1 and mac.alerts[1]:find("run the kobo-draw installer again", 1, true),
            kind .. ": alerts: " .. table.concat(mac.alerts, " | "))
        check(#mac.hotkeys == 1, kind .. ": no hotkey")
    end
end)

case("run with an option the hub refuses says why", function()
    newMac()
    mac.infoOK, mac.infoOutput = false, "kobodraw-hub: flag provided but not defined: -nope\nUsage: ..."
    local obj = loadSpoon()
    obj:run({ hub = { bin = "/bin/kobodraw-hub", nope = "x" } })
    check(#mac.alerts == 1 and mac.alerts[1]:find("not defined: -nope", 1, true), "alerts: " .. table.concat(mac.alerts, " | "))
    check(#mac.hotkeys == 1, "no hotkey")
end)

case("Restart hub reads the info again and the overlay follows a new address", function()
    newMac()
    local obj = loadSpoon()
    obj:run({ hub = { bin = "/bin/kobodraw-hub" } })
    mac.http = "127.0.0.1:9797"
    obj._debug.api.restartHub()
    run(15)
    local live = liveSessions()
    check(#live == 1 and live[1].settings.url == "ws://127.0.0.1:9797/ws", "overlay url: " .. tostring(live[1] and live[1].settings.url))
    check(running() == "/bin/kobodraw-hub", "running: " .. running())
end)

case("a pairing result from an older hub without text still shows, with the tablet's name", function()
    newMac()
    local Pairing = loadSpoon()._debug.import("pairing")
    local pairing = Pairing.new(function() return true end)
    pairing:done({ id = "r1", name = "Kobo", result = "paired" })
    pairing:done({ id = "r2", name = "Kobo", result = "paired", text = "Paired with Kobo." })
    check(#mac.alerts == 2 and mac.alerts[1] == "Pairing with Kobo ended: paired" and mac.alerts[2] == "Paired with Kobo.",
        "alerts: " .. table.concat(mac.alerts, " | "))
end)

-- The Spoon running with its panel open and its page loaded. The local
-- token is a file the hub would have written.
local function openPanel()
    newMac()
    local data = os.tmpname()
    os.remove(data)
    os.execute("mkdir -p " .. data .. " && printf secret > " .. data .. "/local-token")
    local obj = loadSpoon()
    obj:run({ hub = { bin = "/bin/kobodraw-hub", data = data } })
    mac.pressHotkey()
    mac.fromPage("ready")
    os.execute("rm -r " .. data)
    return obj, liveSessions()[1]
end

-- The last request to a path that ends in ending.
local function requested(ending)
    for i = #mac.requests, 1, -1 do
        if mac.requests[i].url:sub(-#ending) == ending then return mac.requests[i] end
    end
    local urls = {}
    for i, r in ipairs(mac.requests) do urls[i] = r.url end
    error("no request to " .. ending .. " in " .. table.concat(urls, " "), 2)
end

case("the hotkey opens the panel, whose page follows the state, and closes it", function()
    local obj = openPanel()
    check(mac.view.shown, "no panel")
    check(mac.view.page:find("messageHandlers.kobodraw", 1, true), "not the panel's page")
    check(mac.view.rect.x == 1440 - 300 - 16 and mac.view.rect.y == 41, "place: " .. mac.view.rect.x .. "," .. mac.view.rect.y)
    check(mac.state.note == "Notes" and mac.state.connection == "connected" and mac.state.tablets == nil, "state")
    requested("/api/tablets").answer(200, '[{"id":"t1","name":"Kobo","added":1765000000,"connected":true},{"name":"no id"}]')
    check(#mac.state.tablets == 1 and mac.state.tablets[1].name == "Kobo" and mac.state.tablets[1].connected, "tablets")
    local requests = #mac.requests
    mac.view.shown = false -- the close button
    run(3)
    check(not obj._debug.panel.timer and #mac.requests == requests, "the closed panel still asks")
    mac.pressHotkey()
    check(mac.view.shown, "does not open again")
    mac.pressHotkey()
    check(not mac.view.shown, "does not close")
end)

case("the menu bar icon is there only with menubar = true and opens the panel", function()
    newMac()
    local obj = loadSpoon()
    local hub = { bin = "/bin/kobodraw-hub" }
    obj:run({ hub = hub })
    check(mac.menuIcons == 0, "an icon by default")
    for _ = 1, 2 do obj:run({ hub = hub, menubar = true }) end
    check(mac.menuIcons == 1, "icons: " .. mac.menuIcons)
    mac.clickIcon()
    check(mac.view.shown, "does not open")
    mac.clickIcon()
    check(not mac.view.shown, "does not close")
    obj:run({ hub = hub })
    check(mac.menuIcons == 0, "the icon stays when turned off")
end)

case("the panel's page gets a state only when it changed", function()
    openPanel()
    local sent = #mac.scripts
    mac.fromPage("grow", 100)
    check(#mac.scripts == sent, "sent " .. #mac.scripts - sent)
    mac.fromPage("overlay", true)
    check(#mac.scripts == sent + 1 and mac.state.overlay == true, "show ink")
    mac.fromPage("mouse", true)
    check(mac.settings["kobodraw.allowMouse"] == true and mac.state.mouse == true, "tablet mouse")
    mac.fromPage("no such action")
end)

case("every switch and button of the panel's page has an action", function()
    local obj = openPanel()
    local actions, n = obj._debug.import("panel").actions, 0
    for name in mac.view.page:gmatch('data%-%a+="(%a+)"') do
        n = n + 1
        check(actions[name], "no action " .. name)
    end
    for name in mac.view.page:gmatch('post%("(%a+)"') do
        n = n + 1
        check(actions[name], "no action " .. name)
    end
    check(n >= 17, "found only " .. n)
    -- The tablet's messages send people to these two.
    for _, label in ipairs({ "Pair a tablet", "Ask for screen pictures" }) do
        check(mac.view.page:find(">" .. label .. "<", 1, true), "no " .. label)
    end
end)

case("the panel grows with its page and moves up at the bottom of the screen", function()
    openPanel()
    local rect = mac.view.rect
    mac.fromPage("grow", 100)
    check(mac.view.rect.h == rect.h + 100 and mac.view.rect.y == rect.y, "height " .. mac.view.rect.h .. ", y " .. mac.view.rect.y)
    mac.view.rect = { x = rect.x, y = 600, w = rect.w, h = 250 }
    mac.fromPage("grow", 200)
    check(mac.view.rect.h == 450 and mac.view.rect.y == 450, "height " .. mac.view.rect.h .. ", y " .. mac.view.rect.y)
end)

case("the panel opens pairing, counts down and stops when the request ended", function()
    local _, session = openPanel()
    local realTime = os.time
    local now = realTime()
    os.time = function() return now end
    local ok, err = pcall(function()
        session.pairing:opened(180)
        run(1)
        check(mac.state.pairSeconds == 180, "seconds: " .. tostring(mac.state.pairSeconds))
        now = now + 30
        run(1)
        check(mac.state.pairSeconds == 150, "seconds: " .. tostring(mac.state.pairSeconds))
        session.pairing:done({ id = "r1", name = "Kobo", result = "paired" })
        run(1)
        check(mac.state.pairSeconds == nil, "still open: " .. tostring(mac.state.pairSeconds))
    end)
    os.time = realTime
    check(ok, err)
end)

case("the panel is invisible while the screen is captured", function()
    local _, session = openPanel()
    session.onCapture(true)
    check(mac.view.opacity == 0 and mac.view.shown, "in the picture")
    session.onCapture(false)
    check(mac.view.opacity == 1, "does not come back")
end)

case("the panel comes back where it was left, unless that is off every screen", function()
    for _, c in ipairs({ { 100, 200, 100 }, { 5000, 200, 1124 } }) do
        newMac()
        mac.settings["kobodraw.panel"] = { x = c[1], y = c[2] }
        loadSpoon():run({ hub = { bin = "/bin/kobodraw-hub" } })
        mac.pressHotkey()
        check(mac.view.rect.x == c[3], "x: " .. mac.view.rect.x)
    end
end)

case("the panel says what to do when the hub is missing", function()
    newMac()
    mac.hub = "missing"
    loadSpoon():run({ hub = { bin = "/bin/kobodraw-hub" } })
    mac.pressHotkey()
    check(not mac.state.running and mac.state.problem:find("run the kobo-draw installer again", 1, true), tostring(mac.state.problem))
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
