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

-- A fake Mac: hub processes that the shell commands start and stop, and
-- timers on a clock that only moves in run.
local mac

local function newMac()
    mac = { now = 0, timers = {}, hubs = 0, exitSeconds = 0, commands = {} }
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
        if command:match("^pgrep ") then
            if mac.hubs == 0 then return "", false end
            -- pgrep reads its pattern as an extended regular expression;
            -- grep -E reads it the same way.
            local pattern = command:match("^pgrep %-f ('.*') >/dev/null$")
            local check = io.popen("printf '%s\\n' " .. mac.cmdline .. " | grep -Eq " .. pattern .. " && echo yes")
            local found = check:read("a") == "yes\n"
            check:close()
            return "", found
        end
        if command:match("^pkill ") then
            -- A hub saves and exports pending notes before it exits.
            local count = mac.hubs
            later(mac.exitSeconds, function() mac.hubs = mac.hubs - count end)
            return "", count > 0
        end
        if command:match("^nohup ") then
            -- The hub's command line, as pgrep -f sees it: nohup runs the
            -- binary with the options after it.
            mac.hubs = mac.hubs + 1
            mac.cmdline = "'" .. command:match("^nohup '(.-)' >>"):gsub("' ", " "):gsub(" '", " ") .. "'"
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
    check(mac.hubs == 1, "hubs running: " .. mac.hubs)
    local s = started()
    check(#s == 2 and s[2]:find("-export '/notes'", 1, true), "second start: " .. tostring(s[2]))
end)

case("Restart hub starts the hub again when the old one exits at once", function()
    newMac()
    local Hub = loadHub()
    Hub.start({ bin = "/bin/kobodraw-hub" })
    Hub.restart()
    run(15)
    check(mac.hubs == 1 and #started() == 2, "hubs " .. mac.hubs .. ", starts " .. #started())
end)

case("a second start while the hub runs starts nothing", function()
    newMac()
    local Hub = loadHub()
    check(Hub.start({ bin = "/bin/kobodraw-hub" }), "first start")
    check(not Hub.start({ bin = "/bin/kobodraw-hub" }), "second start")
    check(mac.hubs == 1, "hubs running: " .. mac.hubs)
end)

case("Restart hub leaves alone a hub the Spoon did not start (hub = false)", function()
    newMac()
    local Hub = loadHub()
    mac.hubs = 1
    Hub.restart()
    run(15)
    check(mac.hubs == 1, "hubs running: " .. mac.hubs)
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

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
