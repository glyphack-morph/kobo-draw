--[[
The tablet's half of the book round trip (TestTabletAppliesBookLines):
feeds the lines the hub sent to the tablet's own sync client and store,
over the tablet's notes as they were before the Mac's edit.

  luajit testdata/roundtrip.lua <plugin dir> <round trip dir>

The round trip dir holds notes/<id>.json and lines.ndjson.
]]
local plugin_dir, rt = arg[1], arg[2]
package.path = plugin_dir .. "/tests/?.lua;" .. package.path
dofile(plugin_dir .. "/loader.lua").register(plugin_dir)
local T = require("helper")
local Store = require("kobodraw.store")
local SyncClient = require("kobodraw.sync")
local Ink = require("kobodraw.ink")
local codec = require("kobodraw.jsoncodec")

local function list_dir(dir)
    local out = {}
    local p = io.popen('ls "' .. dir .. '" 2>/dev/null')
    for name in p:lines() do out[#out + 1] = name end
    p:close()
    return out
end

local function read(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("*a")
    f:close()
    return s
end

local dir = os.tmpname()
os.remove(dir)
dir = dir .. "-roundtrip"
os.execute('mkdir -p "' .. dir .. '"')
local store = Store.new{ dir = dir, list_dir = list_dir, make_dir = function(d) os.execute('mkdir -p "' .. d .. '"') end,
    clock = function() return 1 end }
local notes = {}
for _, name in ipairs(list_dir(rt .. "/notes")) do
    local note = assert(Ink.note_from_table(codec.decode(read(rt .. "/notes/" .. name))))
    assert(store:save(note))
    notes[#notes + 1] = note
end
local function find(pred)
    for _, n in ipairs(notes) do
        if pred(n) then return n end
    end
end
local own = find(function(n) return not n.page end)
local p2 = find(function(n) return n.page and n.page.n == 2 end)
local p5 = find(function(n) return n.page and n.page.n == 5 end)

local client = SyncClient.new{ store = store, now = function() return 0 end }
for line in io.lines(rt .. "/lines.ndjson") do
    client:_apply_line(line)
end
client:_store_changes()

T.case("the hub's lines, applied by the tablet", function()
    local o, a, b = store:load(own.id), store:load(p2.id), store:load(p5.id)
    T.truthy(o.by_id.macsheet, "stroke on the own note")
    T.eq(o.by_id.macsheet and o.by_id.macsheet.x, 50)
    T.truthy(o.by_id[own.elements[1].id], "the own note's ink stays")
    T.eq(b.by_id.r1, nil, "r1 deleted on page 5")
    T.truthy(b.by_id.r2, "page 5's r2 stays")
    T.truthy(b.by_id.macbeside, "stroke beside page 5")
    T.eq(b.by_id.macbeside and b.by_id.macbeside.x, 640)
    local moved = b.by_id[p2.id .. "_r2"]
    T.truthy(moved, "r2 moved to page 5")
    T.eq(moved and moved.y, 100)
    T.eq(a.by_id.r2, nil, "r2 gone from page 2")
    T.truthy(a.by_id.r1, "page 2's r1 stays")
    T.truthy(a.by_id.macp3, "the stroke on page 3, which has no note, in page 2's")
    T.truthy(a.by_id.macplace, "the named frame on page 2 stays in the note")
    T.eq(a.by_id.macplace and a.by_id.macplace.name, "Budget", "the frame name stays on the tablet")
    T.eq(store:find_page(own.book, 3, "L1"), nil, "no note for page 3")
end)
os.execute('rm -rf "' .. dir .. '"')
os.exit(T.report() and 0 or 1)
