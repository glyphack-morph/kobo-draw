--[[
Storage benchmark, not part of run.lua. Saves, loads and lists a
synthetic dense note (2000 pen strokes of 60 points and 120 shapes, the
speed test's) the way the store does, then a page note of a flowing book
(300 strokes of 60 points) without and with the word each stroke lies at
(word_anchor.lua), and prints timings and the Lua heap growth. Usage, from the plugin folder:

  luajit tests/bench_store.lua

The JSON backend is lua-rapidjson when it can be required (as on the
device: put a rapidjson.so built for this machine on LUA_CPATH), rxi
otherwise. Writes go to a temporary folder; without KOReader's ffi/util
they skip the fsync the device does, so the write lines show encode and
copy only.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local plugin_dir = tests_dir:match("^(.*)/[^/]+$")
package.path = tests_dir .. "/?.lua;" .. package.path
dofile(plugin_dir .. "/loader.lua").register(plugin_dir)

jit.opt.start("loopunroll=45")

local Ink = require("kobodraw.ink")
local SpeedTest = require("kobodraw.speedtest")
local Store = require("kobodraw.store")
local codec = require("kobodraw.jsoncodec")

local dir = os.tmpname()
os.remove(dir)
os.execute('mkdir -p "' .. dir .. '"')

local function list_dir(d)
    local out = {}
    local p = io.popen('ls -a "' .. d .. '" 2>/dev/null')
    for name in p:lines() do
        out[#out + 1] = name
    end
    p:close()
    return out
end

local store = Store.new{ dir = dir, list_dir = list_dir, clock = function() return 1765000000000 end }

local ROUNDS = tonumber(os.getenv("KOBODRAW_ROUNDS") or "") or 5

local function time(label, fn)
    fn()
    local rounds, kbs = {}, {}
    for r = 1, ROUNDS do
        collectgarbage()
        collectgarbage("stop")
        local m0 = collectgarbage("count")
        local t0 = os.clock()
        fn()
        rounds[r] = (os.clock() - t0) * 1000
        kbs[r] = collectgarbage("count") - m0
        collectgarbage("restart")
    end
    table.sort(rounds)
    table.sort(kbs)
    local mid = math.floor(ROUNDS / 2) + 1
    io.write(string.format("%-46s %9.2f ms %10.0f KB\n", label, rounds[mid], kbs[mid]))
end

local note = Ink.new_note{ id = "bench-dense", name = "Dense", created = 1, updated = 1,
    elements = SpeedTest.synthetic_elements{} }
io.write(string.format("%d elements, JSON backend %s\n", #note.elements, codec.backend))

local DocJson = require("kobodraw.docjson")
local Excalidraw = require("kobodraw.excalidraw")
local text
time("encode, no element JSON kept (first save)", function()
    DocJson.forget()
    text = store:encode(note)
end)
io.write(string.format("%-46s %9.2f MB\n", "file size", #text / 1048576))
time("encode the whole note with codec.encode", function() text = codec.encode(note:to_table()) end)
-- An autosave after a stroke: one new element, the rest unchanged.
local seq = 0
local function new_stroke()
    seq = seq + 1
    local xs, ys, ps = {}, {}, {}
    for k = 1, 60 do
        xs[k], ys[k], ps[k] = 100 + k * 3 + seq, 200 + (k % 7) * 2, 0.5
    end
    note:apply(Ink.change({}, { Excalidraw.freedraw("new" .. seq, "#1e1e1e", 1, xs, ys, ps, seq, 1) }))
end
store:encode(note)
time("encode after one new stroke", function()
    new_stroke()
    text = store:encode(note)
end)
time("save after one new stroke (encode + write + rename)", function()
    new_stroke()
    assert(store:save(note))
end)
time("decode only", function() assert(codec.decode(text)) end)
time("load (read + decode + note_from_table)", function() assert(store:load(note.id)) end)
local loaded = store:load(note.id)
time("first spatial index of a loaded note", function()
    loaded.index = nil
    loaded:spatial()
end)

-- A page note of a flowing book, its strokes with and without their words.
local WordAnchor = require("kobodraw.word_anchor")
for _, words in ipairs({ false, true }) do
    local what = words and "with words" or "without words"
    local book = { title = "Bench", file = "/mnt/onboard/bench.epub", id = "bench" }
    local page = assert(store:new_page(1765000000, book, { n = words and 2 or 1, w = 1264, h = 1680, of = 300,
        layout = "3539043688 300 1264x1680" }))
    local els = {}
    for i = 1, 300 do
        local xs, ys, ps = {}, {}, {}
        local x0, y0 = 20 + (i * 37) % 1100, 40 + (i * 53) % 1500
        for k = 1, 60 do
            xs[k], ys[k], ps[k] = x0 + k * 1.7 + (k * k % 5) * 0.31, y0 + (k * 7 % 23) * 1.3, 0.5
        end
        local el = Excalidraw.freedraw("s" .. i, "#1e1e1e", 2, xs, ys, ps, i, 1765000000000)
        if words then
            local at = "/body/DocFragment[12]/body/div[2]/p[" .. 10 + i % 14 .. "]/text()[1]."
            WordAnchor.fresh(el, WordAnchor.make(el, { from = at .. 100 + i, to = at .. 107 + i, box = { x0 - 4, y0 - 6, 131, 64 } }))
        end
        els[i] = el
    end
    page:apply(Ink.change({}, els))
    assert(store:save(page))
    io.write(string.format("%-46s %9.1f KB\n", "300 strokes " .. what .. ", file size", #store:encode(page) / 1024))
    time("300 strokes " .. what .. ", load", function() assert(store:load(page.id, book)) end)
    time("300 strokes " .. what .. ", encode (first save)", function()
        DocJson.forget()
        store:encode(page)
    end)
    store:delete(page.id)
end

-- The notes list: 40 small notes and the dense one, with the index.
for i = 1, 40 do
    local n = store:create(1765000000 + i, function() return i end)
    n.name = "Note " .. i
    store:save(n)
end
store.summaries = nil
time("list 41 notes, index read from disk", function()
    store.summaries = nil
    store:list()
end)
time("list 41 notes, index in memory", function() store:list() end)

os.execute('rm -rf "' .. dir .. '"')
