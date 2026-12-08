--[[
Pure parts of the device to hub protocol: NDJSON framing, the first lines
of a connection (hello, get_background), point batching for an open stroke,
rate limiting, and the welcome comparison that decides which notes to
resend. No KOReader or socket requires; time is always passed in as
seconds.
]]

local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local Groups = require("kobodraw.groups")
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
Protocol.SNAPSHOT_INTERVAL = 60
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

-- One message as a single NDJSON line, newline included.
function Protocol.encode_line(msg)
    return codec.encode(msg) .. "\n"
end

--[[
LineReader collects received bytes and hands back complete lines.
]]
local LineReader = {}
LineReader.__index = LineReader
Protocol.LineReader = LineReader

function LineReader.new(max_line)
    return setmetatable({ buf = "", max_line = max_line or Protocol.MAX_LINE }, LineReader)
end

-- Adds a chunk and returns the list of complete non empty lines. Returns
-- nil and an error when a line grows past the limit.
function LineReader:feed(chunk)
    local lines = {}
    if chunk and chunk ~= "" then
        self.buf = self.buf .. chunk
    end
    local start = 1
    while true do
        local nl = self.buf:find("\n", start, true)
        if not nl then
            break
        end
        local line = self.buf:sub(start, nl - 1):gsub("\r$", "")
        if line ~= "" then
            lines[#lines + 1] = line
        end
        start = nl + 1
    end
    self.buf = self.buf:sub(start)
    if #self.buf > self.max_line then
        self.buf = ""
        return nil, "line too long"
    end
    return lines
end

function LineReader:reset()
    self.buf = ""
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
-- compact JSON.
function PointBuffer:relative(first, last, x0, y0)
    local xs, ys, ps = self.xs, self.ys, self.ps
    local points, pressures = {}, {}
    for i = first, last do
        local n = i - first + 1
        points[n] = { round(xs[i] - x0, 2), round(ys[i] - y0, 2) }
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

-- Starts tracking a stroke. `header` holds id, color, width, seed,
-- updated (unix ms) and optionally groups (the stroke's groupIds, deepest
-- first); the stroke's origin is its first sample.
function StrokeBatcher:start(note_id, header, now)
    self.open = true
    self.note_id = note_id
    self.header = header
    self.sent = 0
    self.begun = false
    self.last_time = now
end

function StrokeBatcher:_message(source, last)
    local h = self.header
    if not self.begun then
        self.begun = true
        local xs, ys, ps = source:rounded(last)
        self.x0, self.y0 = xs[1], ys[1]
        self.sent = last
        local el = Excalidraw.freedraw(h.id, h.color, h.width, xs, ys, ps, h.seed, h.updated)
        if h.groups then
            el.groupIds = Groups.copy(h.groups)
        end
        return { t = "begin", note = self.note_id, el = el }
    end
    local points, pressures = source:relative(self.sent + 1, last, self.x0, self.y0)
    self.sent = last
    return { t = "pts", note = self.note_id, id = h.id, points = points, pressures = pressures }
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

-- Closes the stroke: returns the remaining messages, ending with end.
function StrokeBatcher:finish(source)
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
        msgs[#msgs + 1] = { t = "end", note = self.note_id, id = self.header.id }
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

-- Ids of local notes the hub lacks or holds an older copy of, active note
-- first, then newest first. `locals` are summaries {id, updated}, `known`
-- is the welcome list.
function Protocol.notes_to_resend(locals, known, active_id)
    local hub = {}
    for _, k in ipairs(known or {}) do
        if type(k) == "table" and type(k.id) == "string" then
            hub[k.id] = tonumber(k.updated) or 0
        end
    end
    local out = {}
    for _, n in ipairs(locals) do
        local theirs = hub[n.id]
        if theirs == nil or (n.updated or 0) > theirs then
            out[#out + 1] = n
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
    return ids
end

-- Reconnect delays in seconds: 1, 2, 5, then 10 for every later try.
Protocol.BACKOFF = { 1, 2, 5, 10 }

function Protocol.backoff(attempt)
    local list = Protocol.BACKOFF
    return list[math.min(math.max(attempt, 1), #list)]
end

return Protocol
