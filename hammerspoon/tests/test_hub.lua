-- Tests for KoboDraw.spoon/hub.lua with a fake hs that runs no shell
-- command: starting, stopping and restarting the hub process.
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
    -- at once instead of starting; alerts are the alerts shown.
    mac = { now = 0, timers = {}, procs = {}, exitSeconds = 0, commands = {},
        binaryModified = os.time() - 1000, settings = {}, alerts = {} }
end

-- Starts a process with the command line cmdline.
local function spawn(cmdline)
    mac.procs[#mac.procs + 1] = { cmdline = cmdline, started = os.time() }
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

-- Hammerspoon runs Lua 5.4; json.lua needs utf8.char when it loads.
utf8 = utf8 or { char = function() return "\239\191\189" end }

hs = {
    execute = function(command)
        mac.commands[#mac.commands + 1] = command
        local pattern = command:match("pgrep %-o %-f ('.-')%)") or command:match("^pgrep %-f ('.-') >/dev/null$")
            or command:match("^pkill %-f ('.-')$")
        if command:match("^ps %-o etime= ") then
            local p = matching(pattern)[1]
            if not p then return "", false end
            local age = os.time() - p.started
            return string.format("%02d:%02d:%02d\n", math.floor(age / 3600), math.floor(age / 60) % 60, age % 60), true
        end
        if command:match("^pgrep ") then
            return "", #matching(pattern) > 0
        end
        if command:match("^pkill ") then
            -- A hub saves and exports pending notes before it exits.
            local procs = matching(pattern)
            for _, p in ipairs(procs) do
                p.exitAt = math.min(p.exitAt or math.huge, mac.now + mac.exitSeconds)
            end
            return "", #procs > 0
        end
        if command:match("^nohup ") and mac.refuse then
            local log = io.open(command:match(">> '(.-)' 2>&1"), "a")
            log:write("2026/12/14 09:00:01 " .. mac.refuse .. "\n")
            log:close()
        elseif command:match("^nohup ") then
            -- The hub's command line: nohup runs the binary with the
            -- options after it.
            spawn((command:match("^nohup '(.-)' >>"):gsub("' ", " "):gsub(" '", " ")))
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
    http = { doAsyncRequest = function() end },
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

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
