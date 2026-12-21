-- No module of the plugin defines the same function twice: a second
-- `function KoboDraw:onReaderReady()` silently replaces the first, which
-- is what a merge of two branches that each add to a handler does. Reads
-- every module (not the tests) as text and lists the names a file defines
-- more than once at the start of a line (function A.b, function A:b, or
-- A.b = function).

local T = require("helper")

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local plugin_dir = script:match("^(.*)/[^/]+/[^/]+$")

-- The names defined more than once in `text`: { "name (lines a, b)" }.
local function duplicates(text)
    local seen, order, n = {}, {}, 0
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        n = n + 1
        local name = line:match("^function%s+([%w_]+[.:][%w_.:]+)%s*%(")
            or line:match("^([%w_]+%.[%w_.]+)%s*=%s*function%s*%(")
        if name then
            name = name:gsub(":", ".")
            if not seen[name] then
                seen[name] = {}
                order[#order + 1] = name
            end
            table.insert(seen[name], n)
        end
    end
    local out = {}
    for _, name in ipairs(order) do
        if #seen[name] > 1 then
            local lines = {}
            for i, l in ipairs(seen[name]) do lines[i] = tostring(l) end
            out[#out + 1] = name .. " (lines " .. table.concat(lines, ", ") .. ")"
        end
    end
    return out
end

T.case("no module of the plugin defines the same function name twice", function()
    local p = io.popen('cd "' .. plugin_dir .. '" && find . -name "*.lua" -not -path "./tests/*" | sort')
    local files = {}
    for line in p:lines() do
        files[#files + 1] = line:sub(3)
    end
    p:close()
    T.truthy(#files > 10, "no modules found in " .. plugin_dir)
    local bad = {}
    for _, name in ipairs(files) do
        local f = assert(io.open(plugin_dir .. "/" .. name, "rb"))
        local text = f:read("*a")
        f:close()
        for _, d in ipairs(duplicates(text)) do
            bad[#bad + 1] = name .. ": " .. d
        end
    end
    T.eq(table.concat(bad, "\n"), "", "functions defined twice")
end)

T.case("the check finds a method defined twice, in either spelling", function()
    local found = duplicates("function A:on()\nend\nlocal x = 1\nfunction A.on(self)\nend\nA.off = function() end\n")
    T.same(found, { "A.on (lines 1, 4)" })
    T.same(duplicates("A.off = function() end\nA.off = function() end\n"), { "A.off (lines 1, 2)" })
    T.same(duplicates("local function f() end\nlocal function f() end\n"), {}, "locals may be shadowed")
end)
