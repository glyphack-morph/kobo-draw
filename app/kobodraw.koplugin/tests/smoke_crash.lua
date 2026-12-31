--[[
Smoke test of a KOReader that died with a note open: the real main.lua and
canvas with the stand-ins of tests/smoke_env.lua. Run on its own:

  luajit tests/smoke_crash.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_crash.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local codec = require("kobodraw.jsoncodec")

local function read(path)
    local f = io.open(path, "rb")
    local data = f and f:read("*a")
    if f then f:close() end
    return data
end

T.case("the next start of KOReader makes the note file whole, also when Draw is not opened", function()
    local plugin = KoboDraw:new{}
    local store = plugin.shared.store
    plugin:new_note()
    Env.tick()
    local note = Canvas.current().note
    for i = 1, 5 do
        Env.stroke({ 100, 100 + i * 30, 150, 110 + i * 30 })
        Env.advance(3)
    end
    T.eq(#note.elements, 5)
    T.truthy(read(store:changes_path(note.id)), "the strokes wait in the file of changes")
    -- KOReader dies here. It starts again, and the owner plugs in the cable.
    require("pluginshare").kobodraw = nil
    KoboDraw:new{}
    T.eq(#codec.decode(read(store:path(note.id))).elements, 5)
    T.eq(read(store:changes_path(note.id)), nil, "and nothing beside it")
end)

os.exit(T.report() and 0 or 1)
