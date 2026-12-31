-- The file of changes beside a note (changes.lua, Store:save_changes): what
-- a crash leaves on disk is always the note as it was saved last.

local T = require("helper")
local DeletedNotes = require("kobodraw.deleted_notes")
local DocJson = require("kobodraw.docjson")
local Ink = require("kobodraw.ink")
local Store = require("kobodraw.store")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local function list_dir(dir)
    local out = {}
    local p = io.popen('ls -A "' .. dir .. '" 2>/dev/null')
    for name in p:lines() do out[#out + 1] = name end
    p:close()
    return out
end

local base = os.tmpname()
os.remove(base)
local dir, crash_dir = base .. "/notes", base .. "/crash"
local now = 1762700000000

local function open_store(folder)
    return Store.new{ dir = folder, list_dir = list_dir, clock = function() return now end,
        make_dir = function(d) os.execute('mkdir -p "' .. d .. '"') end }
end
local store = open_store(dir)
os.execute('mkdir -p "' .. crash_dir .. '"')

local function read(path)
    local f = io.open(path, "rb")
    local data = f and f:read("*a")
    if f then f:close() end
    return data
end

local function write(path, data)
    os.remove(path)
    if data then
        local f = assert(io.open(path, "wb"))
        f:write(data)
        f:close()
    end
end

-- The two files of a note, as they are on disk.
local function files(note)
    return read(store:path(note.id)), read(store:changes_path(note.id))
end

-- What the next session loads when the files are these: the note's document
-- as data. Its note file is whole and alone after that.
local function after_crash(id, whole, changes)
    local s = open_store(crash_dir)
    write(s:path(id), whole)
    write(s:changes_path(id), changes)
    local note = assert(s:load(id))
    local doc = codec.decode(DocJson.encode(note:to_table()))
    T.eq(read(s:changes_path(id)), nil, "the file of changes is gone")
    T.same(codec.decode(read(s:path(id))), doc, "and the note file holds it all")
    os.remove(s:path(id))
    return doc, note
end

local function doc_of(note)
    return codec.decode(DocJson.encode(note:to_table()))
end

local function stroke(note, id)
    now = now + 1000
    return X.freedraw(id or note:next_id("freedraw"), "#1e1e1e", 2, { 0, 5.25, 9 }, { 0, now % 97, 3 }, { 0.5, 0.6, 0.7 },
        note:next_seed(), now)
end

local function new_note(strokes)
    now = now + 1000
    local note = assert(store:create(math.floor(now / 1000)))
    for _ = 1, strokes do
        note:apply(Ink.change({}, { stroke(note) }))
    end
    assert(store:save(note))
    return note
end

-- Adds a stroke and saves as the timed autosave does.
local function write_on(note, id)
    local el = stroke(note, id)
    note:apply(Ink.change({}, { el }))
    note:touch(math.floor(now / 1000))
    assert(store:save_changes(note))
    return el
end

local function has(doc, id)
    for i, el in ipairs(doc.elements) do
        if el.id == id then
            return el, i
        end
    end
    return nil
end

T.case("the timed save leaves the note file alone and writes only the new stroke", function()
    local note = new_note(200)
    local whole = files(note)
    write_on(note)
    local still, changes = files(note)
    T.truthy(still == whole, "the note file is as it was")
    T.truthy(#changes < #whole / 20, "bytes written: " .. #changes)
    T.same(after_crash(note.id, still, changes), doc_of(note))
    assert(store:save(note))
    T.eq(select(2, files(note)), nil, "a whole save removes the file of changes")
    store:delete(note.id)
end)

-- One random step of the owner, the hub or the program.
local function random_step(note, pick)
    local els = note.elements
    local function any()
        return els[pick(#els)]
    end
    local function some()
        local out, seen = {}, {}
        for _ = 1, pick(3) do
            local el = any()
            if el and not seen[el] then
                out[#out + 1], seen[el] = el, true
            end
        end
        return out
    end
    now = now + pick(3) * 500
    local kind = pick(16)
    if #els == 0 or kind <= 3 then
        local el = stroke(note)
        if kind == 1 then
            -- A dot.
            el.points, el.pressures = codec.array({ { 0, 0 } }), codec.array({ 0.5 })
        end
        note:apply(Ink.change({}, { el }, false, kind == 2 and pick(#els + 1) or nil))
    elseif kind <= 5 then
        note:apply(Ink.change(some(), {}))
    elseif kind <= 7 then
        local old, new = some(), {}
        for i, el in ipairs(old) do
            new[i] = X.moved(el, pick(50), pick(50), now)
        end
        note:apply(Ink.change(old, new, kind == 6))
    elseif kind <= 9 then
        note:undo()
    elseif kind == 10 then
        note:redo()
    elseif kind == 11 then
        -- The hub: a new or a changed element, one the tablet cannot read.
        local el = pick(2) == 1 and stroke(note, "mac" .. now) or X.moved(any(), 3, 4, now)
        note:put_remote(pick(3) == 1 and { id = el.id, type = "sticker", updated = now, mood = "glad" } or el)
    elseif kind == 12 then
        note:delete_remote({ any().id, note.unread[1] and note.unread[1].el.id }, now)
    elseif kind == 13 then
        -- The hub's whole copy, in an order of its own.
        local doc = doc_of(note)
        table.insert(doc.elements, 1, table.remove(doc.elements, pick(#doc.elements)))
        doc.elements[#doc.elements + 1] = stroke(note, "whole" .. now)
        note:merge_document(doc)
    elseif kind == 14 then
        note.name = "Name " .. now
        note.app_state.viewBackgroundColor = pick(2) == 1 and "#ffffff" or "#fffbe6"
    elseif kind == 15 then
        -- A copy of a KOReader highlight, under the ink and no undo step.
        local copy = X.box("h" .. now, "rectangle", "transparent", 1, 0, 0, 50, 10, 1, now)
        copy.customData = { kobodraw = true, kobodraw_highlight = { pos0 = "a", pos1 = "b", datetime = "x" } }
        note:apply_quiet(Ink.change({}, { copy }, false, 1))
    else
        note.view:pan_screen(pick(100), pick(100))
    end
    note:touch(math.floor(now / 1000))
end

T.case("after any changes, however saved, the next session loads the note as it was", function()
    local appended = 0
    for seed = 1, 4 do
        math.randomseed(seed)
        local pick = function(n) return math.random(1, math.max(1, n)) end
        local note = new_note(8)
        for step = 1, 250 do
            random_step(note, pick)
            local how = pick(12)
            if how <= 6 then
                assert(store:save_changes(note))
                appended = appended + (select(2, files(note)) and 1 or 0)
            elseif how == 7 then
                assert(store:save(note))
            end
            if how <= 7 then
                local label = "seed " .. seed .. " step " .. step
                local doc, loaded = after_crash(note.id, files(note))
                T.same(doc, doc_of(note), label)
                T.eq(loaded:sum(), note:sum(), label)
                if how == 1 and pick(4) == 1 then
                    -- KOReader starts again: from here on the note loaded.
                    note = assert(store:load(note.id))
                end
            end
        end
        store:delete(note.id)
    end
    T.truthy(appended > 300, "saves that appended: " .. appended)
end)

T.case("a line cut anywhere is left out, and the lines before it count", function()
    local note = new_note(3)
    write_on(note)
    note:apply(Ink.change({ note.elements[2] }, {}))
    local _, first = files(note)
    assert(store:save_changes(note))
    local before = doc_of(note)
    local whole, second = files(note)
    note.name = "Renamed"
    write_on(note)
    local after, _, third = doc_of(note), files(note)
    T.truthy(#first < #second and #second < #third)
    for cut = #second, #third do
        -- Without its line break alone the line is there in full.
        T.same(after_crash(note.id, whole, third:sub(1, cut)), cut >= #third - 1 and after or before, "cut at " .. cut)
    end
    -- What storage may hold after a power cut: the length, but not the bytes.
    T.same(after_crash(note.id, whole, second .. string.rep("\0", 50)), before)
    store:delete(note.id)
end)

T.case("a crash between the whole save and the removal of the changes brings nothing old back", function()
    local note = new_note(3)
    local moved = note.elements[1]
    local drawn = write_on(note)
    note:apply(Ink.change({ moved }, { X.moved(moved, 9, 9, now) }, true))
    assert(store:save_changes(note))
    local _, changes = files(note)
    -- The whole save holds more: the new stroke erased, the moved one moved
    -- again, another stroke and another name.
    now = now + 5000
    note:apply(Ink.change({ drawn }, {}))
    note:apply(Ink.change({ note.by_id[moved.id] }, { X.moved(note.by_id[moved.id], 50, 0, now) }, true))
    note:apply(Ink.change({}, { stroke(note) }))
    note.name = "Later"
    note:touch(math.floor(now / 1000))
    assert(store:save(note))
    T.same(after_crash(note.id, files(note), changes), doc_of(note))
    store:delete(note.id)
end)

T.case("a note file another program wrote meanwhile keeps its ink and the tablet's", function()
    for _, block in ipairs({ "without", "with" }) do
        local note = new_note(5)
        local id = note.id
        local gone, theirs, both, ours = note.elements[1].id, note.elements[2].id, note.elements[3].id, note.elements[4].id
        local erased = note.elements[5]
        -- The tablet: a new stroke, two moved, one erased.
        note.name = "Plans"
        local new = write_on(note)
        for _, el in ipairs({ note.by_id[both], note.by_id[ours] }) do
            note:apply(Ink.change({ el }, { X.moved(el, 100, 0, now) }, true))
        end
        note:apply(Ink.change({ erased }, {}))
        note:touch(math.floor(now / 1000))
        assert(store:save_changes(note))
        -- Their editor: the old file, one element gone, two changed later
        -- with a higher version, one new, fields it adds and its own order of keys.
        local whole, changes = files(note)
        local t = codec.decode(whole)
        table.remove(t.elements, 1)
        for _, i in ipairs({ 1, 2 }) do
            t.elements[i].x, t.elements[i].updated = 777, now + 60000
            t.elements[i].version, t.elements[i].index = 9, "a" .. i
        end
        t.elements[#t.elements + 1] = X.box("theirs", "rectangle", "#1e1e1e", 2, 0, 0, 9, 9, 1, now + 60000)
        t.source, t.appState = "https://excalidraw.com", { gridSize = 20 }
        if block == "without" then
            t.kobodraw = nil
        end
        local doc = after_crash(id, codec.encode(t), changes)
        T.eq(has(doc, gone), nil, "what they took away")
        T.eq(has(doc, theirs).x, 777, "what they changed")
        T.eq(has(doc, both).x, 777, "the later copy of what both changed")
        T.eq(has(doc, ours).x, note.by_id[ours].x, "what the tablet moved")
        T.truthy(has(doc, "theirs"), "their new element")
        T.truthy(has(doc, new.id), "the tablet's new stroke")
        T.eq(has(doc, erased.id), nil, "what the tablet erased")
        T.eq(#doc.elements, 5)
        T.eq(doc.kobodraw.id, id)
        T.eq(doc.appState.name, "Plans")
        store:delete(id)
    end
end)

T.case("a note file that does not load keeps its changes, also in Recently deleted", function()
    local note = new_note(2)
    local drawn = write_on(note)
    local whole, changes = files(note)
    write(store:path(note.id), whole:sub(1, #whole - 20))
    local s = open_store(dir)
    local _, broken = s:list()
    T.eq(#broken, 1)
    T.eq(select(2, files(note)), changes)
    local trash = DeletedNotes.attach(s, { settings = { get = function() end } })
    T.eq(trash:put({ note.id }), 1)
    T.eq(select(2, files(note)), nil)
    -- A power cut as it comes back, between its file and the rest.
    os.rename(trash.trash:path(note.id), s:path(note.id))
    DeletedNotes.attach(s, { settings = { get = function() end } })
    T.eq(select(2, files(note)), changes)
    -- Mended, it is the note with the last stroke.
    write(s:path(note.id), whole)
    T.truthy(assert(open_store(dir):load(note.id)).by_id[drawn.id])
    write(s:changes_path(note.id), changes)
    s:delete(note.id)
    T.eq(select(2, files(note)), nil, "deleted with its note")
end)

T.case("changes a crash left are in the note file before anything is listed", function()
    local note = new_note(2)
    store:list()
    note.name = "After the index"
    local drawn = write_on(note)
    local s = open_store(dir)
    local found = s:list()
    T.eq(#found, 1)
    T.eq(found[1].name, "After the index")
    T.eq(found[1].sum, note:sum())
    T.eq(#list_dir(dir), 3, "the note, the index and Recently deleted")
    T.truthy(has(codec.decode(s:read_raw(note.id)), drawn.id))
    s:delete(note.id)
end)

T.case("a file of changes that got long, or is not as the note left it, ends in a whole save", function()
    local note = new_note(2)
    local max = Store.CHANGES_MAX
    write_on(note)
    Store.CHANGES_MAX = #select(2, files(note)) + 10
    local drawn = write_on(note)
    Store.CHANGES_MAX = max
    local whole, changes = files(note)
    T.eq(changes, nil)
    T.truthy(has(codec.decode(whole), drawn.id))
    -- Half a line stands at its end: a write the storage did not take.
    write_on(note)
    write(store:changes_path(note.id), select(2, files(note)) .. '{"half')
    drawn = write_on(note)
    whole, changes = files(note)
    T.eq(changes, nil)
    T.truthy(has(codec.decode(whole), drawn.id))
    -- The note file was taken away: it is written again.
    os.remove(store:path(note.id))
    write_on(note)
    T.truthy(files(note), "the note file is back")
    store:delete(note.id)
end)

T.case("a storage that takes nothing more loses nothing that was saved", function()
    -- It takes a part of what is written, or not even an open file.
    for _, part in ipairs({ 40, false }) do
        local note = new_note(2)
        write_on(note)
        local saved, open = doc_of(note), io.open
        io.open = function(path, mode)
            if mode ~= "wb" and mode ~= "ab" then
                return open(path, mode)
            elseif not part then
                return nil, "No space left on device"
            end
            local f = assert(open(path, mode))
            return { write = function(_, data) return f:write(data:sub(1, part)) end, close = function() return f:close() end,
                flush = function() return nil, "No space left on device" end }
        end
        note:apply(Ink.change({}, { stroke(note) }))
        local ok, err = store:save_changes(note)
        io.open = open
        T.falsy(ok)
        T.eq(err, "No space left on device")
        T.same(after_crash(note.id, files(note)), saved)
        -- With room again the next save has it all.
        write_on(note)
        T.same(after_crash(note.id, files(note)), doc_of(note))
        store:delete(note.id)
    end
end)

T.case("the autosaver appends on its timer and writes whole when asked", function()
    local note, task = new_note(1), nil
    local a = Store.Autosaver.new{ store = store, note = note, schedule = function(_, fn) task = fn end,
        unschedule = function() task = nil end }
    note:apply(Ink.change({}, { stroke(note) }))
    a:mark_dirty()
    task()
    T.falsy(a.dirty)
    T.truthy(select(2, files(note)), "changes on the timer")
    T.eq(a:flush(), true)
    local whole, changes = files(note)
    T.eq(changes, nil, "whole when asked, though nothing changed since")
    T.eq(#codec.decode(whole).elements, 2)
    store:delete(note.id)
end)

T.case("the note file is whole again once the pen rests a while, and a note let go of is not written later", function()
    local note, task, wait, near = new_note(1), nil, nil, false
    local a = Store.Autosaver.new{ store = store, note = note, busy = function() return near end,
        schedule = function(s, fn) wait, task = s, fn end, unschedule = function() task = nil end }
    note:apply(Ink.change({}, { stroke(note) }))
    a:mark_dirty()
    task()
    T.truthy(select(2, files(note)), "changes on the timer")
    T.eq(wait, 30)
    near = true
    task()
    T.eq(wait, 0.5, "it waits while the pen is near")
    T.truthy(select(2, files(note)))
    near = false
    task()
    local whole, changes = files(note)
    T.eq(changes, nil)
    T.same(codec.decode(whole), doc_of(note))
    T.eq(task, nil, "and then rests itself")
    -- A new stroke goes on the short timer again, and what closes or deletes
    -- a note saves it first: no timer is left.
    note:apply(Ink.change({}, { stroke(note) }))
    a:mark_dirty()
    T.eq(wait, 2)
    task()
    T.truthy(task)
    T.eq(a:flush(), true)
    T.eq(task, nil)
    store:delete(note.id)
end)

os.execute('rm -rf "' .. base .. '"')
