--[[
The tablet's side of realtablet_test.go: the plugin's own code, run by
plain luajit against the hub's.

  luajit testdata/tablet.lua <plugin dir> sessions
    draws in notes the way the canvas does and prints, one JSON object per
    session: name, start (the note both sides agreed on), lines (each
    { text } the tablet sent, or { text, mac = true } for a change of the
    Mac's both sides took at that moment), what (what was done, for a failure),
    final (the tablet's note after them) and its sum.

  luajit testdata/tablet.lua <plugin dir> fold < pairs
    reads one JSON object per line, tablet (the tablet's note) and answer
    (the hub's merged copy of it, absent when the hub sent an ack), and
    prints the sum of the tablet's note before and after it took the answer.
]]
local plugin_dir, mode = arg[1], arg[2]
dofile(plugin_dir .. "/loader.lua").register(plugin_dir)
local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")
local Protocol = require("kobodraw.protocol")
local Style = require("kobodraw.style")
local SyncClient = require("kobodraw.sync")
local codec = require("kobodraw.jsoncodec")

if mode == "fold" then
    for line in io.lines() do
        local pair = assert(codec.decode(line))
        local note = assert(Ink.note_from_table(pair.tablet))
        local before = note:sum()
        if pair.answer then
            note:apply_remote({ t = "note", note = pair.answer })
        end
        print(codec.encode({ before = before, after = note:sum() }))
    end
    return
end

local BLACK = Ink.BLACK

local Session = {}
Session.__index = Session

local count = 0
-- A session on a new note that holds `elements` (raw ones, as in a file).
local function session(name, elements)
    count = count + 1
    local s = setmetatable({ name = name, lines = {}, what = {}, ms = os.time() * 1000 }, Session)
    local updated = math.floor(s.ms / 1000) - 100
    s.note = assert(Ink.note_from_table({ type = "excalidraw", elements = elements or {}, appState = { name = "Session " .. count },
        kobodraw = { id = "session-" .. count, format = Ink.FORMAT, created = updated, updated = updated } },
        function() return s.ms end))
    s.start = codec.encode(s.note:to_table())
    s.sync = SyncClient.new{ now = function() return s.ms / 1000 end }
    s.sync.state = "ready"
    s.sync.agreed[s.note.id] = s.note.updated
    s.points = Protocol.PointBuffer.new(64)
    return s
end

-- Lets `ms` pass and takes what the client wants to send.
function Session:pass(ms)
    self.ms = self.ms + ms
    self.sync:_produce(self.sync.now())
    for _, msg in ipairs(self.sync.queue) do
        self.lines[#self.lines + 1] = { text = (Protocol.encode_line(msg):gsub("\n", "")) }
    end
    self.sync.queue = {}
end

-- As Canvas:sync_effects and after_change.
function Session:changed(effects)
    if effects then
        self.sync:send_all(Ink.change_messages(self.note, effects))
        self.note:touch(math.floor(self.ms / 1000))
        self.sync:note_changed(self.note)
        self:pass(1)
    end
end

function Session:apply(...)
    self:changed({ self.note:apply(Ink.change(...)) })
end

function Session:undo() self:changed(self.note:undo()) end
function Session:redo() self:changed(self.note:redo()) end

-- As Canvas:start_stroke and finish_stroke: a wavy stroke of n points, 5 ms
-- apart.
function Session:stroke(x, y, n, style, groups)
    local note, points = self.note, self.points
    points:clear()
    local function push(i)
        points:push(x + i * 3.337, y + math.sin(i) * 4.219, 0.3 + 0.013 * (i % 20))
    end
    push(0)
    local t = Style.apply(Excalidraw.freedraw(note:next_id("freedraw"), "#e03131", 2, { x }, { y }, { 0.3 },
        note:next_seed(), note:now_ms()), style or {})
    if groups then
        t.groupIds = codec.array(groups)
    end
    self.sync:stroke_begin(note.id, t, points)
    for i = 1, n - 1 do
        self:pass(5)
        push(i)
    end
    local xs, ys, ps = points:lists()
    local el = Excalidraw.piece(t, t.id, xs, ys, ps, t.seed, note:now_ms())
    note:apply(Ink.change({}, { el }))
    self.sync:stroke_end(el.updated)
    self:changed({})
    return el.id
end

function Session:box(x, y, fill)
    local note = self.note
    local el = Excalidraw.box(note:next_id("rectangle"), "rectangle", BLACK, 2, x, y, x + 60.5, y + 40, note:next_seed(), note:now_ms())
    el.backgroundColor = fill or el.backgroundColor
    self:apply({}, { el })
    return el.id
end

-- A picture under everything, as CanvasPictures adds the Mac's screen.
function Session:bottom(x, y)
    local note = self.note
    self:apply({}, { Excalidraw.image(note:next_id("image"), "file1", x, y, 200, 100, note:next_seed(), note:now_ms()) }, false, 1)
end

function Session:els(ids)
    local out = {}
    for _, id in ipairs(ids) do
        out[#out + 1] = self.note.by_id[id]
    end
    return out
end

-- As Canvas:replace_elements: revise(el) gives the newer copy.
function Session:replace(ids, revise)
    local changes = {}
    self.note:begin_group()
    for _, el in ipairs(self:els(ids)) do
        changes[#changes + 1] = self.note:apply(Ink.change({ el }, { revise(el) }, true))
    end
    self.note:end_group()
    self:changed(changes)
end

function Session:move(ids, dx, dy)
    self:replace(ids, function(el) return Excalidraw.moved(el, dx, dy, self.ms) end)
end

function Session:delete(ids)
    self:apply(self:els(ids), {})
end

-- The pixel eraser from one point to the next, one undo step.
function Session:erase(points, r)
    self.note:begin_group()
    for _, p in ipairs(points) do
        self:changed(self.note:erase_pixels(p[1], p[2], r))
        self:pass(3)
    end
    self.note:end_group()
end

-- A change of the Mac's, whose clock may be ahead, as both sides take the
-- hub's line.
function Session:mac(msg)
    msg.note = self.note.id
    local text = codec.encode(msg)
    self.lines[#self.lines + 1] = { text = text, mac = true }
    self.note:apply_remote(codec.decode(text))
end

function Session:mac_ms()
    return self.ms + (math.random(4) == 1 and 5000 or 0)
end

function Session:mac_add(id, x, y)
    self:mac({ t = "update", el = Excalidraw.box(id, "ellipse", BLACK, 2, x, y, x + 30, y + 30, 1, self:mac_ms()) })
end

function Session:mac_move(id, dx, dy)
    local el = self.note.by_id[id]
    self:mac({ t = "update", el = Excalidraw.moved(el, dx, dy, self:mac_ms()) })
end

function Session:print()
    self:pass(1000)
    print(codec.encode({ name = self.name, start = self.start, lines = codec.array(self.lines), what = table.concat(self.what, ", "),
        final = codec.encode(self.note:to_table()), sum = self.note:sum() }))
end

-- What the canvas does, one thing after the other.
do
    local s = session("strokes")
    s:stroke(10.126, 20.555, 90)
    s:stroke(50, 60, 1)
    s:stroke(70, 90, 40, { opacity = 40, strokeStyle = "solid" })
    s:stroke(70, 120, 17, {}, { "g1", "g2" })
    s:print()

    s = session("a deleted box comes back under the ink")
    s:stroke(300, 300, 5)
    local box = s:box(0, 0, "#ffc9c9")
    s:stroke(5, 10, 12)
    s:pass(200)
    s:delete({ box })
    s:undo()
    s:redo()
    s:pass(50)
    s:undo()
    s:print()

    s = session("the pixel eraser splits a stroke")
    s:stroke(0, 0, 60)
    s:box(300, 0)
    s:erase({ { 50, 0 }, { 120, 0 }, { 125, 0 } }, 6)
    s:undo()
    s:redo()
    s:print()

    s = session("moved and restyled in place")
    local a, b = s:box(0, 0, "#ffc9c9"), s:stroke(5, 10, 12)
    s:stroke(8, 12, 9)
    s:move({ a, b }, 12.345, -7)
    s:replace({ a }, function(el) return Style.restyled(el, "opacity", 30, s.ms) end)
    s:undo()
    s:undo()
    s:redo()
    s:print()

    s = session("a picture under everything")
    s:stroke(0, 0, 12)
    s:bottom(-10, -10)
    s:undo()
    s:redo()
    s:print()

    s = session("several deleted at once and back")
    local ids = {}
    for i = 1, 6 do ids[i] = s:box(i * 5, i * 5, "#ffc9c9") end
    s:delete({ ids[5], ids[1], ids[2], ids[4] })
    s:undo()
    s:redo()
    s:undo()
    s:print()

    s = session("renamed, on both sides of a change")
    s:box(0, 0)
    s.note.name = "Another name"
    s.sync:note_renamed(s.note)
    s:box(9, 9)
    s:print()

    s = session("moved, one below deleted on the Mac, undone")
    a, b = s:box(0, 0, "#ffc9c9"), s:box(5, 5, "#ffc9c9")
    s:box(9, 9)
    s:move({ b }, 3, 3)
    s:mac({ t = "delete", ids = codec.array({ a }), at = s.ms })
    s:undo()
    s:print()
end

-- Anything in any order, with changes of the Mac's in between. The first
-- elements hold one the tablet cannot read (a text without its size, which
-- the hub completes).
math.randomseed(20261227)
local random = math.random
for n = 1, 200 do
    local start = {}
    for i = 1, random(0, 4) do
        start[i] = Excalidraw.box("r" .. i, "rectangle", BLACK, 2, i * 7, 0, i * 7 + 50, 50, i, i)
        if random(4) == 1 then
            start[i] = { id = "u" .. i, type = "text", x = 1, y = 2, text = "?", updated = i }
        end
    end
    local s = session("random " .. n, start)
    local macs = 0
    local function some(most)
        local ids, seen, els = {}, {}, s.note.elements
        for i = 1, math.min(random(most), #els) do
            local el = els[random(#els)]
            if not seen[el.id] then
                ids[#ids + 1], seen[el.id] = el.id, true
            end
        end
        return ids
    end
    local x, y
    local ops = {
        stroke = function() s:stroke(x, y, random(30)) end,
        box = function() s:box(x, y, "#ffc9c9") end,
        bottom = function() s:bottom(x, y) end,
        move = function() s:move(some(3), random(9), 2) end,
        delete = function() s:delete(some(3)) end,
        erase = function() s:erase({ { x, y }, { x + 9, y } }, 8) end,
        undo = function() s:undo() end,
        redo = function() s:redo() end,
        clear = function() if random(5) == 1 then s:changed({ s.note:clear() }) end end,
        mac_add = function() macs = macs + 1; s:mac_add("m" .. macs, x, y) end,
        mac_move = function() local id = some(1)[1]; if id then s:mac_move(id, 3, 4) end end,
        mac_delete = function() s:mac({ t = "delete", ids = codec.array(some(2)), at = s:mac_ms() }) end,
    }
    local names = {}
    for name in pairs(ops) do names[#names + 1] = name end
    table.sort(names)
    names[#names + 1], names[#names + 2], names[#names + 3] = "undo", "undo", "redo"
    for i = 1, random(3, 25) do
        x, y = random(0, 100), random(0, 60)
        local name = names[random(#names)]
        s.what[i] = name
        ops[name]()
        s:pass(random(0, 3))
    end
    s:print()
end
