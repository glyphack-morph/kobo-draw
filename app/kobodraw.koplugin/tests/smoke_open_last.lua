--[[
Smoke check of "Open last note" (KoboDraw:open_last in main.lua) over the
stand-ins of tests/smoke_env.lua: the note file is read and decoded once,
not once to see whether it belongs to a book and again to open it. On the
tablet a note of 2,000 strokes decodes in some tenths of a second
(tests/bench_open_last.lua prints the cost of the second read).
Run on its own:

  luajit tests/smoke_open_last.lua
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_open_last.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")

local plugin = KoboDraw:new{}
local store, settings = plugin.shared.store, plugin.shared.settings

T.case("Open last note decodes the note file once", function()
    local note = store:create(os.time())
    note.name = "Last"
    assert(store:save(note))
    settings:set("last_note", note.id)
    -- The notes list has shown it: its index entry is fresh.
    store:list()
    local loads = 0
    local load = store.load
    store.load = function(self, id, ...)
        if id == note.id then
            loads = loads + 1
        end
        return load(self, id, ...)
    end
    plugin:open_last()
    Env.tick()
    store.load = load
    local open = Canvas.current()
    T.truthy(open and open.note.id == note.id, "the last note is open")
    if open then
        Env.UIManager:close(open)
    end
    T.eq(loads, 1)
end)

Env.done = true
os.exit(T.report() and 0 or 1)
