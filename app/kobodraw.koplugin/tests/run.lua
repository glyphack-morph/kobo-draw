--[[
Runs every tests/test_*.lua under plain luajit and exits non zero on any
failure. Usage, from the plugin folder or anywhere:
  luajit tests/run.lua [pattern]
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
local pattern = arg and arg[1]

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

os.exit(T.report() and 0 or 1)
