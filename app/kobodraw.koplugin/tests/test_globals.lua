-- No module of the plugin reads or writes a global by mistake: a local
-- used before its declaration compiles to a global access and is nil at
-- run time. Checks the bytecode of every module (not the tests) for global
-- reads and writes outside Lua's own names and KOReader's.

local T = require("helper")

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local plugin_dir = script:match("^(.*)/[^/]+/[^/]+$")

-- Lua's and LuaJIT's own globals, and the ones KOReader sets.
local ALLOWED = {}
for name in ([[
_G _VERSION arg assert bit collectgarbage coroutine debug dofile error gcinfo getfenv getmetatable io ipairs jit
load loadfile loadstring math module newproxy next os package pairs pcall print rawequal rawget rawlen rawset
require select setfenv setmetatable string table tonumber tostring type unpack xpcall
G_reader_settings G_defaults
]]):gmatch("%S+") do
    ALLOWED[name] = true
end

local ok_util, jutil = pcall(require, "jit.util")
local ok_vmdef, vmdef = pcall(require, "jit.vmdef")

-- The global reads and writes in a function and the functions inside it:
-- { { op, name, line }, ... }.
local function globals_of(fn, out)
    local band, shr = bit.band, bit.rshift
    local names = vmdef.bcnames
    local pc = 1
    while true do
        local ins = jutil.funcbc(fn, pc)
        if not ins then
            break
        end
        local op = names:sub(6 * band(ins, 0xff) + 1, 6 * band(ins, 0xff) + 6):gsub("%s+$", "")
        if op == "GGET" or op == "GSET" then
            local name = jutil.funck(fn, -shr(ins, 16) - 1)
            out[#out + 1] = { op, tostring(name), jutil.funcinfo(fn, pc).currentline }
        end
        pc = pc + 1
    end
    for n = -1, -1000000, -1 do
        local k = jutil.funck(fn, n)
        if k == nil then
            break
        end
        if type(k) == "proto" then
            globals_of(k, out)
        end
    end
    return out
end

T.case("no module of the plugin uses a global by mistake", function()
    if not (ok_util and ok_vmdef) then
        io.write("  (skipped: this LuaJIT has no jit.util or jit.vmdef)\n")
        return
    end
    local files = {}
    local p = io.popen('cd "' .. plugin_dir .. '" && find . -name "*.lua" -not -path "./tests/*" | sort')
    for line in p:lines() do
        files[#files + 1] = line:sub(3)
    end
    p:close()
    T.truthy(#files > 10, "no modules found in " .. plugin_dir)
    local bad = {}
    for _, name in ipairs(files) do
        local fn, err = loadfile(plugin_dir .. "/" .. name)
        T.truthy(fn, tostring(err))
        for _, g in ipairs(globals_of(fn, {})) do
            if not ALLOWED[g[2]] then
                bad[#bad + 1] = string.format("%s:%s %s %s", name, tostring(g[3]), g[1], g[2])
            end
        end
    end
    T.eq(table.concat(bad, "\n"), "", "globals used")
end)

T.case("the check finds a local used before its declaration", function()
    if not (ok_util and ok_vmdef) then
        return
    end
    local fn = assert(loadstring("local function f() return later end\nlocal later = 1\nreturn f"))
    local found = globals_of(fn, {})
    T.eq(#found, 1)
    T.eq(found[1][1], "GGET")
    T.eq(found[1][2], "later")
    T.eq(found[1][3], 1)
end)
