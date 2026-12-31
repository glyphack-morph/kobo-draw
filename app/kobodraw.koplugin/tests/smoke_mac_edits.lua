--[[
Smoke test of edits made on the Mac reaching the tablet, pictures above
all: the real main.lua, sync.lua, file_sync.lua and canvas_widget.lua over
the stand-ins of tests/smoke_env.lua, with a fake hub behind fake sockets
and a fake LuaSec (tests/fakes.lua). Every connection the plugin opens is
a new fake connection, so the stroke connection and the files connection
are apart, as on the device. The hub answers hello with welcome, a note
snapshot with its merged copy when that holds more than the tablet's
(else an ack), and get_file with the picture's bytes; it applies the
change lines of the tablet as server/ does. A change made on the
Mac goes to the tablet as an update line, after a file line for a new
picture, the way applyMacEdit sends them.

Covers a picture the Mac adds to the open note (fetched on the files
connection and drawn, also when it comes while the pen is down, where it
waits for the pen to lift), and the Mac's changes to a note that is not
open (dropped while it is closed, then taken from the hub's merged copy
when it opens, with the new picture fetched and drawn). Also a rename of
the open note with the Rename button: the hub gets the new name at once
while connected, with the note at the next connection otherwise, and
nothing after a failed save. Then the two halves of the sync: while
connected only lines with changes travel and both sides hold the same
after each, and Sync notes now brings a change of the Mac's to a note the
tablet did not touch. Run on its own:

  luajit tests/smoke_mac_edits.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_mac_edits.lua")

local Fakes = require("fakes")
local codec = require("kobodraw.jsoncodec")
local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")

-- The fake hub.

local Hub = {
    -- Every fake connection the plugin opened, in order. role is
    -- "strokes" once it said hello, "files" once it asked for a picture.
    conns = {},
    -- The hub's copy of each note, a decoded document, by note id.
    docs = {},
    -- Picture bytes by file id.
    files = {},
    -- Every line the tablet sent: { conn, msg }.
    heard = {},
    -- Every line the hub wrote on a stroke connection: { conn, msg }.
    said = {},
    -- Every get_file request: { conn, note, file, token }.
    gets = {},
}

-- Writes a line as the hub does, "t" first (the tablet reads the kind of
-- a line from its start without decoding it), then `bytes`.
local function write(conn, msg, bytes)
    local rest = {}
    for k, v in pairs(msg) do
        if k ~= "t" then
            rest[k] = v
        end
    end
    local body = codec.encode(codec.object(rest)):sub(2)
    local line = '{"t":' .. codec.encode(msg.t) .. (body == "}" and "" or ",") .. body
    conn.inbox = conn.inbox .. line .. "\n" .. (bytes or "")
    if conn.role == "strokes" then
        Hub.said[#Hub.said + 1] = { conn = conn, msg = msg }
    end
end

local function by_id(list)
    local out = {}
    for _, el in ipairs(list or {}) do
        out[el.id] = el
    end
    return out
end

-- Folds the tablet's snapshot into the hub's copy the way the hub does:
-- of two copies of an element the later updated stays, elements only the
-- hub holds stay, the files maps join. Returns the merged document and
-- true when it holds something the snapshot did not.
local function merge(doc, snap)
    if not doc then
        return snap, false
    end
    local mine, theirs = by_id(doc.elements), by_id(snap.elements)
    local elements, diverged = {}, false
    for _, el in ipairs(snap.elements or {}) do
        local m = mine[el.id]
        if m and (m.updated or 0) > (el.updated or 0) then
            elements[#elements + 1] = m
            diverged = true
        else
            elements[#elements + 1] = el
        end
    end
    for _, el in ipairs(doc.elements or {}) do
        if not theirs[el.id] then
            elements[#elements + 1] = el
            diverged = true
        end
    end
    local files = {}
    for id, f in pairs(type(snap.files) == "table" and snap.files or {}) do
        files[id] = f
    end
    for id, f in pairs(type(doc.files) == "table" and doc.files or {}) do
        if not files[id] then
            files[id] = f
            diverged = true
        end
    end
    local merged = {}
    for k, v in pairs(snap) do
        merged[k] = v
    end
    merged.elements = codec.array(elements)
    merged.files = codec.object(files)
    return merged, diverged
end

-- The sum of the hub's copy of note `id` (Note:sum, which
-- tests/sum_vectors.json holds to the hub's).
function Hub.sum(id)
    return assert(Ink.note_from_table(codec.decode(codec.encode(Hub.docs[id])))):sum()
end

-- Applies a change line of the tablet to the hub's copy, as server/ does.
function Hub.change(msg)
    local doc = Hub.docs[msg.note]
    if not doc then
        return
    end
    local function find(id)
        for i, el in ipairs(doc.elements) do
            if el.id == id then
                return i, el
            end
        end
    end
    if msg.t == "touch" then
        doc.kobodraw.updated = math.max(doc.kobodraw.updated, msg.updated)
    elseif msg.t == "rename" then
        doc.appState.name = msg.name
    elseif msg.t == "begin" or msg.t == "add" or msg.t == "update" then
        local at = find(msg.el.id)
        if at then
            doc.elements[at] = msg.el
        else
            local below = msg.after and find(msg.after)
            table.insert(doc.elements, msg.after == "" and 1 or below and below + 1 or #doc.elements + 1, msg.el)
        end
    elseif msg.t == "pts" then
        local __, el = find(msg.id)
        for i, p in ipairs(msg.points) do
            el.points[#el.points + 1], el.pressures[#el.pressures + 1] = p, msg.pressures[i]
        end
    elseif msg.t == "end" then
        local __, el = find(msg.id)
        el.updated = msg.updated
    elseif msg.t == "delete" then
        for _, id in ipairs(msg.ids) do
            local at = find(id)
            if at then
                table.remove(doc.elements, at)
            end
        end
    end
end

function Hub.known()
    local out = {}
    for id, doc in pairs(Hub.docs) do
        out[#out + 1] = { id = id, updated = doc.kobodraw.updated, sum = Hub.sum(id) }
    end
    return codec.array(out)
end

function Hub.on_line(conn, msg)
    Hub.heard[#Hub.heard + 1] = { conn = conn, msg = msg }
    if msg.t == "hello" then
        T.eq(msg.token, Fakes.TOKEN, "hello carries the paired token")
        conn.role = "strokes"
        write(conn, { t = "welcome", proto = 3, known = Hub.known(), files = true, sums = true,
            need = codec.array({}) })
    elseif msg.t == "note" and type(msg.note) == "table" then
        local id = msg.note.kobodraw.id
        local merged, diverged = merge(Hub.docs[id], msg.note)
        Hub.docs[id] = merged
        if diverged then
            write(conn, { t = "note", note = merged })
        else
            write(conn, { t = "ack", note = id, updated = msg.note.kobodraw.updated })
        end
    elseif msg.note and conn.role == "strokes" then
        Hub.change(msg)
    elseif msg.t == "get_file" then
        conn.role = "files"
        Hub.gets[#Hub.gets + 1] = { conn = conn, note = msg.note, file = msg.file, token = msg.token }
        local data = Hub.files[msg.file]
        if data then
            local __, ___, w, h = require("kobodraw.image_files").check(data)
            write(conn, { t = "image", note = msg.note, file = msg.file, type = "image/png", size = #data, w = w, h = h },
                data)
        else
            write(conn, { t = "image", note = msg.note, file = msg.file, error = "no such file" })
        end
    end
end

-- Splits what the tablet sent on a connection into lines.
local function heard(conn, chunk)
    conn.buf = (conn.buf or "") .. chunk
    while true do
        local nl = conn.buf:find("\n", 1, true)
        if not nl then
            return
        end
        local line = conn.buf:sub(1, nl - 1)
        conn.buf = conn.buf:sub(nl + 1)
        local msg = codec.decode(line)
        if type(msg) == "table" then
            Hub.on_line(conn, msg)
        end
    end
end

-- The open stroke connection, or nil.
function Hub.strokes()
    for i = #Hub.conns, 1, -1 do
        local conn = Hub.conns[i]
        if conn.role == "strokes" and not conn.closed then
            return conn
        end
    end
    return nil
end

-- A change made on the Mac to note `id`: `el` replaces the hub's copy or
-- is added, and goes to the tablet as an update line. With `bytes` it is
-- a new picture: the hub stores them and sends a file line first.
function Hub.mac_update(id, el, bytes)
    local doc = assert(Hub.docs[id], "the hub holds the note")
    local conn = Hub.strokes()
    if bytes then
        Hub.files[el.fileId] = bytes
        doc.files = doc.files or {}
        doc.files[el.fileId] = { mimeType = "image/png", id = el.fileId, created = el.updated,
            lastRetrieved = el.updated }
        if conn then
            write(conn, { t = "file", note = id, file = el.fileId, type = "image/png" })
        end
    end
    local elements, replaced = {}, false
    for _, old in ipairs(doc.elements) do
        if old.id == el.id then
            elements[#elements + 1] = el
            replaced = true
        else
            elements[#elements + 1] = old
        end
    end
    if not replaced then
        elements[#elements + 1] = el
    end
    doc.elements = codec.array(elements)
    if conn then
        write(conn, { t = "update", note = id, el = el })
    end
end

-- The get_file requests for a file id since request number `from`.
function Hub.gets_for(file_id, from)
    local out = {}
    for i = from or 1, #Hub.gets do
        if Hub.gets[i].file == file_id then
            out[#out + 1] = Hub.gets[i]
        end
    end
    return out
end

-- The socket module every part of the plugin uses: each tcp() is a new
-- fake connection whose sent bytes reach the hub at once.
local socket = require("socket")
socket.tcp = function()
    local __, conn = Fakes.socket()
    local send = conn.send
    function conn:send(buf, i)
        local before = #self.sent
        local a, b, c = send(self, buf, i)
        heard(self, self.sent:sub(before + 1))
        return a, b, c
    end
    Hub.conns[#Hub.conns + 1] = conn
    return conn
end
socket.select = function(__, w) return {}, { w[1], [w[1]] = true } end

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")

local plugin = KoboDraw:new{}
local shared = plugin.shared
local store = shared.store
shared.net.ssl = Fakes.ssl()
shared.macs:add(Fakes.pairing())
shared.settings:set("hub_host", Fakes.HOST)
Env.NetworkMgr.wifi = true

local function canvas()
    return Canvas.current()
end

-- Main loop passes: the sync client's hook, as UIManager runs it, then
-- the clock moves on.
local function pump(n)
    for _ = 1, n or 1 do
        for z in pairs(Env.UIManager.zmq) do
            z:waitEvent()
        end
        Env.advance(0.05)
    end
end

-- Runs passes until `cond` holds, at most `max`.
local function pump_until(cond, label, max)
    for _ = 1, max or 200 do
        if cond() then
            break
        end
        pump(1)
    end
    T.truthy(cond(), label)
end

-- The hub's copy of a note holds an element.
local function hub_has(note_id, el_id)
    local doc = Hub.docs[note_id]
    return doc ~= nil and by_id(doc.elements)[el_id] ~= nil
end

-- Connects the open note and waits until the hub holds its snapshot.
local function connect(c)
    pump_until(function() return shared.sync.state == "ready" and Hub.docs[c.note.id] ~= nil end,
        "connected and the hub holds the note")
end

-- An image element as the hub sends it (excalidraw/marshal.go): every
-- field Excalidraw writes, nulls included.
local function picture(id, file_id, x, y, w, h, updated)
    return {
        id = id, type = "image", x = x, y = y, width = w, height = h, angle = 0,
        strokeColor = "transparent", backgroundColor = "transparent", fillStyle = "solid",
        strokeWidth = 2, strokeStyle = "solid", roughness = 1, opacity = 100,
        groupIds = codec.array({}), frameId = codec.null, index = "a5", roundness = codec.null,
        seed = 1234, version = 2, versionNonce = 5678, isDeleted = false, boundElements = codec.null,
        updated = updated, link = codec.null, locked = false, customData = codec.null,
        status = "saved", fileId = file_id, scale = { 1, 1 }, crop = codec.null,
    }
end

-- A picture element of `w` by `h` screen pixels at screen point sx, sy of
-- the open canvas.
local function picture_at(c, id, file_id, sx, sy, w, h)
    local x, y = c.view:to_canvas(sx, sy)
    return picture(id, file_id, x, y, w / c.view.scale, h / c.view.scale, c.note.clock() + 1000)
end

-- True when the screen shows the picture (the decoder stand-in's grey)
-- over all of its rect but for a margin of a pixel for rounding.
local function shows_picture(c, el)
    local x, y, w, h = Env.screen_rect(c.view, el)
    T.truthy(x >= 0 and y >= 0 and x + w <= c.sw and y + h <= c.sh, "the picture lies on the screen")
    local inner = (w - 2) * (h - 2)
    return Env.picture_pixels(Env.Screen.bb, x + 1, y + 1, w - 2, h - 2) == inner
end

local PIC1 = string.rep("c1", 20)
local PIC2 = string.rep("c2", 20)
local PIC3 = string.rep("c3", 20)

T.case("a picture the Mac adds to the open note is fetched on the files connection and drawn", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    Env.stroke({ 100, 100, 150, 130, 200, 100 })
    connect(c)
    local strokes = Hub.strokes()
    T.truthy(strokes, "a stroke connection")
    local el = picture_at(c, "macPicture1", PIC1, 150, 300, 300, 200)
    local png = Fakes.png(300, 200)
    Hub.mac_update(c.note.id, el, png)
    pump_until(function() return c.note.by_id[el.id] ~= nil and store:has_file(c.note.id, PIC1) end,
        "the picture is in the note and its bytes are stored")
    pump(5)
    local gets = Hub.gets_for(PIC1)
    T.eq(#gets, 1, "one get_file")
    T.eq(gets[1].note, c.note.id)
    T.eq(gets[1].token, Fakes.TOKEN, "with the paired token")
    T.truthy(gets[1].conn ~= strokes, "on a connection of its own")
    T.eq(store:read_file(c.note.id, PIC1), png, "the bytes the hub holds")
    local got = c.note.by_id[el.id]
    T.eq(got.type, "image")
    T.eq(got.fileId, PIC1)
    T.truthy(c.note.files[PIC1], "the note lists the picture's file")
    T.truthy(shows_picture(c, got), "the picture is drawn")
    Env.shows_full_render(c, "after the picture arrived")
    -- Saved with the note.
    Env.advance(3)
    local saved = assert(store:load(c.note.id))
    T.truthy(saved.by_id[el.id], "the saved note holds the picture")
    T.truthy(saved.files[PIC1], "and its file")
    Env.check_errors()
end)

T.case("a picture the Mac adds while the pen is down waits for the pen to lift, then is fetched and drawn", function()
    local c = canvas()
    local from = #Hub.gets + 1
    local el = picture_at(c, "macPicture2", PIC2, 120, 560, 240, 160)
    Env.pen_down(470, 150, 1000)
    Hub.mac_update(c.note.id, el, Fakes.png(240, 160))
    for i = 1, 20 do
        Env.pen_move(470 + i * 2, 150 + i, 1000)
        pump(1)
    end
    T.truthy(c:pen_near(), "the pen is still down")
    T.falsy(c.note.by_id[el.id], "the change waits while the pen is down")
    T.eq(#Hub.gets_for(PIC2, from), 0, "no download while the pen is down")
    Env.pen_up(510, 170)
    T.eq(#Hub.gets_for(PIC2, from), 0, "none just after the lift either")
    pump_until(function() return c.note.by_id[el.id] ~= nil and store:has_file(c.note.id, PIC2) end,
        "the picture comes once the pen is away")
    pump(5)
    T.eq(#Hub.gets_for(PIC2, from), 1, "one get_file")
    T.truthy(shows_picture(c, c.note.by_id[el.id]), "the picture is drawn")
    T.truthy(shows_picture(c, c.note.by_id.macPicture1), "the first one still is")
    Env.shows_full_render(c, "after the lift")
    Env.UIManager:close(c)
    Env.tick()
    Env.check_errors()
end)

T.case("a closed note takes the Mac's changes into its file while another note is open", function()
    -- Note A, with ink, closed before any connection.
    plugin:new_note()
    Env.tick()
    local a = canvas()
    local a_id = a.note.id
    Env.stroke({ 100, 120, 160, 150, 220, 120 })
    local ink = a.note.elements[#a.note.elements]
    T.eq(ink.type, "freedraw")
    local pic = picture_at(a, "macPicture3", PIC3, 160, 380, 280, 180)
    Env.UIManager:close(a)
    Env.tick()
    -- Note B open and connected: the hub gets A as well.
    plugin:new_note()
    Env.tick()
    local b = canvas()
    T.truthy(b.note.id ~= a_id)
    connect(b)
    pump_until(function() return hub_has(a_id, ink.id) end, "the hub holds A with its ink")
    -- The Mac moves the ink of A and adds a picture to A.
    local moved = {}
    for k, v in pairs(by_id(Hub.docs[a_id].elements)[ink.id]) do
        moved[k] = v
    end
    moved.x = moved.x + 40
    moved.version = (moved.version or 1) + 1
    moved.updated = ink.updated + 5000
    local said, gets_before = #Hub.said, #Hub.gets + 1
    Hub.mac_update(a_id, moved)
    Hub.mac_update(a_id, pic, Fakes.png(280, 180))
    T.eq(#Hub.said, said + 3, "file and update lines went out")
    pump(20)
    -- Taken while A is closed: its file holds both, once the pen is away,
    -- with the tablet's own ink; the picture's bytes are fetched for it.
    pump_until(function() return store:has_file(a_id, PIC3) end, "the picture's bytes are stored for A")
    local closed = assert(store:load(a_id))
    T.truthy(closed.by_id[pic.id], "the closed note took the picture")
    T.near(closed.by_id[ink.id].x, ink.x + 40, 1e-9, "and the move")
    T.falsy(b.note.by_id[pic.id], "the open one did not")
    local gets = Hub.gets_for(PIC3, gets_before)
    T.truthy(#gets >= 1 and gets[#gets].note == a_id, "fetched for A")
    Env.UIManager:close(b)
    Env.tick()
    -- A opens with them; its snapshot goes to the hub, nothing is lost.
    plugin:open_note(a_id)
    Env.tick()
    local c = canvas()
    T.eq(c.note.id, a_id)
    pump(5)
    T.near(c.note.by_id[ink.id].x, ink.x + 40, 1e-9, "the Mac's move is in")
    T.eq(c.note.by_id[pic.id].fileId, PIC3)
    T.truthy(shows_picture(c, c.note.by_id[pic.id]), "the picture is drawn")
    pump_until(function() return hub_has(a_id, ink.id) end, "the hub still holds A's ink")
    Env.advance(3)
    local saved = assert(store:load(a_id))
    T.truthy(saved.by_id[pic.id], "the saved note holds the picture")
    T.truthy(saved.by_id[ink.id], "and the tablet's ink")
    Env.UIManager:close(c)
    Env.tick()
    Env.check_errors()
end)

T.case("a line of a page copied on the Mac shows as the owner's text and keeps what it carries", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    Env.stroke({ 100, 100, 150, 130, 200, 100 })
    connect(c)
    -- As the hub sends it: the mark names the line it was copied from.
    local x, y = c.view:to_canvas(120, 400)
    local el = Excalidraw.text("macLineCopy", "#1e1e1e", x, y, "a line of the page", 30, 1, c.note.clock() + 1000)
    el.locked = true
    el.customData = codec.object({ kobodraw = true, kobodraw_made = "page_3_line_7" })
    local before = Env.full_render(c)
    Hub.mac_update(c.note.id, el)
    pump_until(function() return c.note.by_id[el.id] ~= nil end, "the text is in the note")
    pump(5)
    local sx, sy, w, h = Env.screen_rect(c.view, el)
    T.truthy(Env.differing(before, c.canvas_bb, sx, sy, w, h) > 100, "it is drawn")
    before:free()
    Env.shows_full_render(c, "after the text arrived")
    -- Saved by the tablet with ink of its own beside it, and read again.
    Env.stroke({ 100, 600, 150, 630, 200, 600 })
    Env.advance(3)
    T.truthy(c.autosaver:flush(), "saved")
    local saved = assert(store:load(c.note.id)).by_id[el.id]
    T.eq(saved.text, "a line of the page")
    T.eq(saved.customData.kobodraw, true)
    T.eq(saved.customData.kobodraw_made, "page_3_line_7", "the mark is kept")
    Env.UIManager:close(c)
    Env.tick()
    Env.check_errors()
end)

T.case("elements of the Mac the tablet cannot read stay in the open note's file, unseen, until the Mac deletes them",
    function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    Env.stroke({ 100, 100, 150, 130, 200, 100 })
    Env.stroke({ 100, 300, 150, 330, 200, 300 })
    local ink, kept = c.note.elements[1], c.note.elements[2]
    connect(c)
    local t = c.note.clock() + 1000
    -- A kind of element the tablet does not know, and a newer copy of
    -- the first stroke it cannot read.
    local sticker = { id = "macSticker", type = "sticker", x = "left", y = 10, updated = t, version = 1 }
    local spoilt = {}
    for k, v in pairs(by_id(Hub.docs[c.note.id].elements)[ink.id]) do
        spoilt[k] = v
    end
    spoilt.points = codec.array({})
    spoilt.version = (spoilt.version or 1) + 1
    spoilt.updated = t + 1
    Hub.mac_update(c.note.id, sticker)
    Hub.mac_update(c.note.id, spoilt)
    pump_until(function() return c.note.unread_by_id.macSticker ~= nil and c.note.unread_by_id[ink.id] ~= nil end,
        "both are kept apart")
    T.falsy(c.note.by_id[ink.id], "the stroke the tablet cannot read any more is gone from the canvas")
    T.truthy(c.note.by_id[kept.id])
    Env.shows_full_render(c, "after the unreadable copy came")
    Env.advance(3)
    T.falsy(c.autosaver.dirty, "saved")
    T.truthy(c.autosaver:flush(), "and into the note file")
    local doc = codec.decode(store:read_raw(c.note.id))
    local ids = {}
    for _, el in ipairs(doc.elements) do
        T.falsy(ids[el.id], "one element per id in the file")
        ids[el.id] = el
    end
    T.eq(ids.macSticker.x, "left", "the unknown element is in the file unchanged")
    T.eq(#ids[ink.id].points, 0, "the newer copy of the stroke is")
    T.truthy(ids[kept.id], "and the other stroke")
    -- The Mac deletes both.
    local gone = { t = "delete", note = c.note.id, ids = codec.array({ "macSticker", ink.id }), at = t + 2 }
    Hub.change(gone)
    write(Hub.strokes(), gone)
    pump_until(function() return c.note.unread_by_id.macSticker == nil and c.note.unread_by_id[ink.id] == nil end,
        "the deletes reach them")
    Env.advance(3)
    T.falsy(c.autosaver.dirty, "saved")
    local saved = assert(store:load(c.note.id))
    T.falsy(saved.unread_by_id.macSticker)
    T.falsy(saved.unread_by_id[ink.id])
    T.truthy(saved.deleted.macSticker, "the delete is remembered")
    T.truthy(saved.by_id[kept.id])
    Env.UIManager:close(c)
    Env.tick()
    Env.check_errors()
end)

T.case("Send to Mac never sends a note whose file broke after the notes list checked it", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local id = c.note.id
    Env.stroke({ 100, 100, 150, 130, 200, 100 })
    Env.UIManager:close(c)
    Env.tick()
    local name = assert(store:load(id)).name
    local broken = '{"type":"excalidraw","kobodraw":{"id":"' .. id .. '"},"elements":[{"id":"x"'
    -- The file is cut short once the list's check passed, right before
    -- the notes go.
    local SyncClient = require("kobodraw.sync")
    local sync = SyncClient.sync
    SyncClient.sync = function(self, o)
        local f = assert(io.open(store:path(id), "wb"))
        f:write(broken)
        f:close()
        return sync(self, o)
    end
    local heard_from = #Hub.heard + 1
    plugin:show_browser()
    Env.tick()
    Env.hold_item(name)
    Env.press_top("Send to Mac")
    pump(5)
    SyncClient.sync = sync
    local sent_hello = false
    for i = heard_from, #Hub.heard do
        local m = Hub.heard[i].msg
        sent_hello = sent_hello or m.t == "hello"
        T.falsy(m.t == "note" and type(m.note) == "table" and m.note.kobodraw.id == id, "the broken note did not go")
    end
    T.truthy(sent_hello, "the round went to the Mac")
    local text = Env.top() and Env.top().text or ""
    T.truthy(text:find("cannot be read any more", 1, true), text)
    while Env.top() do
        Env.UIManager:close(Env.top())
    end
    Env.tick()
    local f = assert(io.open(store:path(id), "rb"))
    T.eq(f:read("*a"), broken, "the file is left as it is")
    f:close()
    store:delete(id)
    Env.check_errors()
end)

-- Renames the open note with the Rename button of the side bar, typing
-- `name`.
local function rename(c, name)
    if not c.state.side_open then
        c:on_button("side")
    end
    c:on_button("rename_note")
    T.eq(Env.top().kind, "input", "the rename dialog is on top")
    Env.top().typed = name
    Env.press_top("Rename")
end

-- The names of note `id` in the rename lines the tablet sent since line
-- number `from`; a whole note counts as "whole".
local function sent_names(id, from)
    local out = {}
    for i = from, #Hub.heard do
        local m = Hub.heard[i].msg
        if m.t == "note" and type(m.note) == "table" and m.note.kobodraw.id == id then
            out[#out + 1] = "whole"
        elseif m.t == "rename" and m.note == id then
            out[#out + 1] = m.name
        end
    end
    return out
end

T.case("a rename of the open note goes to the hub at once, or with the note at the next connection", function()
    -- Renamed before the tablet connected: the note goes with its new name.
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local id = c.note.id
    Env.stroke({ 100, 100, 150, 130, 200, 100 })
    rename(c, "Before connecting")
    connect(c)
    T.eq(Hub.docs[id].appState.name, "Before connecting")
    -- Renamed while connected: a rename line goes at once.
    local from = #Hub.heard + 1
    rename(c, "While connected")
    pump(5)
    T.same(sent_names(id, from), { "While connected" })
    T.eq(Hub.docs[id].appState.name, "While connected")
    -- A failed save sends nothing.
    from = #Hub.heard + 1
    store.save = function() return nil, "No space left on device" end
    local ok, err = pcall(rename, c, "Not saved")
    store.save = nil
    assert(ok, err)
    Env.UIManager:close(Env.top())
    Env.tick()
    pump(5)
    T.same(sent_names(id, from), {})
    T.eq(Hub.docs[id].appState.name, "While connected")
    Env.UIManager:close(c)
    Env.tick()
    Env.check_errors()
end)

-- The kinds of the lines about note `id` the tablet sent since line number
-- `from`, but for touch, active and view, and those lines.
local function sent_lines(id, from)
    local kinds, lines = {}, {}
    for i = from, #Hub.heard do
        local m = Hub.heard[i].msg
        local note = type(m.note) == "table" and m.note.kobodraw.id or m.note
        if note == id and m.t ~= "touch" and m.t ~= "active" and m.t ~= "view" then
            kinds[#kinds + 1], lines[#lines + 1] = m.t, m
        end
    end
    return table.concat(kinds, ","), lines
end

T.case("connected, only changes travel, and an undone delete goes back under the ink on the Mac too", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local X = require("kobodraw.excalidraw")
    local note = c.note
    local id = note.id
    local x, y = c.view:to_canvas(100, 100)
    local box = X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, x, y, x + 100, y + 60, note:next_seed(),
        note.clock())
    box.backgroundColor = "#1e1e1e"
    c:sync_effects({ note:apply(Ink.change({}, { box })) })
    c:after_change()
    connect(c)
    pump(5)
    T.eq(Hub.sum(id), note:sum(), "agreed")
    local from = #Hub.heard + 1
    local function same(label)
        pump(5)
        T.eq(Hub.sum(id), note:sum(), label)
        T.eq(Hub.docs[id].kobodraw.updated, note.updated, label .. ": the note's time")
    end
    Env.stroke({ 110, 110, 150, 130, 190, 110 })
    same("after a stroke")
    local ink = note.elements[#note.elements]
    T.eq(ink.type, "freedraw")
    T.eq(codec.encode(by_id(Hub.docs[id].elements)[ink.id].points), codec.encode(ink.points), "point for point")
    c:sync_effects({ note:apply(Ink.change({ box }, {})) })
    c:after_change()
    same("after the delete")
    c:undo()
    same("after the undo")
    T.eq(note.elements[1].id, box.id)
    T.eq(Hub.docs[id].elements[1].id, box.id, "under the ink on the Mac")
    c:redo()
    same("after the redo")
    c:undo()
    -- Longer than the once a minute whole copy of before took.
    for _ = 1, 65 do
        Env.advance(1)
        pump(1)
    end
    same("a minute later")
    local kinds, lines = sent_lines(id, from)
    kinds = kinds:gsub("pts,", "")
    T.eq(kinds, "begin,end,delete,add,delete,add")
    T.eq(lines[#lines].after, "")
    T.truthy(lines[#lines - 1].at < lines[#lines].el.updated, "back after it was deleted")
    -- Closed and opened again: the hub holds it already.
    Env.UIManager:close(c)
    Env.tick()
    from = #Hub.heard + 1
    plugin:open_note(id)
    Env.tick()
    pump_until(function() return shared.sync.state == "ready" end, "connected again")
    pump(10)
    T.eq(sent_lines(id, from), "", "nothing to agree on")
    Env.UIManager:close(canvas())
    Env.tick()
    Env.check_errors()
end)

T.case("Sync notes now brings a change of the Mac's to a note the tablet did not touch", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local id = c.note.id
    Env.stroke({ 100, 100, 150, 130, 200, 100 })
    local ink = c.note.elements[1]
    connect(c)
    pump(5)
    Env.UIManager:close(c)
    Env.tick()
    pump(5)
    T.eq(shared.sync.state, "off", "compared once more, then closed")
    T.eq(Hub.sum(id), assert(store:load(id)):sum(), "both the same")
    -- The Mac moves the ink; the note's own time stays.
    local moved = {}
    for k, v in pairs(by_id(Hub.docs[id].elements)[ink.id]) do
        moved[k] = v
    end
    moved.x, moved.updated = moved.x + 40, ink.updated + 5000
    Hub.mac_update(id, moved)
    local function sync_now()
        plugin:sync_notes()
        for _ = 1, 20 do
            Env.tick()
            pump(1)
        end
        local text = Env.top() and Env.top().text or ""
        while Env.top() do
            Env.UIManager:close(Env.top())
        end
        Env.tick()
        return text
    end
    local from = #Hub.heard + 1
    local text = sync_now()
    T.eq(sent_lines(id, from), "note")
    T.truthy(text:find("came back with changes", 1, true), text)
    T.near(assert(store:load(id)).by_id[ink.id].x, ink.x + 40, 1e-9, "the Mac's move is on the tablet")
    from = #Hub.heard + 1
    text = sync_now()
    T.eq(sent_lines(id, from), "")
    T.truthy(text:find("hold the same notes", 1, true), text)
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
