--[[
Runs every tests/test_*.lua under plain luajit and exits non zero on any
failure. Usage, from the plugin folder or anywhere:
  luajit tests/run.lua [--smoke] [pattern]
With --smoke it also runs the slower tests/smoke_*.lua, each in a luajit
process of its own, KOBODRAW_TEST_JOBS of them at once (4 unless set; 1
runs them one after the other). That takes about 50 seconds with 4 and
three minutes with 1 (measured on a Linux machine with 5 cores).
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    local pwd = io.popen("pwd"):read("*l")
    script = pwd .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local plugin_dir = tests_dir:match("^(.*)/[^/]+$")

package.path = tests_dir .. "/?.lua;" .. package.path
dofile(plugin_dir .. "/loader.lua").register(plugin_dir)

local T = require("helper")
local smoke = false
local pattern
for _, a in ipairs(arg or {}) do
    if a == "--smoke" then
        smoke = true
    else
        pattern = a
    end
end

local files = {}
local p = io.popen('ls "' .. tests_dir .. '"')
for name in p:lines() do
    if name:match("^test_.*%.lua$") and (not pattern or name:find(pattern, 1, true)) then
        files[#files + 1] = name
    end
end
p:close()
table.sort(files)

for _, name in ipairs(files) do
    T.file(name)
    local ok, err = pcall(dofile, tests_dir .. "/" .. name)
    if not ok then
        T.load_error(name, err)
    end
end

-- A smoke script loads KOReader stand-ins into package.loaded and turns
-- the JIT off, so it runs apart; its summary line is added to the count.
local function report_smoke(name, out)
    T.file(name)
    local passed, failed = out:match("\n(%d+) passed, (%d+) failed\n")
    if not passed then
        T.load_error(name, out)
        return
    end
    T.passed = T.passed + tonumber(passed)
    T.failed = T.failed + tonumber(failed)
    if tonumber(failed) > 0 then
        T.failures[#T.failures + 1] = out
    end
    io.write(string.format("  %s passed, %s failed\n", passed, failed))
end

-- The smoke scripts run KOBODRAW_TEST_JOBS at once, each into an output
-- file of its own that appears when it ends, and are reported in name
-- order, so the output is the same for any number of jobs.
if smoke then
    local names = {}
    local ls = io.popen('ls "' .. tests_dir .. '"')
    for name in ls:lines() do
        if name:match("^smoke_.*%.lua$") and name ~= "smoke_env.lua"
            and (not pattern or name:find(pattern, 1, true)) then
            names[#names + 1] = name
        end
    end
    ls:close()
    local jobs = math.max(1, tonumber(os.getenv("KOBODRAW_TEST_JOBS") or "") or 4)
    local dir = os.tmpname()
    os.remove(dir)
    os.execute('mkdir -p "' .. dir .. '"')
    local running, outs = {}, {}
    local count, started, reported = 0, 0, 0
    while reported < #names do
        for i, proc in pairs(running) do
            local f = io.open(dir .. "/" .. i, "rb")
            if f then
                outs[i] = f:read("*a")
                f:close()
                proc:close()
                running[i], count = nil, count - 1
            end
        end
        while outs[reported + 1] do
            reported = reported + 1
            report_smoke(names[reported], outs[reported])
            outs[reported] = nil
        end
        while count < jobs and started < #names do
            started, count = started + 1, count + 1
            local out = dir .. "/" .. started
            running[started] = io.popen('cd "' .. plugin_dir .. '" && luajit "' .. tests_dir .. "/" .. names[started]
                .. '" > "' .. out .. '.part" 2>&1; mv "' .. out .. '.part" "' .. out .. '"')
        end
        if reported < #names then
            os.execute("sleep 0.1")
        end
    end
    os.execute('rm -rf "' .. dir .. '"')
end

os.exit(T.report() and 0 or 1)
