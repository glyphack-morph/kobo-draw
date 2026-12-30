--[[
Pure parts of the device to hub protocol: NDJSON framing, the first lines
of a connection (hello, get_background), point batching for an open stroke,
rate limiting, and the comparison that decides which notes the tablet and
the hub do not agree on (notes_to_resend). No KOReader or socket requires;
time is always passed in as seconds.
]]

local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local DocJson = require("kobodraw.docjson")
local codec = require("kobodraw.jsoncodec")

local round = Geometry.round

local Protocol = {}

Protocol.VERSION = 3
Protocol.DEVICE = "kobo-libra-colour"
-- The name the Mac shows when the tablet asks to pair.
Protocol.DEVICE_NAME = "Kobo Libra Colour"
Protocol.APP = "kobo-draw/0.2"
Protocol.DEFAULT_PORT = 8788
Protocol.BATCH_INTERVAL = 0.05
Protocol.BATCH_POINTS = 16
Protocol.VIEW_INTERVAL = 0.2
Protocol.MAX_LINE = 64 * 1024 * 1024

-- First line of the stroke connection, with the token the tablet got when
-- it paired.
function Protocol.hello(token)
    return { t = "hello", proto = Protocol.VERSION, device = Protocol.DEVICE, app = Protocol.APP, token = token }
end

-- A whole number as JSON text with all its digits, or nil when n is not a
-- whole number that a double holds exactly. Some JSON encoders write large
-- whole numbers, such as the Unix milliseconds the hub uses for background
-- revs, as 1794390000123.0, which the hub does not read as an integer.
function Protocol.whole_number(n)
    if type(n) ~= "number" or n % 1 ~= 0 or math.abs(n) >= 2 ^ 53 then
        return nil
    end
    return string.format("%.0f", n)
end

-- First line of a connection that fetches one background image, ready to
-- send, with rev written as plain digits. nil when rev is not a whole
-- number.
function Protocol.get_background_line(note_id, rev, token)
    local digits = Protocol.whole_number(rev)
    if not digits then
        return nil
    end
    local head = codec.encode({ t = "get_background", note = note_id, token = token })
    return head:sub(1, -2) .. ',"rev":' .. digits .. "}\n"
end

-- Line telling the hub the tablet placed the screen picture of background
-- rev `rev` in the note, so the hub can forget it. nil when rev is not a
-- whole number.
function Protocol.background_taken_line(note_id, rev)
    local digits = Protocol.whole_number(rev)
    if not digits then
        return nil
    end
    local head = codec.encode({ t = "background", note = note_id, taken = true })
    return head:sub(1, -2) .. ',"rev":' .. digits .. "}\n"
end

-- Request line on the files connection for the bytes of one picture.
function Protocol.get_file_line(note_id, file_id, token)
    return codec.encode({ t = "get_file", note = note_id, file = file_id, token = token }) .. "\n"
end

-- Header line on the files connection before the `size` bytes of one
-- picture sent to the hub.
function Protocol.put_file_line(note_id, file_id, mime, size, token)
    return codec.encode({ t = "put_file", note = note_id, file = file_id, type = mime, size = size,
        token = token }) .. "\n"
end

-- One message as a single NDJSON line, newline included. A whole note goes out
-- with the JSON its elements were saved with (docjson.lua).
function Protocol.encode_line(msg)
    if msg.t == "note" then
        return '{"t":"note","note":' .. DocJson.encode(msg.note) .. "}\n"
    end
    return codec.encode(msg) .. "\n"
end

--[[
LineReader collects received bytes and hands back complete lines. A whole
note is one line of some MB that comes in hundreds of pieces, so the pieces
are kept apart until its end is there (size: their bytes together): joining
each to the ones before copies the line every time, and that garbage grows
faster than LuaJIT collects it.
]]
local LineReader = {}
LineReader.__index = LineReader
Protocol.LineReader = LineReader

function LineReader.new(max_line)
    return setmetatable({ pieces = {}, size = 0, max_line = max_line or Protocol.MAX_LINE }, LineReader)
end

-- Adds a chunk and returns the list of complete non empty lines. Returns
-- nil and an error when a line grows past the limit.
function LineReader:feed(chunk)
    local lines, start = {}, 1
    chunk = chunk or ""
    while start <= #chunk do
        local nl = chunk:find("\n", start, true)
        local piece = chunk:sub(start, nl and nl - 1)
        self.pieces[#self.pieces + 1], self.size = piece, self.size + #piece
        if not nl then
            break
        end
        local line = table.concat(self.pieces)
        self:reset()
        if line:sub(-1) == "\r" then
            line = line:sub(1, -2)
        end
        if line ~= "" then
            lines[#lines + 1] = line
        end
        start = nl + 1
    end
    if self.size > self.max_line then
        self:reset()
        return nil, "line too long"
    end
    return lines
end

function LineReader:reset()
    self.pieces, self.size = {}, 0
end

--[[
PointBuffer holds the samples of the stroke being drawn in flat arrays that
are allocated once and reused, so adding a sample allocates nothing.
]]
local PointBuffer = {}
PointBuffer.__index = PointBuffer
Protocol.PointBuffer = PointBuffer

local has_table_new, table_new = pcall(require, "table.new")

-- An empty list with room for n entries when LuaJIT can allocate it at once.
local function new_array(n)
    if has_table_new then
        return table_new(n, 0)
    end
    return {}
end

function PointBuffer.new(capacity)
    capacity = capacity or 4096
    return setmetatable({
        xs = new_array(capacity),
        ys = new_array(capacity),
        ps = new_array(capacity),
        count = 0,
    }, PointBuffer)
end

function PointBuffer:clear()
    self.count = 0
end

function PointBuffer:push(x, y, p)
    local n = self.count + 1
    self.xs[n] = x
    self.ys[n] = y
    self.ps[n] = p
    self.count = n
end

-- Points first..last relative to (x0, y0) and their pressures, rounded for
-- compact JSON as Excalidraw.freedraw rounds those of the finished stroke:
-- the position first, then the offset.
function PointBuffer:relative(first, last, x0, y0)
    local xs, ys, ps = self.xs, self.ys, self.ps
    local points, pressures = {}, {}
    for i = first, last do
        local n = i - first + 1
        points[n] = { round(round(xs[i], 2) - x0, 2), round(round(ys[i], 2) - y0, 2) }
        pressures[n] = round(ps[i], 3)
    end
    return codec.array(points), codec.array(pressures)
end

-- Absolute samples 1..count as separate lists, rounded.
function PointBuffer:lists()
    return self:rounded(self.count)
end

-- Absolute samples 1..last as separate lists, rounded.
function PointBuffer:rounded(last)
    local xs, ys, ps = {}, {}, {}
    for i = 1, last do
        xs[i] = round(self.xs[i], 2)
        ys[i] = round(self.ys[i], 2)
        ps[i] = round(self.ps[i], 3)
    end
    return xs, ys, ps
end

--[[
StrokeBatcher turns the samples of one open stroke into begin, pts and end
messages: a batch goes out once 16 points are waiting or 50 ms passed since
the last one, whichever comes first.
]]
local StrokeBatcher = {}
StrokeBatcher.__index = StrokeBatcher
Protocol.StrokeBatcher = StrokeBatcher

function StrokeBatcher.new(interval, max_points)
    return setmetatable({
        interval = interval or Protocol.BATCH_INTERVAL,
        max_points = max_points or Protocol.BATCH_POINTS,
        open = false,
    }, StrokeBatcher)
end

-- Starts tracking a stroke. `el` is a freedraw with everything the finished
-- stroke will have but its points (Excalidraw.piece makes both from it), so
-- the hub's stroke draws as the tablet's; the stroke's origin is its first
-- sample.
function StrokeBatcher:start(note_id, el, now)
    self.open = true
    self.note_id = note_id
    self.el = el
    self.sent = 0
    self.begun = false
    self.last_time = now
end

function StrokeBatcher:_message(source, last)
    local t = self.el
    if not self.begun then
        self.begun = true
        local xs, ys, ps = source:rounded(last)
        self.x0, self.y0 = xs[1], ys[1]
        self.sent = last
        return { t = "begin", note = self.note_id, el = Excalidraw.piece(t, t.id, xs, ys, ps, t.seed, t.updated) }
    end
    local points, pressures = source:relative(self.sent + 1, last, self.x0, self.y0)
    self.sent = last
    return { t = "pts", note = self.note_id, id = t.id, points = points, pressures = pressures }
end

-- Returns the next message due for the open stroke, or nil.
function StrokeBatcher:poll(now, source)
    if not self.open then
        return nil
    end
    local pending = source.count - self.sent
    if pending <= 0 then
        return nil
    end
    if pending < self.max_points and now - self.last_time < self.interval and self.begun then
        return nil
    end
    self.last_time = now
    return self:_message(source, source.count)
end

-- Closes the stroke, finished at `updated` (unix ms): returns the remaining
-- messages, ending with end.
function StrokeBatcher:finish(source, updated)
    if not self.open then
        return {}
    end
    local msgs = {}
    if source.count > self.sent or not self.begun then
        if source.count > 0 then
            msgs[#msgs + 1] = self:_message(source, source.count)
        end
    end
    if self.begun then
        msgs[#msgs + 1] = { t = "end", note = self.note_id, id = self.el.id, updated = updated }
    end
    self.open = false
    return msgs
end

-- Forgets the stroke without sending anything more.
function StrokeBatcher:cancel()
    self.open = false
end

--[[
Throttle lets an action through at most once per interval.
]]
local Throttle = {}
Throttle.__index = Throttle
Protocol.Throttle = Throttle

function Throttle.new(interval)
    return setmetatable({ interval = interval, last = -math.huge }, Throttle)
end

function Throttle:allow(now)
    if now - self.last < self.interval then
        return false
    end
    self.last = now
    return true
end

function Throttle:reset()
    self.last = -math.huge
end

-- The one comparison of the tablet's notes with the hub's. `locals` are
-- summaries { id, updated, sum (Note:sum), live }, live true for a note in
-- memory, `known` is the welcome's list. Returns the ids of the notes to
-- send whole, active note first, then newest first: those the hub lacks,
-- those the tablet changed later, and those whose elements differ, whoever
-- changed them (the hub answers with its merged copy). Second: the set of
-- the ids both sides hold the same. A hub that gives no sums cannot say
-- that it holds changes of the Mac's, so with it a live note always goes
-- and no note counts as the same.
function Protocol.notes_to_resend(locals, known, active_id)
    local hub = {}
    for _, k in ipairs(known or {}) do
        if type(k) == "table" and type(k.id) == "string" then
            hub[k.id] = k
        end
    end
    local out, same = {}, {}
    for _, n in ipairs(locals) do
        local k = hub[n.id]
        local differs
        if k and k.sum and n.sum then
            differs = k.sum ~= n.sum
        else
            differs = n.live
        end
        if not k or differs or (n.updated or 0) > (tonumber(k.updated) or 0) then
            out[#out + 1] = n
        elseif k.sum then
            same[n.id] = true
        end
    end
    table.sort(out, function(a, b)
        if a.id == active_id then return b.id ~= active_id end
        if b.id == active_id then return false end
        if (a.updated or 0) ~= (b.updated or 0) then
            return (a.updated or 0) > (b.updated or 0)
        end
        return a.id < b.id
    end)
    local ids = {}
    for i, n in ipairs(out) do
        ids[i] = n.id
    end
    return ids, same
end

-- Reconnect delays in seconds: 1, 2, 5, then 10 for every later try.
Protocol.BACKOFF = { 1, 2, 5, 10 }

function Protocol.backoff(attempt)
    local list = Protocol.BACKOFF
    return list[math.min(math.max(attempt, 1), #list)]
end

return Protocol
