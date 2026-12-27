-- Recently deleted (deleted_notes.lua) on real folders, and how the
-- deletions a Mac made reach it over both connections of sync.lua.

local T = require("helper")
local Fakes = require("fakes")
local DeletedNotes = require("kobodraw.deleted_notes")
local Ink = require("kobodraw.ink")
local Store = require("kobodraw.store")
local SyncClient = require("kobodraw.sync")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local MAC, OTHER = Fakes.FINGERPRINT, Fakes.OTHER_FINGERPRINT
local DAY = 24 * 3600 * 1000
-- 2026-12-22 in milliseconds, and the updated time of a note then.
local NOW = 1798000000000
local U = NOW / 1000 - 1000
local PIC = string.rep("ab", 20)
local BOOK = { title = "Mechanics", authors = {}, file = "/b/m.pdf", id = "md5-m" }

local function list_dir(dir)
    local out = {}
    local p = io.popen('ls -A "' .. dir .. '" 2>/dev/null')
    for name in p:lines() do out[#out + 1] = name end
    p:close()
    return out
end

local function make_dir(dir)
    os.execute('mkdir -p "' .. dir .. '"')
end

local function write(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

local function read(path)
    local f = io.open(path, "rb")
    local data = f and f:read("*a")
    if f then f:close() end
    return data
end

-- A notes folder of its own with a store as main.lua makes it. w.now is the
-- tablet's clock, w.open the ids held in memory, w.last the last note.
-- w.restart() is KOReader starting again on the same folder.
local dirs = {}
local function world()
    local dir = os.tmpname()
    os.remove(dir)
    dirs[#dirs + 1] = dir .. "-kobodraw-deleted"
    local w = { now = NOW, open = {}, gone = {} }
    function w.restart()
        w.store = Store.new{ dir = dir .. "-kobodraw-deleted", list_dir = list_dir, make_dir = make_dir,
            clock = function() return w.now end }
        w.deleted = DeletedNotes.attach(w.store, {
            settings = { get = function() return w.last end, set = function(_, _, v) w.last = v end },
            holds = function(id) return w.open[id] end,
            on_gone = function(s) w.gone[#w.gone + 1] = s.id end,
        })
        w.trash = w.deleted.trash
    end
    w.restart()
    return w
end

-- Saves a note with one box (none when `extra.empty`), and a picture.
local function add(store, id, updated, extra)
    extra = extra or {}
    local note = Ink.new_note{ id = id, name = extra.name or id, created = 1, updated = updated, book = extra.book,
        page = extra.page and { n = extra.page, w = 600, h = 800 }, clock = store.clock }
    if not extra.empty then
        note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1) }))
    end
    assert(store:save(note))
    assert(store:write_file(id, PIC, Fakes.png(3, 2, id)))
end

-- The ids of the notes in `store`, sorted, as one string.
local function ids(store)
    local out = {}
    for _, list in ipairs({ store:list() }) do
        for _, s in ipairs(list) do out[#out + 1] = s.id end
    end
    table.sort(out)
    return table.concat(out, " ")
end

local function names(w)
    local out = {}
    for i, l in ipairs(w.deleted:lines()) do out[i] = l.name .. ":" .. #l.ids .. ":" .. l.days end
    return table.concat(out, " ")
end

T.case("a deleted note lies in Recently deleted with its pictures; the notes list is not confused by it", function()
    local w = world()
    add(w.store, "a", U)
    add(w.store, "b", U)
    write(w.store:old_page_picture("a"), "old picture")
    w.last = "a"
    T.eq(w.deleted:put({ "a", "not-there", "a" }), 3, "a note already gone counts as deleted")
    T.eq(ids(w.store), "b")
    T.eq(ids(w.trash), "a")
    T.eq(w.last, nil, "no longer the last note")
    T.same(w.gone, { "a" })
    T.truthy(w.trash:has_file("a", PIC), "its picture went along")
    T.eq(read(w.trash:old_page_picture("a")), "old picture")
    T.eq(#list_dir(w.store:files_dir("a")), 0, "nothing of it stays")
    w.restart()
    T.eq(ids(w.store) .. " / " .. ids(w.trash), "b / a", "after a restart too")
    T.eq(names(w), "a:1:30")
end)

T.case("Restore brings a note back newer, with a restored time after the Mac's", function()
    local w = world()
    add(w.store, "mac", U)
    add(w.store, "own", U)
    add(w.store, "ahead", NOW / 1000 + 50)
    -- The Mac's clock is a minute ahead of the tablet's.
    w.deleted:take({ { id = "mac", updated = U, at = NOW + 60000 } }, MAC)
    w.deleted:put({ "own", "ahead" })
    w.now = NOW + 5000
    T.truthy(w.deleted:restore({ "mac", "own", "ahead" }))
    T.eq(ids(w.trash), "")
    w.restart()
    local note = w.store:load("mac")
    T.eq(note.restored, NOW + 60001)
    T.eq(note.updated, NOW / 1000 + 5)
    T.eq(#note.elements, 1)
    T.truthy(w.store:has_file("mac", PIC), "with its picture")
    T.eq(note:to_table().kobodraw.restored, NOW + 60001, "sent with the note")
    T.eq(w.store:load("own").restored, NOW + 5000)
    T.eq(w.store:load("ahead").updated, NOW / 1000 + 51, "always newer than it was")
    T.eq(next(w.deleted.records), nil)
    -- A sync that merges the Mac's copy keeps the field.
    local doc = note:to_table()
    doc.kobodraw.restored = nil
    note:merge_document(doc)
    T.eq(note.restored, NOW + 60001)
end)

T.case("only what the Mac has seen goes: newer, open, unreadable and unknown notes stay", function()
    local w = world()
    for _, id in ipairs({ "same", "older", "newer", "open", "live", "broken" }) do
        add(w.store, id, id == "newer" and U + 1 or id == "older" and U - 5 or U)
    end
    w.store:list()
    write(w.store:path("broken"), "{ cut")
    w.open.open = true
    local entries = { { id = "../x", updated = U }, { id = "gone", updated = U, at = 1 }, { id = "older" }, "?", {} }
    T.eq(#w.deleted:take(entries, MAC), 0, "nothing to take, or no time to compare")
    for _, id in ipairs({ "same", "older", "newer", "open", "live", "broken" }) do
        entries[#entries + 1] = { id = id, updated = U, at = NOW }
    end
    local went = w.deleted:take(entries, MAC, function(id) return id == "live" end)
    T.eq(#went, 2)
    T.eq(ids(w.trash), "older same")
    T.eq(ids(w.store), "broken live newer open")
    T.eq(#w.deleted:take(nil, MAC) + #w.deleted:take({}, MAC), 0)
end)

T.case("the Mac that deleted a note can take it back, no other and no deletion made here", function()
    local w = world()
    add(w.store, "mac", U)
    add(w.store, "own", U)
    add(w.store, "still", U)
    local known = { { id = "mac", updated = U }, { id = "own", updated = U }, { id = "still", updated = U } }
    local still = { { id = "still", updated = U, at = NOW } }
    w.deleted:on_welcome({ known = known, deleted = { { id = "mac", updated = U, at = NOW }, still[1] } }, MAC)
    w.deleted:put({ "own" })
    local before = read(w.trash:path("mac"))
    w.restart()
    w.deleted:on_welcome({ known = known }, OTHER)
    T.eq(ids(w.store), "", "another Mac has them, which says nothing")
    w.deleted:on_welcome({ known = { { id = "x", updated = 1 } } }, MAC)
    T.eq(ids(w.store), "", "that Mac no longer knows them")
    T.eq(#w.deleted:on_welcome({ known = known, deleted = still }, MAC), 0, "the one still deleted does not go twice")
    T.eq(ids(w.store), "mac")
    T.eq(read(w.store:path("mac")), before, "back exactly as it was")
    T.eq(ids(w.trash), "own still")
    -- Restored and deleted here later, it is the owner's deletion.
    w.deleted:put({ "mac" })
    w.deleted:on_welcome({ known = known, deleted = still }, MAC)
    T.eq(ids(w.store), "")
end)

T.case("notes go for good after 30 days, and a wrong clock ends no note early", function()
    local w = world()
    for _, id in ipairs({ "old", "future", "past", "unknown", "mac" }) do
        add(w.store, id, U)
    end
    w.deleted:put({ "old" })
    w.now = NOW + 90 * DAY
    w.deleted:put({ "future" })
    w.now = 1325376000000 -- 2012
    w.deleted:put({ "past" })
    w.deleted:take({ { id = "mac", updated = U, at = NOW } }, MAC)
    -- Copied there by hand.
    os.rename(w.store:path("unknown"), w.trash:path("unknown"))
    w.deleted:purge()
    T.eq(names(w):gsub("%a+:1:", ""), "30 30 30 30 30", "while the clock is wrong nothing counts down")
    w.restart()
    w.now = NOW + 29 * DAY + 1
    w.deleted:purge()
    local days = {}
    for _, l in ipairs(w.deleted:lines()) do days[l.name] = l.days end
    T.same(days, { old = 1, future = 30, past = 30, unknown = 30, mac = 30 })
    w.restart()
    w.now = NOW + 30 * DAY
    w.deleted:purge()
    T.eq(ids(w.trash), "future mac past unknown")
    T.eq(#list_dir(w.trash:files_dir("old")), 0, "with its pictures")
    w.now = NOW + 59 * DAY + 1
    w.deleted:purge()
    T.eq(ids(w.trash), "")
    T.eq(read(w.deleted:_records_path()), "{}")
end)

T.case("a power cut between the renames: the note is whole again on the side its file is", function()
    local w = world()
    add(w.store, "went", U)
    add(w.store, "came", U)
    write(w.store:old_page_picture("went"), "p")
    w.deleted:put({ "came" })
    write(w.trash:old_page_picture("came"), "p")
    -- Only the first rename of each move happened; one picture of `went`
    -- was fetched again meanwhile.
    os.rename(w.store:path("went"), w.trash:path("went"))
    os.rename(w.trash:path("came"), w.store:path("came"))
    make_dir(w.trash:files_dir("went"))
    write(w.trash:files_dir("went") .. "/" .. string.rep("cd", 20) .. ".png", "there")
    w.restart()
    T.eq(ids(w.store) .. " / " .. ids(w.trash), "came / went")
    T.truthy(w.trash:has_file("went", PIC) and w.trash:has_file("went", string.rep("cd", 20)))
    T.eq(read(w.trash:old_page_picture("went")), "p")
    T.truthy(w.store:has_file("came", PIC))
    T.eq(read(w.store:old_page_picture("came")), "p")
    T.same(list_dir(w.store:files_dir("went")), {})
    T.same(list_dir(w.trash:files_dir("came")), {})
end)

T.case("a note is never written over by one of the same id", function()
    local w = world()
    add(w.store, "a", U)
    w.deleted:put({ "a" })
    add(w.store, "a", U + 1)
    local here, there = read(w.store:path("a")), read(w.trash:path("a"))
    local done, err = w.deleted:put({ "a" })
    T.eq(done, 0)
    T.eq(err, "note id taken")
    T.eq(#w.deleted:take({ { id = "a", updated = U + 1, at = NOW } }, MAC), 0)
    w.deleted:on_welcome({ known = { { id = "a", updated = U } } }, MAC)
    T.truthy(w.deleted:purge() == nil and w.deleted:restore({ "a" }) == false)
    w.restart()
    T.eq(read(w.store:path("a")), here)
    T.eq(#there > 0 and ids(w.trash), "a")
    -- No new note takes the id of a deleted one either.
    local note = w.store:create(NOW / 1000, function() return 1 end)
    w.deleted:put({ note.id })
    T.eq(w.store:create(NOW / 1000, function() return 1 end), nil)
end)

T.case("a note that does not load moves and comes back as it is, under the name it had", function()
    local w = world()
    add(w.store, "a", U, { name = "Plan" })
    w.store:list()
    write(w.store:path("a"), "{ cut")
    w.store:list()
    w.deleted:put({ "a" })
    w.restart()
    T.eq(names(w), "Plan:1:30")
    T.truthy(w.deleted:lines()[1].unreadable)
    T.truthy(w.deleted:restore({ "a" }))
    T.eq(read(w.store:path("a")), "{ cut")
    local _, broken = w.store:list()
    T.eq(broken[1].name, "Plan")
end)

T.case("a book is one line: its own note and its pages come back or go for good together", function()
    local w = world()
    add(w.store, "own", U, { book = BOOK, name = "Mechanics" })
    add(w.store, "p1", U, { book = BOOK, page = 1, name = "Mechanics p. 1" })
    add(w.store, "p2", U, { book = BOOK, page = 2, name = "Mechanics p. 2" })
    add(w.store, "p3", U, { book = BOOK, page = 3, name = "Mechanics p. 3", empty = true })
    add(w.store, "other", U, { book = { title = "Optics", authors = {}, file = "/b/o.pdf" }, page = 1, empty = true })
    w.deleted:put({ "other" })
    T.eq(#w.deleted:lines(), 0, "an empty page alone has nothing of the owner's")
    w.now = NOW + DAY
    w.deleted:put({ "p2" })
    w.now = NOW + 2 * DAY
    w.deleted:put({ "own", "p1", "p3" })
    local lines = w.deleted:lines()
    T.eq(#lines, 1)
    T.eq(lines[1].name, "Mechanics")
    T.eq(#lines[1].ids, 4)
    T.eq(lines[1].pages, 2)
    T.eq(lines[1].days, 29, "the first of them to go")
    T.falsy(w.store:has_book_notes(BOOK))
    T.truthy(w.deleted:restore(lines[1].ids))
    T.eq(ids(w.store), "own p1 p2 p3")
    T.eq(ids(w.trash), "other")
    w.deleted:put({ "p1", "p3" })
    lines = w.deleted:lines()
    T.eq(#lines, 1, "pages without the book's own note")
    T.eq(lines[1].name, "Mechanics")
    T.truthy(w.deleted:delete(lines[1].ids))
    T.eq(ids(w.trash), "other")
    T.truthy(w.deleted:delete())
    T.eq(ids(w.trash), "")
    T.eq(ids(w.store), "own p2")
end)

T.case("a page note put back shows again over an empty one made for its page meanwhile", function()
    local w = world()
    add(w.store, "ink", U, { book = BOOK, page = 1 })
    add(w.store, "marks", U + 100, { book = BOOK, page = 1, empty = true })
    T.eq(w.store:find_page(BOOK, 1), "ink")
    add(w.store, "newer", U + 50, { book = BOOK, page = 1 })
    T.eq(w.store:find_page(BOOK, 1), "newer")
end)

-- Over the connections.

-- A line as the hub writes it, its kind first.
local function hub_line(kind, fields)
    return '{"t":"' .. kind .. '",' .. codec.encode(fields):sub(2) .. "\n"
end

local function welcome(known, deleted)
    return hub_line("welcome", { proto = 3, known = codec.array(known), deleted = deleted and codec.array(deleted) })
end

local function deleted_line(...)
    return hub_line("deleted", { notes = codec.array({ ... }) })
end

local function sent_ids(conn)
    local out = {}
    for line in conn.sent:gmatch("(.-)\n") do
        local msg = codec.decode(line)
        if msg.t == "note" then out[#out + 1] = msg.note.kobodraw.id end
    end
    return table.concat(out, " ")
end

-- A round of the sync with a hub that knows the notes `known` and says
-- `deleted` at each welcome; answer as for Fakes.hub.
local function push(w, known, deleted, answer, only)
    local sock, conn = Fakes.socket()
    local hub = Fakes.hub(conn, { known = known, deleted = deleted, answer = answer })
    local t = 0
    sock.on_sleep = function(s) t = t + s end
    local c = SyncClient.new{ socket = sock, ssl = Fakes.ssl(), macs = Fakes.macs(), now = function() return t end, store = w.store }
    c:set_address(Fakes.HOST, 8788)
    return c:sync({ ids = only }), conn, hub
end

T.case("Sync notes now: the welcome's deletions go before anything is sent, a newer note is sent again", function()
    local w = world()
    add(w.store, "gone", U)
    add(w.store, "newer", U + 9)
    add(w.store, "p1", U, { book = BOOK, page = 1 })
    add(w.store, "p2", U, { book = BOOK, page = 2 })
    add(w.store, "marks", U, { book = BOOK, page = 3, empty = true })
    -- `gone` counts as unknown there: it is not sent, since it went first.
    local result, conn = push(w, { { id = "newer", updated = U }, { id = "p1", updated = U }, { id = "p2", updated = U },
        { id = "marks", updated = U } }, { { id = "gone", updated = U, at = NOW }, { id = "newer", updated = U, at = NOW },
        { id = "p1", updated = U, at = NOW }, { id = "p2", updated = U, at = NOW }, { id = "marks", updated = U, at = NOW } })
    T.truthy(result.ok, tostring(result.error))
    T.eq(sent_ids(conn), "newer")
    T.eq(ids(w.store), "newer", "back on the Mac, it stays")
    T.eq(result.sent, 1)
    T.eq(result.deleted, 2, "a book counts as one")
end)

T.case("Sync notes now: an ack that says deleted, and a deletion while it sends", function()
    local w = world()
    add(w.store, "moved", U + 9)
    add(w.store, "other", U)
    -- The hub's next welcome says it of both too.
    local deleted = {}
    local result = push(w, { { id = "moved", updated = U }, { id = "other", updated = U } }, deleted, function()
        deleted[1] = { id = "other", updated = U, at = NOW }
        deleted[2] = { id = "moved", updated = U + 9, at = NOW - 5 }
        return deleted_line({ id = "other", updated = U, at = NOW })
            .. hub_line("ack", { note = "moved", updated = U + 9, deleted = NOW - 5 })
    end)
    T.truthy(result.ok, tostring(result.error))
    T.eq(ids(w.trash), "moved other")
    T.eq(w.deleted.records.moved.at, NOW - 5)
    T.eq(result.sent, 0)
    T.eq(result.total, 0)
    T.eq(result.deleted, 2)
    -- One note sent alone.
    w.deleted:restore({ "moved" })
    result = push(w, { { id = "moved", updated = U } }, { { id = "moved", updated = NOW, at = NOW } }, nil, { "moved" })
    T.truthy(result.ok)
    T.eq(result.sent, 0)
    T.eq(result.ids_sent, false)
    T.eq(result.deleted, 1)
end)

T.case("a note put back on the Mac comes back with a sync, and a restored one is sent", function()
    local w = world()
    add(w.store, "a", U)
    add(w.store, "b", U)
    local function both() return { { id = "a", updated = U }, { id = "b", updated = U } } end
    push(w, both(), { { id = "a", updated = U, at = NOW }, { id = "b", updated = U, at = NOW } })
    T.eq(ids(w.trash), "a b")
    w.deleted:restore({ "b" })
    local result, conn = push(w, both(), { { id = "b", updated = U, at = NOW } })
    T.eq(ids(w.store), "a b")
    T.eq(sent_ids(conn), "b", "the one that came back by itself is no change")
    T.truthy(conn.sent:find('"restored":' .. string.format("%d", NOW + 1), 1, true), conn.sent)
    T.eq(result.deleted, 0)
end)

T.case("a hub that knows nothing of deletions changes nothing", function()
    local w = world()
    add(w.store, "a", U)
    add(w.store, "b", U)
    w.deleted:put({ "b" })
    local result, conn = push(w, { { id = "b", updated = U } })
    T.eq(result.sent, 1)
    T.eq(sent_ids(conn), "a")
    T.eq(ids(w.store) .. " / " .. ids(w.trash), "a / b")
    T.eq(result.deleted, 0)
end)

-- The stroke connection with the note `open` in the canvas, waiting for the
-- welcome: the client, the socket, line(text), which hands it lines of the
-- hub, and pass(), a few turns of the main loop. c.near: the pen is near.
local function connect(w, open)
    local sock, conn = Fakes.socket()
    local t = 0
    local c
    c = SyncClient.new{ socket = sock, ssl = Fakes.ssl(), macs = Fakes.macs(), now = function() return t end, store = w.store,
        live_note = function(id) return id == open.id and open or nil end, busy = function() return c.near end }
    local function pass()
        for _ = 1, 5 do t = t + 0.01; c:waitEvent() end
    end
    local function line(text)
        conn.inbox = conn.inbox .. text
        pass()
    end
    c:set_address(Fakes.HOST, 8788)
    c:resolve_host()
    c:note_opened(open)
    c:start()
    pass()
    return c, conn, line, pass
end

T.case("with a note open: deletions at the welcome, live and by ack, once the pen is away", function()
    local w = world()
    for _, id in ipairs({ "open", "w1", "l1", "a1", "newer" }) do add(w.store, id, U) end
    local open = w.store:load("open")
    local c, conn, line, pass = connect(w, open)
    local function entry(id) return { id = id, updated = U, at = NOW } end
    local known = {}
    for i, id in ipairs({ "open", "w1", "l1", "a1", "newer" }) do known[i] = { id = id, updated = U } end
    c.near = true
    line(welcome(known, { entry("w1"), entry("open") }))
    T.eq(c.state, "ready", "the welcome does not wait")
    T.eq(ids(w.trash), "", "the files do")
    c.near = false
    -- The index knows none of the notes yet: one is read in each pass.
    for _ = 1, 6 do pass() end
    T.eq(ids(w.trash), "w1", "not the open note")
    T.eq(sent_ids(conn), "open")

    add(w.store, "newer", U + 1)
    c.near = true
    line(deleted_line(entry("l1"), entry("newer"), entry("open")))
    line(hub_line("ack", { note = "a1", updated = U, deleted = NOW }))
    T.eq(ids(w.trash), "w1")
    c.near = false
    pass()
    T.eq(ids(w.trash), "a1 l1 w1")
    T.eq(ids(w.store), "newer open")
    T.eq(w.deleted.records.l1.mac, MAC)
    line('{"t":"ack","note":"newer","updated":1}\n')
    T.eq(ids(w.store), "newer open", "an ordinary ack is what it was")
end)

T.case("a change made on the Mac before it deleted the note is in Recently deleted", function()
    local w = world()
    add(w.store, "open", U)
    add(w.store, "a", U)
    local c, _, line = connect(w, w.store:load("open"))
    line(welcome({ { id = "open", updated = U }, { id = "a", updated = U } }))
    c.near = true
    local el = X.box("r2", "rectangle", "#1e1e1e", 2, 9, 9, 5, 5, 1, 1)
    line(hub_line("add", { note = "a", el = el }) .. deleted_line({ id = "a", updated = NOW / 1000 + 1, at = NOW }))
    c.near = false
    line("")
    T.eq(ids(w.store), "open")
    T.eq(#w.trash:load("a").elements, 2)
end)

for _, dir in ipairs(dirs) do
    os.execute('rm -rf "' .. dir .. '"')
end
