--[[
Moves the bytes of pictures between the tablet and the hub.

Note lines carry only a picture's metadata; its bytes go over a second
pinned TLS connection to the same paired Mac, the files connection, so a
large picture never holds up strokes. Each request line carries the token
of the paired Mac, like the stroke connection's hello:

  {"t":"get_file","note":N,"file":F,"token":T}
      -> {"t":"image","note":N,"file":F,"type":"image/png","size":S,"w":W,"h":H}
         and S raw bytes, or {"t":"image","note":N,"file":F,"error":"..."}
  {"t":"put_file","note":N,"file":F,"type":"image/png","size":S,"token":T}
      and S raw bytes -> {"t":"file_stored","note":N,"file":F} or the same
      with "error"

The work is queued: uploads of pictures the hub said it lacks (the welcome's
need list and need_file lines), downloads of pictures a note shows whose
bytes the tablet lacks (found at welcome, from file lines and from notes
the hub sent). The queue runs from the sync client's main loop hook, one
picture per pass and only while the pen is away and nothing else holds it
off, since each transfer blocks. In a round (SyncClient:sync) the screen
waits anyway: the pictures go once the notes are agreed on, and a transfer
that fails ends the round. The files connection stays open while
work is queued and is closed once the queue is empty.

Everything goes through the sync client (network, paired Macs, store,
clock), so this also runs under plain luajit with the test fakes.
]]

local Protocol = require("kobodraw.protocol")
local Tls = require("kobodraw.tls")
local codec = require("kobodraw.jsoncodec")

local FileSync = {}
FileSync.__index = FileSync

-- Seconds to wait before the next try after a transfer failed, doubling
-- up to the last value.
FileSync.BACKOFF = { 2, 5, 15, 60 }
-- Seconds each blocking step of a transfer may take, and a whole picture.
FileSync.STEP_TIMEOUT = 10
FileSync.TOTAL_TIMEOUT = 60
-- The largest picture moved, in bytes: the hub's limit.
FileSync.MAX_BYTES = 16 * 1024 * 1024

local function key(note_id, file_id)
    return note_id .. "/" .. file_id
end

-- sync is the SyncClient. on_file(note_id, file_id) is set by the open
-- canvas and is called when the bytes of a picture arrived.
function FileSync.new(sync)
    return setmetatable({
        sync = sync,
        -- Work in order: { kind = "get" or "put", note, file }.
        queue = {},
        queued = {},
        -- Transfers the hub refused or that cannot be done, by key: not
        -- tried again until the next connection.
        refused = {},
        failures = 0,
        next_try = -math.huge,
        link = nil,
        mac = nil,
        on_file = nil,
        -- Optional: returns true while transfers must wait (a gesture runs).
        hold = nil,
        -- True when the hub said in its welcome that it keeps pictures. An
        -- older hub never gets a files request.
        supported = false,
    }, FileSync)
end

local function valid(note_id, file_id)
    local Ink = require("kobodraw.ink")
    return Ink.valid_file_id(note_id) and Ink.valid_file_id(file_id)
end

function FileSync:_push(kind, note_id, file_id)
    if not valid(note_id, file_id) then
        return
    end
    local k = kind .. ":" .. key(note_id, file_id)
    if self.queued[k] or self.refused[k] then
        return
    end
    self.queued[k] = true
    self.queue[#self.queue + 1] = { kind = kind, note = note_id, file = file_id }
end

-- Queues sending the bytes of a picture the hub lacks, when the tablet
-- holds them.
function FileSync:upload(note_id, file_id)
    local store = self.sync.store
    if store and valid(note_id, file_id) and store:has_file(note_id, file_id) then
        self:_push("put", note_id, file_id)
    end
end

-- Queues fetching the bytes of a picture the tablet lacks.
function FileSync:download(note_id, file_id)
    local store = self.sync.store
    if store and valid(note_id, file_id) and not store:has_file(note_id, file_id) then
        self:_push("get", note_id, file_id)
    end
end

-- Queues fetching every picture in `file_ids` of a note that the tablet
-- lacks.
function FileSync:want(note_id, file_ids)
    for _, file_id in ipairs(file_ids or {}) do
        self:download(note_id, file_id)
    end
end

-- The file ids of the pictures in an Excalidraw document table.
function FileSync.document_files(doc)
    local out, seen = {}, {}
    local elements = type(doc) == "table" and doc.elements
    if type(elements) ~= "table" then
        return out
    end
    for _, el in ipairs(elements) do
        if type(el) == "table" and el.type == "image" and el.isDeleted ~= true
                and type(el.fileId) == "string" and not seen[el.fileId] then
            seen[el.fileId] = true
            out[#out + 1] = el.fileId
        end
    end
    return out
end

-- A welcome came: forget refusals and queue what the hub said it lacks.
-- `supported` is the welcome's files flag. What the tablet lacks is asked
-- for when the notes are compared (SyncClient:_compare).
function FileSync:on_welcome(need, supported)
    self.supported = supported == true
    self.refused = {}
    self.failures = 0
    self.next_try = -math.huge
    self:_close()
    if type(need) == "table" then
        for _, ref in ipairs(need) do
            if type(ref) == "table" then
                self:upload(ref.note, ref.file)
            end
        end
    end
end

-- Handles a need_file or file line from the stroke connection.
function FileSync:on_line(msg)
    if msg.t == "need_file" then
        self:upload(msg.note, msg.file)
    elseif msg.t == "file" then
        local store = self.sync.store
        local live = self.sync.live_note(msg.note)
        if live or (store and type(msg.note) == "string" and store:exists(msg.note)) then
            self:download(msg.note, msg.file)
        end
    end
end

function FileSync:pending()
    return #self.queue
end

-- Drops all queued work, for when the connection goes.
function FileSync:reset()
    self.queue, self.queued = {}, {}
    self:_close()
end

function FileSync:_close()
    if self.link then
        self.link:close()
        self.link, self.mac = nil, nil
    end
end

function FileSync:_pop()
    local item = table.remove(self.queue, 1)
    if item then
        self.queued[item.kind .. ":" .. key(item.note, item.file)] = nil
    end
    return item
end

function FileSync:_refuse(item, why)
    self.sync.log("sync: picture", item.kind, item.file, "of", item.note, "refused:", tostring(why))
    self.refused[item.kind .. ":" .. key(item.note, item.file)] = true
end

-- Seconds a blocking step may take: no more than a round has left.
function FileSync:_step_timeout()
    local round = self.sync.round
    return round and math.max(0.01, math.min(FileSync.STEP_TIMEOUT, round.stop - self.sync.now()))
        or FileSync.STEP_TIMEOUT
end

-- Puts the item back first and waits before trying again.
function FileSync:_retry_later(item, why, now)
    self.sync.log("sync: picture", item.kind, item.file, "of", item.note, "failed:", tostring(why))
    self:_close()
    table.insert(self.queue, 1, item)
    self.queued[item.kind .. ":" .. key(item.note, item.file)] = true
    self.failures = self.failures + 1
    local wait = FileSync.BACKOFF[math.min(self.failures, #FileSync.BACKOFF)]
    self.next_try = now + wait
    local round = self.sync.round
    if round then
        self.sync:_end_round(self.sync.now() >= round.stop and "time" or "lost", why)
    end
end

-- Opens the files connection. Returns true, or false and a failure
-- { kind, error }.
function FileSync:_open()
    if self.link then
        return true
    end
    local sync = self.sync
    if not sync.ip then
        return false, { kind = "connect", error = "no address" }
    end
    local link, failure = Tls.open(sync.net, sync.ip, sync.port, sync.macs, self:_step_timeout())
    if not link then
        if failure.kind == "pin" then
            sync:_block(sync.unknown_certificate(sync.macs, sync.host))
        end
        return false, failure
    end
    self.link, self.mac = link, link.match
    sync.macs:mark_seen(self.mac.fingerprint, sync.host)
    return true
end

-- Reads one reply line on the files connection.
local function read_reply(link)
    local line, err = link:receive("*l")
    if not line then
        return nil, { kind = "lost", error = tostring(err) }
    end
    local msg = codec.decode(line)
    if type(msg) ~= "table" then
        return nil, { kind = "bad_reply", error = line:sub(1, 200) }
    end
    return msg
end

-- Sends all of data, piece by piece.
local function send_all(link, data)
    local i = 1
    while i <= #data do
        local sent, err, partial = link:send(data, i)
        if sent then
            return true
        end
        if not partial or partial < i then
            return nil, err
        end
        i = partial + 1
    end
    return true
end

function FileSync:_get(item)
    local sync = self.sync
    local clock = { now = sync.now, deadline = math.min(sync.now() + FileSync.TOTAL_TIMEOUT,
        sync.round and sync.round.stop or math.huge) }
    local request = Protocol.get_file_line(item.note, item.file, self.mac.token)
    local image, failure = sync.read_image(self.link, request, clock)
    if not image then
        return nil, failure
    end
    local mime, err = sync.store:write_file(item.note, item.file, image.data)
    if not mime then
        return nil, { kind = "refused", error = err }
    end
    if self.on_file then
        self.on_file(item.note, item.file)
    end
    return true
end

-- Sends the bytes of the picture item.file of the note item.note on the
-- open files connection and waits for the answer. Returns true, or nil and
-- a failure { kind, error }.
function FileSync:_put(item)
    local link = self.link
    local data, mime = self.sync.store:read_file(item.note, item.file)
    if not data then
        return nil, { kind = "refused", error = "no bytes" }
    end
    if #data > FileSync.MAX_BYTES then
        return nil, { kind = "refused", error = "too large" }
    end
    local head = Protocol.put_file_line(item.note, item.file, mime, #data, self.mac.token)
    local ok, err = send_all(link, head .. data)
    if not ok then
        return nil, { kind = "lost", error = tostring(err) }
    end
    local reply, failure = read_reply(link)
    if not reply then
        return nil, failure
    end
    if reply.t == "denied" then
        return nil, { kind = "denied", error = tostring(reply.reason) }
    end
    if reply.t ~= "file_stored" then
        return nil, { kind = "bad_reply", error = "unexpected " .. tostring(reply.t) }
    end
    if reply.error ~= nil then
        return nil, { kind = "refused", error = tostring(reply.error) }
    end
    return true
end

-- Runs one queued transfer when it may: the stroke connection is ready,
-- the pen is away and nothing holds transfers off, and in a round the notes
-- are agreed on; when the screen waits for the round it goes at once. Blocks
-- while it runs.
-- Returns true when a transfer ran.
function FileSync:step(now)
    local sync = self.sync
    if #self.queue == 0 then
        self:_close()
        return false
    end
    if not self.supported then
        self.queue, self.queued = {}, {}
        return false
    end
    local round = sync.round
    -- In a round without on_over the screen waits.
    local wait = round and not round.agreed
        or not (round and not round.on_over) and (sync.busy() or self.hold and self.hold())
    if sync.state ~= "ready" or wait or now < self.next_try then
        return false
    end
    local item = self:_pop()
    local ok, failure = self:_open()
    if ok then
        self.link:settimeout(self:_step_timeout())
        local run = item.kind == "get" and self._get or self._put
        local pok
        pok, ok, failure = pcall(run, self, item)
        if not pok then
            failure = { kind = "lost", error = tostring(ok) }
            ok = nil
        end
    end
    if ok then
        self.failures = 0
        if round and item.kind == "put" then
            round.pictures = round.pictures + 1
        end
    elseif failure.kind == "missing" or failure.kind == "refused" or failure.kind == "bad_reply" then
        self:_refuse(item, failure.error)
        -- The hub may have closed the connection after refusing an upload.
        if failure.kind == "bad_reply" or item.kind == "put" then
            self:_close()
        end
    elseif failure.kind == "denied" then
        self:_close()
        sync:_on_denied(self.mac or sync.mac, failure.error)
    elseif sync.state == "blocked" then
        self:reset()
    else
        self:_retry_later(item, failure.error or failure.kind, now)
    end
    if #self.queue == 0 then
        self:_close()
    end
    return true
end

return FileSync
