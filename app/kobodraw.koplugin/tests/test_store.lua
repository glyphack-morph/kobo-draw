local T = require("helper")
local Store = require("kobodraw.store")
local Ink = require("kobodraw.ink")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local function list_dir(dir)
    local out = {}
    local p = io.popen('ls "' .. dir .. '" 2>/dev/null')
    for name in p:lines() do out[#out + 1] = name end
    p:close()
    return out
end

local function make_dir(dir)
    os.execute('mkdir -p "' .. dir .. '"')
end

local dir = os.tmpname()
os.remove(dir)
dir = dir .. "-kobodraw-notes"

local store = Store.new{ dir = dir, list_dir = list_dir, make_dir = make_dir,
    clock = function() return 1 end }

T.case("create, save and load a note", function()
    local note = store:create(1762700000, function() return 2 end)
    T.eq(note.id, os.date("%Y%m%d-%H%M%S", 1762700000) .. "-bbbb")
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1) }))
    note.updated = 1762700100
    T.truthy(store:save(note))
    local back = assert(store:load(note.id))
    T.eq(#back.elements, 1)
    T.eq(back.updated, 1762700100)
    local names = list_dir(dir)
    T.eq(#names, 1)
    T.truthy(names[1]:match("%.excalidraw$"))
    local raw = store:read_raw(note.id)
    T.eq(codec.decode(raw).type, "excalidraw")
end)

T.case("listing is newest first", function()
    local older = store:create(1762600000, function() return 3 end)
    older.updated = 1762600000
    store:save(older)
    local list = store:list()
    T.eq(#list, 2)
    T.truthy(list[1].updated >= list[2].updated)
    T.eq(list[2].id, older.id)
end)

T.case("delete removes the file", function()
    local list = store:list()
    store:delete(list[2].id)
    T.eq(#store:list(), 1)
end)

T.case("autosaver waits for the pen and saves once", function()
    local tasks = {}
    local busy = true
    local saved = 0
    local note = store:create(1762700200, function() return 4 end)
    local fake_store = { save = function() saved = saved + 1; return true end }
    local a = Store.Autosaver.new{
        store = fake_store, note = note, delay = 2,
        schedule = function(s, fn) tasks[#tasks + 1] = { s = s, fn = fn } end,
        unschedule = function(fn)
            for i = #tasks, 1, -1 do if tasks[i].fn == fn then table.remove(tasks, i) end end
        end,
        busy = function() return busy end,
    }
    a:mark_dirty(); a:mark_dirty()
    T.eq(#tasks, 1); T.eq(tasks[1].s, 2)
    table.remove(tasks, 1).fn()
    T.eq(saved, 0); T.eq(#tasks, 1); T.eq(tasks[1].s, 0.5)
    busy = false
    table.remove(tasks, 1).fn()
    T.eq(saved, 1)
    T.truthy(a:flush()); T.eq(saved, 1)
end)

T.case("a busy pen cannot hold off a save for more than the limit", function()
    local t = 1000
    local saved = 0
    local note = store:create(1762700250, function() return 7 end)
    local a = Store.Autosaver.new{
        store = { save = function() saved = saved + 1; return true end },
        note = note, delay = 2, now = function() return t end, max_age = 30,
        schedule = function() end, unschedule = function() end,
        busy = function() return true end, down = function() return false end,
    }
    a:mark_dirty()
    a:run()
    T.eq(saved, 0)
    t = t + 20
    T.falsy(a:flush_if_overdue()); T.eq(saved, 0)
    t = t + 11
    T.truthy(a:flush_if_overdue()); T.eq(saved, 1)
    T.falsy(a:flush_if_overdue())
    a:mark_dirty()
    t = t + 5
    T.falsy(a:flush_if_overdue()); T.eq(saved, 1)
end)

T.case("the limit counts from the change, and a moved view alone waits for a flush", function()
    local t, saved = 1000, 0
    local a = Store.Autosaver.new{
        store = { save = function() saved = saved + 1; return true end },
        note = store:create(1762700255, function() return 9 end), delay = 2, max_age = 30,
        now = function() return t end, schedule = function() end, unschedule = function() end,
    }
    t = t + 60
    a:mark_dirty()
    T.falsy(a:flush_if_overdue()); T.eq(saved, 0)
    T.truthy(a:flush()); T.eq(saved, 1)
    a:mark_moved()
    t = t + 60
    a:run()
    T.falsy(a:flush_if_overdue()); T.eq(saved, 1)
    T.truthy(a:flush()); T.eq(saved, 2)
    T.truthy(a:flush()); T.eq(saved, 2)
end)

T.case("a hovering pen cannot hold off a save for ever, a touching one can", function()
    local t = 1000
    local saved, tasks = 0, {}
    local near, down = true, true
    local note = store:create(1762700260, function() return 8 end)
    local a = Store.Autosaver.new{
        store = { save = function() saved = saved + 1; return true end },
        note = note, delay = 2, now = function() return t end, max_age = 30,
        schedule = function(s, fn) tasks[#tasks + 1] = { s = s, fn = fn } end,
        unschedule = function(fn)
            for i = #tasks, 1, -1 do if tasks[i].fn == fn then table.remove(tasks, i) end end
        end,
        busy = function() return near end, down = function() return down end,
    }
    a:mark_dirty()
    -- The pen touches, then hovers, for well over the limit: the scheduled
    -- save keeps waiting while it touches and goes once it only hovers.
    for _ = 1, 100 do
        t = t + 0.5
        table.remove(tasks, 1).fn()
    end
    T.eq(saved, 0, "never while the pen touches")
    down = false
    t = t + 0.5
    table.remove(tasks, 1).fn()
    T.eq(saved, 1, "saved while the pen hovers")
    T.eq(#tasks, 0)
    -- A new change waits again while the pen stays near.
    a:mark_dirty()
    t = t + 2
    table.remove(tasks, 1).fn()
    T.eq(saved, 1)
    T.eq(#tasks, 1)
end)

-- Runs fn with io.open giving, for temporary files, a stream on a full
-- disk: writes land in the buffer and seem to succeed, only part of the
-- bytes reach the file, and the flush and the close fail.
local function with_full_disk(fn)
    local real_open = io.open
    io.open = function(path, mode)
        local f, err = real_open(path, mode)
        if not f or not path:match("%.tmp$") then
            return f, err
        end
        local stream = {}
        function stream:write(data)
            f:write(data:sub(1, math.floor(#data / 2)))
            return self
        end
        function stream:flush() return nil, "No space left on device" end
        function stream:close()
            f:close()
            return nil, "No space left on device"
        end
        return stream
    end
    local ok, err = pcall(fn)
    io.open = real_open
    if not ok then
        error(err, 0)
    end
end

T.case("a save the disk cannot take leaves the note on disk as it was", function()
    local note = store:create(1762700270, function() return 9 end)
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1) }))
    T.truthy(store:save(note))
    local before = store:read_raw(note.id)
    note:apply(Ink.change({}, { X.box("r2", "rectangle", "#1e1e1e", 2, 9, 9, 5, 5, 1, 2) }))
    local ok, err
    with_full_disk(function() ok, err = store:save(note) end)
    T.falsy(ok, "the save failed")
    T.eq(err, "No space left on device")
    T.eq(store:read_raw(note.id), before, "the last good save is still there")
    T.eq(#assert(store:load(note.id)).elements, 1)
    T.falsy(io.open(store:path(note.id) .. ".tmp", "rb"), "no temporary file left")
    -- The autosaver keeps the change and saves it once the disk takes it.
    local a = Store.Autosaver.new{ store = store, note = note, schedule = function() end,
        unschedule = function() end }
    a:mark_dirty()
    with_full_disk(function() T.falsy(a:flush()) end)
    T.truthy(a.dirty)
    T.truthy(a:flush())
    T.eq(#assert(store:load(note.id)).elements, 2)
end)

T.case("writes leave no temporary file behind", function()
    for _, name in ipairs(list_dir(dir)) do
        T.falsy(name:match("%.tmp$"), name)
    end
end)

T.case("listing uses the index and only decodes changed files", function()
    local note = store:create(1762700300, function() return 5 end)
    store:list()
    local fresh = Store.new{ dir = dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end }
    local loads = 0
    local load = fresh.load
    fresh.load = function(self, id) loads = loads + 1; return load(self, id) end
    local first = fresh:list()
    T.eq(loads, 0)
    T.truthy(#first >= 1)
    note.name = "Renamed elsewhere"
    note:apply(Ink.change({}, { X.box("r5", "rectangle", "#1e1e1e", 2, 0, 0, 9, 9, 1, 1) }))
    Store.write_atomic(store:path(note.id), store:encode(note))
    local second = fresh:list()
    T.eq(loads, 1)
    local found
    for _, s in ipairs(second) do
        if s.id == note.id then found = s end
    end
    T.eq(found.name, "Renamed elsewhere")
end)

local function write(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

-- True when the file can be read back at all (false under chmod 000,
-- unless the tests run as root).
local function readable(path)
    local f = io.open(path, "rb")
    if f then
        f:close()
        return true
    end
    return false
end

T.case("a note file that cannot be read stays listed apart, with its last known name and why", function()
    local fresh_dir = dir .. "-broken"
    local s = Store.new{ dir = fresh_dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end }
    local kinds = {}
    local cases = {
        { name = "Cut short", data = '{"type":"excalidraw","elements":[{"id":"a"', kind = "json" },
        { name = "Empty", data = "", kind = "empty" },
        { name = "Newer", data = '{"type":"excalidraw","elements":[],"kobodraw":{"id":"x","format":99}}', kind = "format" },
        { name = "Not a note", data = '{"hello":1}', kind = "invalid" },
    }
    for i, c in ipairs(cases) do
        local note = assert(s:create(1762700000 + i, function() return i end))
        note.name = c.name
        assert(s:save(note))
        c.id = note.id
    end
    local good = assert(s:create(1762700100, function() return 9 end))
    T.eq(#s:list(), #cases + 1, "all readable and indexed")
    for _, c in ipairs(cases) do
        write(s:path(c.id), c.data)
    end
    -- A fresh store, as after a restart: the index still names them.
    s = Store.new{ dir = fresh_dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end }
    local notes, broken = s:list()
    T.eq(#notes, 1, "only the readable note in the list of notes")
    T.eq(notes[1].id, good.id)
    T.eq(#broken, #cases, "every unreadable note listed apart")
    for _, b in ipairs(broken) do
        kinds[b.id] = b
    end
    for _, c in ipairs(cases) do
        local b = kinds[c.id]
        T.truthy(b, c.name .. " listed")
        T.eq(b.name, c.name, "its last known name")
        T.eq(b.kind, c.kind, c.name)
        T.truthy(b.unreadable)
        T.eq(type(b.error), "string")
        local note, err, kind = s:load(c.id)
        T.eq(note, nil)
        T.eq(kind, c.kind, c.name .. ": load says why")
        T.eq(type(err), "string")
        local f = assert(io.open(s:path(c.id), "rb"))
        T.eq(f:read("*a"), c.data, c.name .. ": the file is left as it was")
        f:close()
    end
    -- Listing again does not decode a broken file whose size stayed.
    local loads, load = 0, s.load
    s.load = function(self, id) loads = loads + 1; return load(self, id) end
    s:list()
    T.eq(loads, 0, "no decode while the sizes stay")
    s.load = nil
    -- A file that cannot be opened at all.
    local locked = assert(s:create(1762700200, function() return 11 end))
    s:list()
    os.execute('chmod 000 "' .. s:path(locked.id) .. '"')
    if not readable(s:path(locked.id)) then
        local _, again = s:list()
        local found
        for _, b in ipairs(again) do
            if b.id == locked.id then found = b end
        end
        T.truthy(found, "a file that cannot be opened is listed")
        T.eq(found and found.kind, "open")
        T.eq(found and found.name, locked.name)
    end
    os.execute('chmod 644 "' .. s:path(locked.id) .. '"')
    os.execute('rm -rf "' .. fresh_dir .. '"')
end)

T.case("a new note never takes the id of a note file that cannot be opened", function()
    local fresh_dir = dir .. "-taken"
    local s = Store.new{ dir = fresh_dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end }
    local first = assert(s:create(1762700000, function() return 1 end))
    write(s:path(first.id), "kept as it is")
    os.execute('chmod 000 "' .. s:path(first.id) .. '"')
    if not readable(s:path(first.id)) then
        T.truthy(s:exists(first.id), "a file that cannot be opened still exists")
        -- The same time and the same random letters first, then others.
        local n = 0
        local note = assert(s:create(1762700000, function()
            n = n + 1
            return n <= 4 and 1 or 2
        end))
        T.truthy(note.id ~= first.id, "another id")
        os.execute('chmod 644 "' .. s:path(first.id) .. '"')
        local f = assert(io.open(s:path(first.id), "rb"))
        T.eq(f:read("*a"), "kept as it is", "the file is untouched")
        f:close()
    end
    os.execute('chmod 644 "' .. s:path(first.id) .. '" 2>/dev/null')
    -- With no free id a new note is refused instead of looping for ever.
    local note, err = s:create(1762700000, function() return 1 end)
    T.eq(note, nil)
    T.eq(type(err), "string")
    os.execute('rm -rf "' .. fresh_dir .. '"')
end)

T.case("the note of a book that cannot be read is still found for its book", function()
    local fresh_dir = dir .. "-book"
    local s = Store.new{ dir = fresh_dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end }
    local book = { title = "A Book", authors = {}, file = "/b/a.epub", id = "md5" }
    local note = assert(s:create_book(1762700000, book, function() return 1 end))
    T.eq(s:find_book(book), note.id)
    write(s:path(note.id), "{ broken")
    s = Store.new{ dir = fresh_dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end }
    T.eq(s:find_book(book), note.id, "found through the index, so no second note is made")
    os.execute('rm -rf "' .. fresh_dir .. '"')
end)

T.case("saving recreates a deleted notes folder", function()
    local note = store:create(1762700400, function() return 6 end)
    os.execute('rm -rf "' .. dir .. '"')
    T.truthy(store:save(note))
    T.truthy(store:load(note.id))
end)

os.execute('rm -rf "' .. dir .. '"')

T.case("the hub's copy of a stored note is folded into its file", function()
    local note = store:create(1762700300, function() return 4 end)
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 10) }))
    store:save(note)
    local doc = {
        type = "excalidraw",
        elements = { { id = "m1", type = "rectangle", x = 1, y = 2, width = 3, height = 4,
            strokeColor = "#e03131", strokeWidth = 2, updated = 20 } },
        kobodraw = { id = note.id, updated = 1762700300 },
    }
    T.truthy(store:merge_document(doc))
    local loaded = store:load(note.id)
    T.eq(#loaded.elements, 2)
    T.eq(loaded.by_id.m1.x, 1)
    T.eq(store:merge_document(doc), false)
    T.eq(store:merge_document({ kobodraw = { id = "20200101-000000-none" }, elements = {} }), false)
end)

T.case("pictures are stored next to their note and deleted with it", function()
    local Fakes = require("fakes")
    local ImageFiles = require("kobodraw.image_files")
    local note = store:create(1762700500, function() return 7 end)
    local png = Fakes.png(4, 3)
    local file_id = string.rep("ab", 20)
    local mime, w, h = store:write_file(note.id, file_id, png)
    T.eq(mime, ImageFiles.PNG)
    T.eq(w, 4)
    T.eq(h, 3)
    T.truthy(store:has_file(note.id, file_id))
    T.eq(store:file_size(note.id, file_id), #png)
    T.eq(store:file_size(note.id, string.rep("cd", 20)), nil)
    local data, back_mime = store:read_file(note.id, file_id)
    T.eq(data, png)
    T.eq(back_mime, ImageFiles.PNG)
    T.eq(store:write_file(note.id, "../x", png), nil)
    local ok, why = store:write_file(note.id, file_id, "not a picture")
    T.eq(ok, nil)
    T.truthy(why)
    T.eq(#store:missing_files(note.id, { file_id, "cd" }), 1)

    note:apply(Ink.change({}, { X.image("i1", file_id, 0, 0, 4, 3, 1, 1) }))
    note.files[file_id] = ImageFiles.meta(file_id, mime, 1)
    store:save(note)
    local raw = store:read_raw(note.id)
    T.truthy(raw:find(file_id, 1, true))
    T.falsy(raw:find("dataURL", 1, true))
    local listed
    for _, s in ipairs(store:list()) do
        if s.id == note.id then listed = s end
    end
    T.eq(listed.files[1], file_id)

    local exported = codec.decode(store:export_document(note.id))
    T.eq(exported.files[file_id].dataURL, ImageFiles.data_url("image/png", png))
    T.eq(exported.files[file_id].mimeType, "image/png")

    -- A picture no element shows is pruned when the note is opened.
    local other = string.rep("cd", 20)
    store:write_file(note.id, other, png)
    local loaded = store:load(note.id)
    T.truthy(store:has_file(note.id, other))
    store:prune_files(loaded)
    T.falsy(store:has_file(note.id, other))
    T.truthy(store:has_file(note.id, file_id))

    store:delete(note.id)
    T.falsy(store:has_file(note.id, file_id))
    T.eq(#list_dir(store:files_dir(note.id)), 0)
end)

T.case("stored copies sit next to their pictures, are never read as pictures, and go with them", function()
    local Fakes = require("fakes")
    local ImageFiles = require("kobodraw.image_files")
    local note = store:create(1762700600, function() return 8 end)
    local png = Fakes.png(4, 3)
    local keep, drop, only_copy = string.rep("ab", 20), string.rep("cd", 20), string.rep("ef", 20)
    store:write_file(note.id, keep, png)
    store:write_file(note.id, drop, png)
    local cp = store:copy_path(note.id, keep)
    T.eq(cp, store:files_dir(note.id) .. "/" .. keep .. ".copy")
    T.eq(store:copy_path(note.id, "../x"), nil)
    local function put(path, data)
        local f = assert(io.open(path, "wb"))
        f:write(data)
        f:close()
    end
    put(cp, "KDPC copy of keep")
    put(store:copy_path(note.id, drop), "KDPC copy of drop")
    -- A copy whose picture is gone, and what interrupted writes left.
    put(store:copy_path(note.id, only_copy), "KDPC copy only")
    put(cp .. ".tmp", "half a copy")
    put(store:files_dir(note.id) .. "/" .. keep .. ".png.tmp", "half a picture")
    put(store:files_dir(note.id) .. "/notes.txt", "not ours")
    local kinds = {}
    for _, f in ipairs(store:folder_files(note.id)) do
        kinds[f.name] = f.kind
    end
    T.eq(kinds[keep .. ".png"], "picture")
    T.eq(kinds[keep .. ".copy"], "copy")
    T.eq(kinds[only_copy .. ".copy"], "copy")
    T.eq(kinds[keep .. ".copy.tmp"], "temp")
    T.eq(kinds[keep .. ".png.tmp"], "temp")
    T.eq(kinds["notes.txt"], nil)

    -- Only the pictures count as the note's pictures, for sync, export
    -- and share alike.
    T.falsy(store:has_file(note.id, only_copy))
    T.eq(store:read_file(note.id, only_copy), nil)
    T.same(store:missing_files(note.id, { keep, only_copy }), { only_copy })
    local data = store:read_file(note.id, keep)
    T.eq(data, png)
    T.eq(store:file_size(note.id, keep), #png)
    note:apply(Ink.change({}, { X.image("i1", keep, 0, 0, 4, 3, 1, 1), X.image("i2", only_copy, 9, 0, 4, 3, 1, 1) }))
    note.files[keep] = ImageFiles.meta(keep, ImageFiles.PNG, 1)
    store:save(note)
    local exported = codec.decode(store:export_document(note.id))
    T.eq(exported.files[keep].dataURL, ImageFiles.data_url("image/png", png))
    T.eq(exported.files[only_copy], nil)

    -- Opening prunes the picture no element shows with its copy, and the
    -- leftovers of interrupted writes; kept pictures keep their copies.
    store:prune_files(store:load(note.id))
    local left = {}
    for _, name in ipairs(list_dir(store:files_dir(note.id))) do
        left[#left + 1] = name
    end
    table.sort(left)
    T.same(left, { keep .. ".copy", keep .. ".png", only_copy .. ".copy", "notes.txt" })

    -- Deleting the note deletes every picture and copy.
    os.remove(store:files_dir(note.id) .. "/notes.txt")
    store:delete(note.id)
    T.eq(#list_dir(store:files_dir(note.id)), 0)
    T.falsy(io.open(cp, "rb"))
end)

T.case("elements the tablet cannot read survive save, load, merge, export and pruning unchanged", function()
    local Fakes = require("fakes")
    local ImageFiles = require("kobodraw.image_files")
    local note = store:create(1762700700, function() return 12 end)
    local png = Fakes.png(4, 3)
    local hidden = string.rep("9a", 20)
    store:write_file(note.id, hidden, png)
    local raw_doc = codec.decode(store:read_raw(note.id))
    -- From the Mac: a picture still being placed (no size yet), a type of
    -- a newer Excalidraw, and a stroke with no points.
    raw_doc.elements = {
        { id = "r1", type = "rectangle", x = 0, y = 0, width = 5, height = 5, updated = 5 },
        { id = "pending", type = "image", x = 0, y = 0, width = 0, height = 0, fileId = hidden, status = "pending",
            updated = 5 },
        { id = "new_kind", type = "sticker", x = "left", y = 0, mood = "glad", updated = 5 },
        { id = "dot", type = "freedraw", x = 1, y = 1, points = codec.array({}), updated = 5 },
    }
    raw_doc.files = { [hidden] = { mimeType = "image/png", id = hidden, created = 3 } }
    local f = assert(io.open(store:path(note.id), "wb"))
    f:write(codec.encode(raw_doc))
    f:close()
    local function element(t, id)
        for _, el in ipairs(t.elements) do
            if el.id == id then return el end
        end
    end
    local loaded = assert(store:load(note.id))
    T.eq(#loaded.elements, 1)
    -- Opening prunes pictures no element shows, but not the file of a
    -- picture the tablet cannot read yet.
    store:prune_files(loaded)
    T.truthy(store:has_file(note.id, hidden), "its file stays")
    T.truthy(loaded.files[hidden], "and its metadata")
    loaded:apply(Ink.change({}, { X.box("r2", "rectangle", "#1e1e1e", 2, 9, 9, 15, 15, 1, 10) }))
    assert(store:save(loaded))
    local saved = codec.decode(store:read_raw(note.id))
    T.eq(#saved.elements, 5, "all of them written back")
    T.eq(element(saved, "new_kind").mood, "glad")
    T.eq(element(saved, "new_kind").x, "left")
    T.eq(element(saved, "pending").status, "pending")
    T.eq(element(saved, "dot").opacity, nil, "never completed with defaults")
    T.eq(saved.files[hidden].mimeType, "image/png")
    -- A merged copy of the stored note keeps them.
    T.truthy(store:merge_document({ type = "excalidraw", elements = {
        { id = "m1", type = "rectangle", x = 1, y = 2, width = 3, height = 4, updated = 20 } },
        kobodraw = { id = note.id, updated = 1762700700 } }))
    saved = codec.decode(store:read_raw(note.id))
    T.eq(#saved.elements, 6)
    T.eq(element(saved, "new_kind").mood, "glad")
    -- Export writes them with the bytes of their pictures.
    local exported = codec.decode(store:export_document(note.id))
    T.eq(#exported.elements, 6)
    T.eq(element(exported, "pending").status, "pending")
    T.eq(exported.files[hidden].dataURL, ImageFiles.data_url("image/png", png))
    store:delete(note.id)
end)

T.case("Export never writes over another note's export or another file", function()
    local function read(path)
        local f = assert(io.open(path, "rb"))
        local data = f:read("*a")
        f:close()
        return data
    end
    local out = dir .. "-export"
    make_dir(out)
    local a = store:create(1762700000, function() return 5 end)
    local b = store:create(1762700001, function() return 6 end)
    a.name, b.name = "Plan", "Plan"
    T.truthy(store:save(a) and store:save(b))
    -- The first takes the plain name, the second the next free one.
    local pa = assert(store:export(a.id, out))
    T.eq(pa, out .. "/Plan.excalidraw")
    local pb = assert(store:export(b.id, out))
    T.eq(pb, out .. "/Plan (2).excalidraw")
    T.eq(codec.decode(read(pa)).kobodraw.id, a.id, "the first note's export is still there")
    T.eq(codec.decode(read(pb)).kobodraw.id, b.id)
    -- Each note writes over its own export again.
    T.eq(store:export(b.id, out), pb)
    T.eq(store:export(a.id, out), pa)
    -- A file that is no export of the note (edited on the computer, or
    -- anything else) is never written over.
    local c = store:create(1762700002, function() return 7 end)
    c.name = "Plan"
    T.truthy(store:save(c))
    local other = out .. "/Plan (3).excalidraw"
    local f = assert(io.open(other, "wb"))
    f:write('{"type":"excalidraw","elements":[]}')
    f:close()
    T.eq(store:export(c.id, out), out .. "/Plan (4).excalidraw")
    T.eq(read(other), '{"type":"excalidraw","elements":[]}')
    -- A note that does not load exports nothing.
    T.eq(store:export("20200101-000000-none", out), nil)
    for _, note in ipairs({ a, b, c }) do
        store:delete(note.id)
    end
    os.execute('rm -rf "' .. out .. '"')
end)

T.case("a note file is read again when its size or its modification time changes", function()
    local fresh_dir = dir .. "-stamps"
    local times = {}
    local function new_store()
        return Store.new{ dir = fresh_dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end,
            modified = function(path) return times[path] end }
    end
    local s = new_store()
    local note = assert(s:create(1762700000, function() return 3 end))
    note.name = "Kept"
    assert(s:save(note))
    local path = s:path(note.id)
    local f = assert(io.open(path, "rb"))
    local good = f:read("*a")
    f:close()
    times[path] = 100
    T.eq(#s:list(), 1)
    -- Broken, with the same size: listed apart.
    local broken = "{" .. string.rep(" ", #good - 1)
    write(path, broken)
    times[path] = 200
    local notes, bad = s:list()
    T.eq(#notes, 0)
    T.eq(#bad, 1)
    -- Mended with the same size again (copied back over USB): it is read
    -- again because its time changed.
    write(path, good)
    times[path] = 300
    notes, bad = s:list()
    T.eq(#notes, 1, "the mended note is listed")
    T.eq(#bad, 0)
    T.eq(notes[1].name, "Kept")
    -- A readable note replaced by another of the same size, as after a
    -- restart: the index entry is not trusted.
    local other = good:gsub('"name":"Kept"', '"name":"Gone"')
    T.eq(#other, #good)
    write(path, other)
    times[path] = 400
    s = new_store()
    notes = s:list()
    T.eq(notes[1].name, "Gone", "read again after a restart")
    -- Unchanged: not decoded again.
    local loads, load = 0, s.load
    s.load = function(self, id) loads = loads + 1; return load(self, id) end
    s:list()
    T.eq(loads, 0)
    s.load = nil
    os.execute('rm -rf "' .. fresh_dir .. '"')
end)

-- Changes from the hub to notes that are not open (Store:apply_remote) and
-- the copies of KOReader highlights, which the hub never changes.

local function hl_rect(id, updated)
    local el = X.box(id, "rectangle", "transparent", 1, 0, 0, 50, 10, 1, updated)
    el.locked = true
    el.customData = { kobodraw = true, kobodraw_highlight = { pos0 = "a", pos1 = "b", datetime = "x" } }
    return el
end

local function ink(id, updated)
    return X.freedraw(id, "#1e1e1e", 2, { 0, 50 }, { 0, 50 }, { 0.5, 0.5 }, 1, updated)
end

T.case("a change from the hub never adds, changes or deletes a copy of a KOReader highlight", function()
    local note = Ink.new_note{ id = "n1", name = "P", created = 1, updated = 1 }
    note:apply(Ink.change({}, { hl_rect("h1", 5), ink("s1", 5) }))
    local moved = hl_rect("h1", 99)
    moved.x = 400
    T.eq(note:apply_remote({ t = "update", note = "n1", el = moved }), false, "a change to the tablet's copy")
    T.eq(note.by_id.h1.x, 0)
    T.eq(note:apply_remote({ t = "update", note = "n1", el = hl_rect("h2", 99) }), false, "a copy from the hub")
    T.eq(note.by_id.h2, nil)
    T.eq(note:apply_remote({ t = "delete", note = "n1", ids = { "h1" } }), false, "a deletion")
    T.truthy(note.by_id.h1)
    -- A whole copy without the highlight that says it was deleted, with a
    -- highlight of its own and a new stroke.
    local doc = { type = "excalidraw", kobodraw = { id = "n1", updated = 2, deleted = { h1 = 1000 } },
        elements = { ink("s1", 5), hl_rect("h3", 50), ink("m1", 60) } }
    T.eq(note:apply_remote({ t = "note", note = doc }), true)
    T.truthy(note.by_id.h1, "the tablet's copy stays")
    T.eq(note.by_id.h3, nil, "the hub's copy is left out")
    T.truthy(note.by_id.m1, "the stroke from the Mac comes in")
    T.eq(note.deleted.h1, nil)
    -- Ordinary elements still follow the hub.
    local changed, box = note:apply_remote({ t = "delete", note = "n1", ids = { "m1" } })
    T.eq(changed, true)
    T.truthy(box, "the box of what went")
end)

T.case("a change to a stored note is written once; a note the tablet does not have is never made", function()
    os.execute('rm -rf "' .. dir .. '"')
    make_dir(dir)
    local s = Store.new{ dir = dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end }
    local saved = {}
    s.on_hub_change = function(note) saved[#saved + 1] = note.id end
    local book = { title = "Mechanics", file = "/books/mech.pdf", id = "md5" }
    local p2 = assert(s:new_page(1762700000, book, { n = 2, w = 600, h = 840 }, function() return 2 end))
    p2:apply(Ink.change({}, { ink("own", 5) }))
    assert(s:save(p2))
    local writes = 0
    local real_save = s.save
    s.save = function(self, n) writes = writes + 1 return real_save(self, n) end
    T.truthy(s:apply_remote(p2.id, { { t = "update", note = p2.id, el = ink("m1", 10) },
        { t = "update", note = p2.id, el = ink("m2", 10) }, { t = "delete", note = p2.id, ids = { "m1" } } }))
    T.eq(writes, 1, "one write for three lines")
    local back = s:load(p2.id)
    T.truthy(back.by_id.own, "the tablet's ink stays")
    T.truthy(back.by_id.m2)
    T.eq(back.by_id.m1, nil)
    T.eq(table.concat(saved, ","), p2.id)
    -- The hub only changes notes the tablet has: a line for a note that is
    -- not here makes nothing, also a whole note of a page without one.
    local doc = { type = "excalidraw", elements = { ink("mac5", 20) },
        kobodraw = { id = "hub-p5", name = "Mechanics p. 5", created = 3, updated = 3, book = book,
            page = { n = 5, w = 600, h = 840 } } }
    T.eq(s:apply_remote("hub-p5", { { t = "update", note = "hub-p5", el = ink("x", 1) },
        { t = "delete", note = "hub-p5", ids = { "x" } }, { t = "note", note = doc } }), nil)
    T.falsy(s:exists("hub-p5"), "no file")
    T.eq(s:find_page(book, 5), nil)
    -- The same whole note again on a note the tablet has changes nothing.
    local copy = { type = "excalidraw", elements = { ink("own", 5), ink("m2", 10) },
        kobodraw = { id = p2.id, updated = back.updated } }
    writes = 0
    T.eq(s:apply_remote(p2.id, { { t = "note", note = copy } }), nil, "nothing to write")
    T.eq(writes, 0)
    -- A file that does not load is left as it is.
    local f = io.open(s:path("broken"), "wb")
    f:write("{not json")
    f:close()
    T.eq(s:apply_remote("broken", { { t = "update", note = "broken", el = ink("y", 1) } }), nil)
    T.eq(s:read_raw("broken"), "{not json")
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("the index keeps what ink of a flowing page follows a word; an entry from before does not say, until the note was looked at", function()
    local WordAnchor = require("kobodraw.word_anchor")
    local book = { title = "Novel", authors = {}, id = "md5-novel", file = "/novel.epub" }
    local layout = "1012 30 600x800"
    local idir = dir .. "-follow"
    local function new() return Store.new{ dir = idir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end } end
    local s = new()
    local note = assert(s:new_page(1762700000, book, { n = 3, w = 600, h = 800, layout = layout,
        anchor = { from = "/body/p[1]", to = "/body/p[2]" } }))
    local a, b = X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1), X.box("r2", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1)
    WordAnchor.fresh(a, WordAnchor.make(a, nil))
    note:apply(Ink.change({}, { a, b }))
    assert(s:save(note))
    s:list()
    local function listed(st)
        local p = st:book_pages(book, layout)[3]
        return { p.placed, p.loose, p.anchor, p.anchor_to, p.unplaced, p.written }
    end
    T.same(listed(s), { 2, 1, "/body/p[1]", "/body/p[2]", 0, 1 })
    T.same(listed(new()), { 2, 1, "/body/p[1]", "/body/p[2]", 0, 1 }, "from the index file")
    -- An entry of an older Draw, and one with nonsense.
    local path = idir .. "/" .. Store.INDEX
    local function edit(fn)
        local f = assert(io.open(path, "rb"))
        local t = codec.decode(f:read("*a"))
        f:close()
        fn(t[note.id])
        f = assert(io.open(path, "wb"))
        f:write(codec.encode(t))
        f:close()
    end
    edit(function(e) e.placed, e.loose, e.anchor_to, e.unplaced, e.written = "1", -2, "p[2]", 0.5, "x" end)
    T.same(listed(new()), { nil, nil, "/body/p[1]", nil, nil, nil }, "nonsense is not known")
    edit(function(e) e.placed, e.loose, e.anchor_to, e.unplaced, e.written = nil, nil, nil, nil, nil end)
    s = new()
    local loads, load = 0, s.load
    s.load = function(...) loads = loads + 1 return load(...) end
    local p = s:book_pages(book, layout)[3]
    T.eq(p.placed, nil)
    T.eq(p.loose, nil)
    T.eq(loads, 0, "not read again for it")
    s:refresh_summary(assert(s:load(note.id)))
    T.same(listed(s), { 2, 1, "/body/p[1]", "/body/p[2]", 0, 1 }, "known once looked at")
    loads = 0
    s:list()
    T.eq(loads, 0, "and still not read again")
    T.same(listed(new()), { 2, 1, "/body/p[1]", "/body/p[2]", 0, 1 }, "also in the index file")
    os.execute('rm -rf "' .. idir .. '"')
end)

-- The note's file as Excalidraw's editor saves it: without the kobodraw
-- block and the name, one element moved, one added.
local function saved_by_editor(s, id)
    local t = codec.decode(s:read_raw(id))
    t.kobodraw = nil
    t.source = "https://excalidraw.com"
    t.appState = codec.object({ gridSize = 20, viewBackgroundColor = "#ffffff" })
    t.elements[1].x = 77
    t.elements[1].updated = t.elements[1].updated + 1000
    t.elements[#t.elements + 1] = { id = "web1", type = "embeddable", x = 1, y = 2, width = 30, height = 40,
        link = "https://example.com", updated = 5 }
    Store.write_atomic(s:path(id), codec.encode(t))
end

T.case("a note file saved by Excalidraw's editor is still the note", function()
    local fresh_dir = dir .. "-editor"
    local function open()
        return Store.new{ dir = fresh_dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1762700000000 end }
    end
    local s = open()
    local function with_ink(note)
        note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 9, 9, 1, 1762700000000) }))
        assert(s:save(note))
        return note.id
    end
    local free = assert(s:create(1762700000, function() return 1 end))
    free.name = "Plans"
    with_ink(free)
    local book = { title = "Dune", id = "md5dune", file = "/books/dune.epub", authors = { "Frank Herbert" } }
    local page = assert(s:new_page(1762700001, book, { n = 12, w = 600, h = 800, of = 300, layout = "L1",
        anchor = { from = "/body/p[1]", to = "/body/p[9]" } }, function() return 2 end))
    with_ink(page)
    s:list()
    saved_by_editor(s, free.id)
    saved_by_editor(s, page.id)

    -- As after a restart: the index still says what the file lost.
    s = open()
    local notes, broken = s:list()
    T.eq(#broken, 0)
    T.eq(#notes, 2)
    local back = assert(s:load(free.id))
    T.eq(back.name, "Plans")
    T.eq(back.created, free.created)
    T.eq(back.book, nil)
    T.eq(back.by_id.r1.x, 77)
    T.eq(#back:document_elements(), 2, "what the editor added is there")
    -- Saved again it has its block back.
    assert(s:save(back))
    T.eq(codec.decode(s:read_raw(free.id)).kobodraw.id, free.id)

    local p = assert(s:load(page.id))
    T.eq(p.page.n, 12)
    T.eq(p.page.w, 600)
    T.eq(p.page.layout, "L1")
    T.eq(p.page.anchor.from, "/body/p[1]")
    T.eq(p.book.title, "Dune")
    T.eq(s:find_book(book), nil, "not the note of the whole book")

    -- A page note whose index entry does not know the page's size would
    -- turn into the note of the whole book: it stays apart instead.
    saved_by_editor(s, page.id)
    s.summaries[page.id].w = nil
    s:_save_index()
    s = open()
    notes, broken = s:list()
    T.eq(#notes, 1)
    T.eq(#broken, 1)
    T.eq(broken[1].id, page.id)
    os.execute('rm -rf "' .. fresh_dir .. '"')
end)
