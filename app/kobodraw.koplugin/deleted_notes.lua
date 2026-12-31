--[[
Recently deleted: the notes deleted on the tablet (put) and those whose
file a Mac deleted (take), kept DAYS days before they go for good. There is
no other way for a note to leave the notes list.

They lie in a second Store in the folder "deleted" of the notes folder. The
notes list, the sync and the reader ask the first store, so none of them
sees these notes. A note moves there and back as it is (Store:move), also
one that does not load.

RECORDS, a file beside them, says by note id how each came here:
  { t = when, by this tablet's clock,
    at = when the Mac deleted it, by the hub's clock,
    mac = the fingerprint of that Mac's certificate }
with times in unix milliseconds. at and mac are left out for a note the
owner deleted on the tablet. It is written before the notes move, so after
a power cut no note a Mac deleted passes for one the owner deleted here.

What a Mac deleted is taken away only when the tablet has nothing of it
that Mac had not seen: a note changed since, one that is open and one that
does not load stay (take). The sync then sends a changed one as ever, and
the hub says whether it is back or still deleted.

No KOReader requires.
]]

local Book = require("kobodraw.book")
local Store = require("kobodraw.store")
local codec = require("kobodraw.jsoncodec")

local DeletedNotes = {}
DeletedNotes.__index = DeletedNotes

DeletedNotes.DIR = "deleted"
DeletedNotes.RECORDS = ".deleted.json"
DeletedNotes.DAYS = 30
local DAY_MS = 24 * 3600 * 1000
-- 2025-01-01. A Kobo whose battery ran empty starts years before this until
-- its clock is set, so an earlier time says nothing.
local CLOCK_FLOOR = 1735689600000

-- Gives `store` its Recently deleted, as store.deleted. opts: settings (its
-- last_note is forgotten when that note goes); holds(id), true while the
-- note is open or has changes in memory (PageNotes.holds); on_gone(summary),
-- called for each note that left the notes.
function DeletedNotes.attach(store, opts)
    local self = setmetatable({
        store = store,
        settings = opts.settings,
        holds = opts.holds or function() return false end,
        on_gone = opts.on_gone or function() end,
        trash = Store.new{ dir = store.dir .. "/" .. DeletedNotes.DIR, list_dir = store.list_dir,
            make_dir = store.make_dir, clock = store.clock, modified = store.modified },
        records = {},
        -- True while the records in memory differ from the file.
        unsaved = false,
    }, DeletedNotes)
    self:_load_records()
    self:_finish_moves()
    store.deleted = self
    return self
end

function DeletedNotes:_records_path()
    return self.trash.dir .. "/" .. DeletedNotes.RECORDS
end

function DeletedNotes:_load_records()
    local f = io.open(self:_records_path(), "rb")
    local t = f and codec.decode(f:read("*a") or "")
    if f then
        f:close()
    end
    for id, r in pairs(type(t) == "table" and t or {}) do
        if type(id) == "string" and type(r) == "table" then
            self.records[id] = { t = tonumber(r.t), at = tonumber(r.at), mac = type(r.mac) == "string" and r.mac or nil }
        end
    end
end

function DeletedNotes:_set_record(id, r)
    self.records[id] = r
    self.unsaved = true
end

function DeletedNotes:_save_records()
    if not self.unsaved then
        return
    end
    local t = {}
    for id, r in pairs(self.records) do
        t[id] = codec.object({ t = r.t, at = r.at, mac = r.mac })
    end
    self.unsaved = not Store.write_atomic(self:_records_path(), codec.encode(codec.object(t)))
end

-- Ends the moves a power cut stopped halfway: a note's pictures go where
-- its file is (Store:move moves that first). With a file on both sides, or
-- on neither, everything stays.
function DeletedNotes:_finish_moves()
    local store, trash = self.store, self.trash
    for _, name in ipairs(trash.list_dir(trash.dir)) do
        local id = name:match("^(.+)%.excalidraw$") or name:match("^(.+)%.files$") or name:match("^(.+)%.page%.png$")
            or name:match("^(.+)%.excalidraw%.changes$")
        if id then
            local here, there = trash:exists(id), store:exists(id)
            if here and not there then
                store:move_parts(id, trash)
            elseif there and not here then
                trash:move_parts(id, store)
            end
        end
    end
end

-- Moves the notes `ids` here, with `records` by id. Returns the summaries
-- (Store:list) of those that moved, and the error of the first that did
-- not: with `all` the others are tried still.
function DeletedNotes:_move_here(ids, records, all)
    local moved, failed = {}, nil
    if #ids == 0 then
        return moved
    end
    for _, id in ipairs(ids) do
        if not self.trash:exists(id) then
            self:_set_record(id, records[id])
        end
    end
    self:_save_records()
    for _, id in ipairs(ids) do
        local ok, err = self.store:move(id, self.trash)
        if ok then
            moved[#moved + 1] = id
            if self.settings:get("last_note") == id then
                self.settings:set("last_note", nil)
            end
        else
            failed = failed or err or "?"
            if not all then
                break
            end
        end
    end
    -- Writes the index, which alone knows the name of a note that does not
    -- load.
    self.trash:list()
    for i, id in ipairs(moved) do
        moved[i] = self.trash.summaries[id] or {}
        self.on_gone(moved[i])
    end
    return moved, failed
end

-- The owner deletes the notes `ids` on the tablet. Stops at the first that
-- cannot be moved. Returns how many went, and its error; a note that is
-- not there any more counts as gone.
function DeletedNotes:put(ids)
    local there, records = {}, {}
    for _, id in ipairs(ids) do
        if not records[id] and self.store:exists(id) then
            there[#there + 1] = id
            records[id] = { t = self.store.clock() }
        end
    end
    local moved, err = self:_move_here(there, records)
    return #ids - #there + #moved, err
end

-- The entries of a list the hub sent, by their id. One whose id is no name
-- of a file in the notes folder is left out.
local function by_id(list)
    local out = {}
    for _, e in ipairs(type(list) == "table" and list or {}) do
        if type(e) == "table" and type(e.id) == "string" and not e.id:find("/", 1, true) then
            out[e.id] = e
        end
    end
    return out
end

-- The Mac with the certificate `mac` deleted the notes in `entries`, each
-- { id, updated = the kobodraw.updated of the copy it deleted (seconds),
-- at }. The one place that says which of them go: a note that is here,
-- loads and did not change since that copy. One that is open (holds, or
-- `live`(id) of the stroke connection) stays, and goes when the Mac says
-- it again at the next connection. Returns the summaries of the notes that
-- went.
function DeletedNotes:take(entries, mac, live)
    local ids, records = {}, {}
    for id, e in pairs(by_id(entries)) do
        if self.store:exists(id) and not self.holds(id) and not (live and live(id)) then
            local s = self.store:summary(id)
            if s and (s.updated or 0) <= (tonumber(e.updated) or -1) then
                ids[#ids + 1] = id
                records[id] = { t = self.store.clock(), at = tonumber(e.at), mac = mac }
            end
        end
    end
    return (self:_move_here(ids, records, true))
end

-- What the welcome `msg` of the Mac `mac` says of deleted notes: its
-- `deleted` go (take), and a note that Mac deleted before, has (`known`)
-- and no longer calls deleted comes back as it was: its file was put back
-- there. Returns what take does.
function DeletedNotes:on_welcome(msg, mac, live)
    local deleted, back = by_id(msg.deleted), {}
    for id in pairs(by_id(msg.known)) do
        local r = self.records[id]
        if r and r.mac == mac and not deleted[id] then
            back[#back + 1] = id
        end
    end
    self:_move_back(back)
    return self:take(msg.deleted, mac, live)
end

-- Moves the notes `ids` back among the notes, each after prepare(id) when
-- given. One that cannot stays here. Returns true, or false and the first
-- error.
function DeletedNotes:_move_back(ids, prepare)
    local failed
    for _, id in ipairs(ids) do
        local ok, err = true, nil
        if prepare then
            ok, err = prepare(id)
        end
        if ok then
            ok, err = self.trash:move(id, self.store)
        end
        if ok then
            self:_set_record(id, nil)
        else
            failed = failed or err or "?"
        end
    end
    self:_save_records()
    return failed == nil, failed
end

-- The owner puts the notes `ids` back (Restore). Each gets a newer updated
-- time, so the sync sends it, and `restored`, later than the time a Mac
-- deleted it at, which tells the hub to take it back. A note that does not
-- load goes back as it is. Returns as _move_back.
function DeletedNotes:restore(ids)
    return self:_move_back(ids, function(id)
        local note = self.trash:load(id)
        if not note then
            return true
        end
        local now, r = self.store.clock(), self.records[id]
        note.updated = math.max(math.floor(now / 1000), note.updated + 1)
        note.restored = math.max(now, (r and r.at or 0) + 1)
        return self.trash:save(note)
    end)
end

-- Deletes notes here for good: `ids`, or all with nil. Returns true, or
-- false and the first error.
function DeletedNotes:delete(ids)
    if not ids then
        ids = {}
        for _, s in ipairs(self:_all()) do
            ids[#ids + 1] = s.id
        end
    end
    local failed
    for _, id in ipairs(ids) do
        local ok, err = self.trash:delete(id)
        if ok or not self.trash:exists(id) then
            self:_set_record(id, nil)
        else
            failed = failed or err or "?"
        end
    end
    self:_save_records()
    return failed == nil, failed
end

-- The summaries of all notes here, those that do not load last.
function DeletedNotes:_all()
    local out, broken = self.trash:list()
    for _, s in ipairs(broken) do
        out[#out + 1] = s
    end
    return out
end

-- When the note with the summary `s` came here. A time that the clock now,
-- the note or the Mac's own time rules out, or none, becomes now: the days
-- start again rather than end early. Nothing is kept while the clock itself
-- is wrong.
function DeletedNotes:_since(s, now)
    if now < CLOCK_FLOOR then
        return now
    end
    local r = self.records[s.id] or {}
    if not (r.t and r.t <= now and r.t >= math.max(CLOCK_FLOOR, (s.updated or 0) * 1000, r.at or 0)) then
        r.t = now
        self:_set_record(s.id, r)
    end
    return r.t
end

-- Deletes for good what has been here DAYS days. The notes list asks for
-- it when it opens.
function DeletedNotes:purge()
    local now, old, here = self.store.clock(), {}, {}
    for _, s in ipairs(self:_all()) do
        here[s.id] = true
        if now - self:_since(s, now) >= DeletedNotes.DAYS * DAY_MS then
            old[#old + 1] = s.id
        end
    end
    for id in pairs(self.records) do
        if not here[id] then
            self:_set_record(id, nil)
        end
    end
    self:delete(old)
end

-- The lines of the list, the last deleted first, one per note and one per
-- book as in the notes list (Book.entries):
--   { name, ids = every note of the line, pages = how many page notes of a
--     book in it are not empty, days = the days left until the first of
--     them goes for good, unreadable = true when the note does not load }
-- Page notes of a book that are all empty have no line: nothing in them is
-- the owner's.
function DeletedNotes:lines()
    local notes, broken = self.trash:list()
    local now = self.store.clock()
    local lines, taken = {}, {}
    local function add(line, s)
        local since = self:_since(s, now)
        line.ids[#line.ids + 1] = s.id
        line.last = math.max(line.last, since)
        line.days = math.min(line.days, math.max(0, math.ceil(DeletedNotes.DAYS - (now - since) / DAY_MS)))
    end
    for _, entries in ipairs({ Book.entries(notes, broken) }) do
        for _, e in ipairs(entries) do
            local line = { name = e.name, ids = {}, pages = 0, days = DeletedNotes.DAYS, unreadable = e.unreadable,
                last = 0, order = #lines }
            lines[#lines + 1] = line
            if e.id then
                add(line, e)
            end
            for _, list in ipairs(e.book and { notes, broken } or {}) do
                for _, s in ipairs(list) do
                    if s.page and not taken[s.id] and Book.match(s.book, e.book) then
                        taken[s.id] = true
                        add(line, s)
                        line.pages = line.pages + (s.empty and 0 or 1)
                    end
                end
            end
        end
    end
    table.sort(lines, function(a, b)
        if a.last ~= b.last then
            return a.last > b.last
        end
        return a.order < b.order
    end)
    return lines
end

return DeletedNotes
