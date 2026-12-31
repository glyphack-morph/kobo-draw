-- Page notes (the note beside one page of a book): the page block, the
-- note's metadata and the store's index of them.
local T = require("helper")
local Book = require("kobodraw.book")
local Ink = require("kobodraw.ink")
local Store = require("kobodraw.store")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local BOOK = { title = "Classical Mechanics", authors = { "Goldstein" }, file = "/mnt/onboard/cm.pdf", id = "md5-cm" }
local OTHER = { title = "Optics", authors = {}, file = "/mnt/onboard/optics.pdf", id = "md5-op" }
local PAGE = { n = 41, w = 1264, h = 1788, of = 312 }

local function clock() return 1762700500123 end

local function roundtrip(note)
    return assert(Ink.note_from_table(codec.decode(codec.encode(note:to_table())), clock))
end

local function box(id)
    return X.box(id, "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1)
end

local function list_dir(d)
    local out = {}
    local p = io.popen('ls -a "' .. d .. '" 2>/dev/null')
    for name in p:lines() do out[#out + 1] = name end
    p:close()
    return out
end

local function make_dir(d) os.execute('mkdir -p "' .. d .. '"') end

local base = os.tmpname()
os.remove(base)

local function fresh(name)
    local dir = base .. "-kobodraw-pages-" .. name
    os.execute('rm -rf "' .. dir .. '"')
    return dir
end

local function new_store(dir)
    return Store.new{ dir = dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end }
end

local function write(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

local function read(path)
    local f = assert(io.open(path, "rb"))
    local data = f:read("*a")
    f:close()
    return data
end

-- Random letters for note ids: a counter, so every id differs.
local function letters()
    local n = 0
    return function(_, top)
        n = n + 1
        return n % top + 1
    end
end

T.case("a page block is checked and copied", function()
    T.same(Book.page(PAGE), PAGE)
    T.same(Book.page({ n = 3, w = 10.5, h = 20, of = "x", extra = 1 }), { n = 3, w = 10.5, h = 20 })
    T.eq(Book.page({ n = 0, w = 1, h = 1 }), nil)
    T.eq(Book.page({ n = 1.5, w = 1, h = 1 }), nil)
    T.eq(Book.page({ n = 1, w = 0, h = 1 }), nil)
    T.eq(Book.page({ n = 1, w = 1, h = 0 / 0 }), nil)
    T.eq(Book.page({ n = 1, w = 1, h = math.huge }), nil)
    T.eq(Book.page("41"), nil)
    T.eq(Book.page_name(BOOK, 41), "Classical Mechanics p. 41")
end)

T.case("the page block survives save and load; a note without it is as before", function()
    local note = Ink.new_note{ id = "p", name = "P", created = 1, updated = 2, clock = clock, book = BOOK, page = PAGE }
    local back = roundtrip(note)
    T.same(back.page, PAGE)
    T.same(back.book, BOOK)
    T.same(codec.decode(codec.encode(note:to_table())).kobodraw.page, PAGE)
    local plain = Ink.new_note{ id = "b", name = "B", created = 1, updated = 2, clock = clock, book = BOOK }
    local meta = codec.decode(codec.encode(plain:to_table())).kobodraw
    T.same(meta, { format = Ink.FORMAT, id = "b", created = 1, updated = 2, device = Ink.DEVICE,
        book = { title = BOOK.title, authors = BOOK.authors, file = BOOK.file, id = BOOK.id } },
        "no page key, nothing else changed")
    T.eq(roundtrip(plain).page, nil)
    -- A broken page block is dropped, the note still loads.
    local t = codec.decode(codec.encode(note:to_table()))
    t.kobodraw.page = { n = "x" }
    T.eq(assert(Ink.note_from_table(t, clock)).page, nil)
end)

T.case("the summary has the page number and whether the note is empty", function()
    local note = Ink.new_note{ id = "p", clock = clock, book = BOOK, page = PAGE }
    local s = note:summary()
    T.eq(s.page, 41)
    T.eq(s.empty, true)
    note:apply(Ink.change({}, { box("r1") }))
    T.eq(note:summary().empty, false)
    T.eq(Ink.new_note{ id = "f", clock = clock }:summary().page, nil)
end)

T.case("a hub copy fills in book and page only together, never turning a book note into a page note", function()
    local page_note = Ink.new_note{ id = "p", clock = clock, book = BOOK, page = PAGE }
    local doc = codec.decode(codec.encode(page_note:to_table()))
    local bare = Ink.new_note{ id = "p", clock = clock }
    bare:merge_document(doc)
    T.same(bare.book, BOOK)
    T.same(bare.page, PAGE)
    local book_note = Ink.new_note{ id = "p", clock = clock, book = BOOK }
    book_note:merge_document(doc)
    T.eq(book_note.page, nil, "a book note stays a book note")
    -- A copy without them leaves a page note as it is.
    page_note:merge_document(codec.decode(codec.encode(Ink.new_note{ id = "p", clock = clock }:to_table())))
    T.same(page_note.page, PAGE)
end)

T.case("find_note keeps book notes and page notes apart", function()
    local list = {
        { id = "page41", book = { id = "md5" }, page = 41 },
        { id = "page41-file", book = { file = "/b.pdf" }, page = 41 },
        { id = "book", book = { id = "md5" } },
        { id = "page7", book = { file = "/b.pdf" }, page = 7 },
    }
    T.eq(Book.find_note(list, { id = "md5", file = "/b.pdf" }), "book")
    T.eq(Book.find_note(list, { id = "md5", file = "/b.pdf" }, 41), "page41")
    T.eq(Book.find_note(list, { id = "new", file = "/b.pdf" }, 41), "page41-file")
    T.eq(Book.find_note(list, { id = "md5", file = "/b.pdf" }, 7), "page7")
    T.eq(Book.find_note(list, { id = "md5" }, 8), nil)
    T.same(Book.without_pages(list), { list[3] })
end)

T.case("new_page is not on disk until its first save, then it is found", function()
    local dir = fresh("new")
    local s = new_store(dir)
    local note = assert(s:new_page(1762700000, BOOK, PAGE, letters()))
    T.eq(note.name, "Classical Mechanics p. 41")
    T.same(note.page, PAGE)
    T.same(note.book, BOOK)
    T.falsy(s:exists(note.id), "nothing written yet")
    T.eq(s:find_page(BOOK, 41), nil)
    T.same(s:book_pages(BOOK), {})
    T.eq(s:new_page(1762700000, BOOK, { n = 0, w = 1, h = 1 }), nil, "a bad page block is refused")
    -- Another new note never takes the id meanwhile.
    local same = function() return 1 end
    local held = assert(s:new_page(1762700000, BOOK, { n = 1, w = 1, h = 1 }, same))
    local n = 0
    local other = assert(s:create(1762700000, function() n = n + 1; return n <= 4 and 1 or 2 end))
    T.truthy(other.id ~= held.id, "create skips a held id")
    assert(s:save(note))
    T.eq(s:find_page(BOOK, 41), note.id)
    T.same(s:book_pages(BOOK), { [41] = { id = note.id, empty = true, updated = note.updated } })
    T.eq(s:find_book(BOOK), nil, "a page note is not the book's note")
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("the first save of a new page note never writes over a file that took its id", function()
    local dir = fresh("taken")
    local s = new_store(dir)
    local note = assert(s:new_page(1762700000, BOOK, PAGE, letters()))
    make_dir(dir)
    write(s:path(note.id), "someone else's")
    local ok, err = s:save(note)
    T.falsy(ok)
    T.eq(type(err), "string")
    local f = assert(io.open(s:path(note.id), "rb"))
    T.eq(f:read("*a"), "someone else's")
    f:close()
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("book_pages follows saves, erasing and deletes without decoding notes", function()
    local dir = fresh("pages")
    local s = new_store(dir)
    local random = letters()
    local book_note = assert(s:create_book(1762700000, BOOK, random))
    local p41 = assert(s:new_page(1762700001, BOOK, PAGE, random))
    p41:apply(Ink.change({}, { box("r1") }))
    assert(s:save(p41))
    local p7 = assert(s:new_page(1762700002, BOOK, { n = 7, w = 1264, h = 1788 }, random))
    assert(s:save(p7))
    local op = assert(s:new_page(1762700003, OTHER, PAGE, random))
    assert(s:save(op))
    T.same(s:book_pages(BOOK), { [41] = { id = p41.id, empty = false, updated = p41.updated, written = 1 }, [7] = { id = p7.id, empty = true, updated = p7.updated } })
    T.same(s:book_pages(OTHER), { [41] = { id = op.id, empty = true, updated = op.updated } })
    T.eq(s:find_book(BOOK), book_note.id, "the book's note is still its own")
    -- After the first call no note is decoded and the folder is not listed.
    local loads, lists = 0, 0
    local load, ls = s.load, s.list_dir
    s.load = function(self, id) loads = loads + 1; return load(self, id) end
    s.list_dir = function(d)
        if d == dir then lists = lists + 1 end
        return ls(d)
    end
    s:book_pages(BOOK)
    -- The last element erased.
    p41:apply(Ink.change({ p41.elements[1] }, {}))
    assert(s:save(p41))
    T.same(s:book_pages(BOOK)[41], { id = p41.id, empty = true, updated = p41.updated })
    -- Deleted.
    s:delete(p7.id)
    T.eq(s:book_pages(BOOK)[7], nil)
    T.eq(loads, 0, "no note decoded")
    T.eq(lists, 0, "the folder not listed again")
    s.load, s.list_dir = nil, ls
    -- A fresh store, as after a restart, reads the same from the index,
    -- which goes to disk at the next listing.
    s:list()
    local again = new_store(dir)
    local l2 = 0
    again.load = function(self, id) l2 = l2 + 1; return load(self, id) end
    T.same(again:book_pages(BOOK), { [41] = { id = p41.id, empty = true, updated = p41.updated } })
    T.eq(l2, 0, "the index is enough")
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("a flowing book has a note of each page of each layout; the picture goes with the note", function()
    T.same(Book.page({ n = 3, w = 600, h = 800, layout = "1012 30 600x800" }),
        { n = 3, w = 600, h = 800, layout = "1012 30 600x800" })
    T.same(Book.page({ n = 3, w = 600, h = 800, layout = 5 }), { n = 3, w = 600, h = 800 }, "a layout is a string")
    local dir = fresh("layouts")
    local s = new_store(dir)
    local random = letters()
    local A, B = "1012 30 600x800", "1016 34 600x800"
    local a3 = assert(s:new_page(1762700001, BOOK, { n = 3, w = 600, h = 800, layout = A }, random))
    a3:apply(Ink.change({}, { box("r1") }))
    assert(s:save(a3))
    T.eq(roundtrip(assert(s:load(a3.id))).page.layout, A, "kept in the file")
    local b3 = assert(s:new_page(1762700002, BOOK, { n = 3, w = 600, h = 800, layout = B }, random))
    assert(s:save(b3))
    local fixed = assert(s:new_page(1762700003, BOOK, { n = 3, w = 600, h = 800 }, random))
    assert(s:save(fixed))
    T.same(s:book_pages(BOOK, A), { [3] = { id = a3.id, empty = false, updated = a3.updated, placed = 0, loose = 1, unplaced = 1, written = 1 } })
    T.same(s:book_pages(BOOK, B), { [3] = { id = b3.id, empty = true, updated = b3.updated, placed = 0, loose = 0, unplaced = 0 } })
    T.same(s:book_pages(BOOK), { [3] = { id = fixed.id, empty = true, updated = fixed.updated } }, "fixed pages have no layout")
    T.eq(s:find_page(BOOK, 3, B), b3.id)
    T.same(new_store(dir):page_notes(BOOK)[A], { [3] = { id = a3.id, empty = false, updated = a3.updated, placed = 0, loose = 1, unplaced = 1, written = 1 } }, "the index keeps the layout")
    write(s:old_page_picture(a3.id), "png")
    s:delete(a3.id)
    T.eq(io.open(s:old_page_picture(a3.id), "rb"), nil, "the picture is deleted with the note")
    T.same(s:book_pages(BOOK, A), {})
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("find_page with two books and notes that cannot be read", function()
    local dir = fresh("broken")
    local s = new_store(dir)
    local random = letters()
    local mine = assert(s:new_page(1762700001, BOOK, PAGE, random))
    assert(s:save(mine))
    local theirs = assert(s:new_page(1762700002, OTHER, PAGE, random))
    assert(s:save(theirs))
    local p9 = assert(s:new_page(1762700003, BOOK, { n = 9, w = 1, h = 1 }, random))
    assert(s:save(p9))
    s:list()
    write(s:path(mine.id), "{ broken")
    s = new_store(dir)
    T.eq(s:find_page(BOOK, 41), mine.id, "a page note that cannot be read still counts")
    T.eq(s:find_page(OTHER, 41), theirs.id)
    T.eq(s:find_page(BOOK, 9), p9.id)
    T.eq(s:find_page({ file = OTHER.file }, 41), theirs.id, "by file")
    T.eq(s:find_page(BOOK, 10), nil)
    T.same(s:book_pages(BOOK)[41], { id = mine.id, empty = false, updated = mine.updated }, "an unreadable page is not empty")
    -- A page note that loads wins over one that does not.
    local good = Ink.new_note{ id = "20261101-000000-good", name = "copy", created = 1, updated = 1, clock = clock,
        book = BOOK, page = PAGE }
    assert(s:save(good))
    T.eq(s:find_page(BOOK, 41), good.id)
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("without a look at the folder the notes of a book are the ones a look finds", function()
    for seed = 1, 6 do
        math.randomseed(seed)
        local dir = fresh("looks")
        local s, other = new_store(dir), new_store(dir .. "/other")
        local random, ids, away = letters(), {}, {}
        -- Two notes the index knows and that do not load.
        for i, book in ipairs({ BOOK, OTHER }) do
            local note = i == 1 and s:new_book(1762700000, book, random)
                or s:new_page(1762700000, book, { n = 1, w = 1, h = 1 }, random)
            assert(s:save(note))
            s:list()
            write(s:path(note.id), "{ broken")
        end
        s = new_store(dir)
        local looks, look = 0, s.list
        s.list = function(self) looks = looks + 1; return look(self) end
        for step = 1, 60 do
            local r, i = math.random(10), math.random(math.max(1, #ids))
            local book = ({ BOOK, OTHER, { title = "Moved", file = "/new.pdf", id = BOOK.id },
                { title = "Same file", file = BOOK.file, id = "md5-new" } })[math.random(4)]
            if r <= 5 or #ids == 0 then
                local t = 1762700000 + math.random(20)
                local note = r <= 2 and s:new_book(t, book, random)
                    or s:new_page(t, book, { n = math.random(3), w = 1, h = 1 }, random)
                if math.random(2) == 1 then
                    note:apply(Ink.change({}, { box("r") }))
                end
                assert(s:save(note))
                ids[#ids + 1] = note.id
            elseif r <= 7 then
                local note = assert(s:load(ids[i]))
                note:apply(Ink.change({}, { box("s" .. step) }))
                assert(s:save(note))
            elseif r == 8 then
                s:delete(table.remove(ids, i))
            elseif r == 9 then
                away[#away + 1] = table.remove(ids, i)
                assert(s:move(away[#away], other))
            elseif #away > 0 then
                -- As a store of a new session, whose index has no entry.
                other = new_store(dir .. "/other")
                ids[#ids + 1] = table.remove(away)
                assert(other:move(ids[#ids], s))
            end
            local new = new_store(dir)
            local notes, broken = new:list()
            for _, b in ipairs({ BOOK, OTHER, { file = BOOK.file }, { id = "nobody" } }) do
                local at = "seed " .. seed .. " step " .. step
                T.eq(s:find_book(b), Book.find_note(notes, b) or Book.find_note(broken, b), at)
                for n = 1, 3 do T.eq(s:find_page(b, n), new:find_page(b, n), at) end
                T.same({ s:book_page_ids(b) }, { new:book_page_ids(b) }, at)
                T.eq(s:has_book_notes(b), new:has_book_notes(b), at)
            end
        end
        T.truthy(looks < 12, "looked " .. looks .. " times")
        os.execute('rm -rf "' .. dir .. '"')
    end
end)

T.case("an index entry from before page notes is read again once", function()
    local dir = fresh("upgrade")
    local s = new_store(dir)
    local note = assert(s:new_page(1762700000, BOOK, PAGE, letters()))
    assert(s:save(note))
    local plain = assert(s:create(1762700001, letters()))
    s:list()
    -- Written by an older Draw: no page, no empty.
    local idx = codec.decode(read(dir .. "/" .. Store.INDEX))
    for _, e in pairs(idx) do
        e.page, e.empty = nil, nil
    end
    write(dir .. "/" .. Store.INDEX, codec.encode(idx))
    s = new_store(dir)
    local loads, load = 0, s.load
    s.load = function(self, id) loads = loads + 1; return load(self, id) end
    T.eq(s:find_page(BOOK, 41), note.id)
    T.eq(loads, 2, "each old entry read once")
    s:list()
    T.eq(loads, 2, "then the index is enough")
    T.eq(s:find_book(BOOK), nil)
    T.truthy(plain.id)
    -- The new index keeps the old fields an older Draw reads.
    local entry = codec.decode(read(dir .. "/" .. Store.INDEX))[note.id]
    T.eq(type(entry.files), "table")
    T.eq(entry.page, 41)
    T.eq(entry.empty, true)
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("an index from before fingerprints is filled one note at a time", function()
    local dir = fresh("sums")
    local s = new_store(dir)
    for i = 1, 3 do
        assert(s:create(1762700000 + i, letters()))
    end
    local sums = {}
    for _, n in ipairs(s:list()) do sums[n.id] = n.sum end
    local idx = codec.decode(read(dir .. "/" .. Store.INDEX))
    for _, e in pairs(idx) do e.sum = nil end
    write(dir .. "/" .. Store.INDEX, codec.encode(idx))
    write(dir .. "/broken.excalidraw", "{ broken")
    s = new_store(dir)
    local loads, load = 0, s.load
    s.load = function(self, id) loads = loads + 1; return load(self, id) end
    for i = 1, 4 do
        T.eq(s:read_next(), true)
        T.eq(loads, i)
    end
    T.eq(s:read_next(), false, "the one that does not load counts once too")
    for _, n in ipairs(s:list()) do T.eq(n.sum, sums[n.id]) end
    T.eq(loads, 4)
    s = new_store(dir)
    T.truthy(s:list()[1].sum, "kept in the index")
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("an old entry of a note that cannot be read keeps its name and book", function()
    local dir = fresh("old-broken")
    local s = new_store(dir)
    local note = assert(s:create_book(1762700000, BOOK, letters()))
    s:list()
    write(dir .. "/" .. Store.INDEX, codec.encode({ [note.id] = { name = "Old", size = 1, updated = 5,
        book = { id = BOOK.id } } }))
    write(s:path(note.id), "{ broken")
    s = new_store(dir)
    local _, broken = s:list()
    T.eq(#broken, 1)
    T.eq(broken[1].name, "Old")
    T.eq(s:find_book(BOOK), note.id, "so no second book note is made")
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("the picture of a flowing page: named by the page block once written, kept, merged and deleted with the note", function()
    local PIC, PIC2 = string.rep("a", 40), string.rep("b", 40)
    T.eq(Book.page({ n = 3, w = 6, h = 8, layout = "L", picture = PIC }).picture, PIC)
    T.eq(Book.page({ n = 3, w = 6, h = 8, picture = "a/b" }).picture, nil, "no file id")
    local dir = fresh("picture")
    local s = new_store(dir)
    local random = letters()
    local function writer(data)
        local calls = 0
        return function(path)
            calls = calls + 1
            write(path, data)
            return true
        end, function() return calls end
    end

    -- A PDF page never gets one.
    local pdf = assert(s:new_page(1762700001, BOOK, PAGE, random))
    assert(s:save(pdf))
    local w, calls = writer("png")
    T.eq(s:fill_page(assert(s:load(pdf.id)), { picture = { id = PIC, write = w } }, 1762700100), false)
    T.eq(calls(), 0)
    T.eq(assert(s:load(pdf.id)).page.picture, nil)

    -- A flowing page: written once, named, saved with a new time.
    local p = assert(s:new_page(1762700001, BOOK, { n = 3, w = 600, h = 800, layout = "L" }, random))
    p:apply(Ink.change({}, { box("r1") }))
    assert(s:save(p))
    local before = assert(s:load(p.id))
    T.eq(s:page_picture(before), nil, "none yet")
    w, calls = writer("page bytes")
    T.eq(s:fill_page(before, { picture = { id = PIC, write = w } }, 1762700100), true)
    local loaded = assert(s:load(p.id))
    T.eq(loaded.page.picture, PIC, "the page block names it")
    T.eq(loaded.updated, 1762700100, "a change like any other")
    T.eq(roundtrip(loaded).page.picture, PIC, "kept in the file")
    T.eq(s:page_picture(loaded), s:files_dir(p.id) .. "/" .. PIC .. ".png")
    T.same({ s:read_file(p.id, PIC) }, { "page bytes", "image/png" }, "sent as a picture of the note")
    T.same(loaded:file_ids(), {}, "no element shows it")
    T.eq(s:fill_page(loaded, { picture = { id = PIC2, write = w } }, 1762700200), false, "once")
    T.eq(calls(), 1)
    T.eq(s:book_pages(BOOK, "L")[3].picture, PIC, "the index knows it, so the note need not be read")
    T.eq(new_store(dir):book_pages(BOOK, "L")[3].picture, PIC, "also from the index file")

    -- Merged from the hub: the tablet's page block stays, also against a
    -- hub that does not know the field or names another picture.
    for _, theirs in ipairs({ false, PIC2 }) do
        local doc = codec.decode(codec.encode(loaded:to_table()))
        doc.kobodraw.page.picture = theirs or nil
        doc.kobodraw.updated = 1762700300
        local mine = assert(s:load(p.id))
        mine:merge_document(doc)
        T.eq(mine.page.picture, PIC, "merged with " .. tostring(theirs))
    end

    -- Kept when the note is opened; a picture no element shows goes.
    write(s:files_dir(p.id) .. "/" .. PIC2 .. ".png", "stray")
    s:prune_files(loaded)
    T.truthy(s:has_file(p.id, PIC), "kept")
    T.falsy(s:has_file(p.id, PIC2))

    -- Deleted on the tablet: written again under a new id.
    os.remove(s:files_dir(p.id) .. "/" .. PIC .. ".png")
    T.eq(s:page_picture(loaded), nil)
    T.eq(s:fill_page(loaded, { picture = { id = PIC2, write = w } }, 1762700400), true)
    T.eq(assert(s:load(p.id)).page.picture, PIC2)

    -- One kept beside the note by book.10 and before is moved, not drawn.
    local old = assert(s:new_page(1762700001, BOOK, { n = 4, w = 600, h = 800, layout = "L" }, random))
    old:apply(Ink.change({}, { box("r1") }))
    assert(s:save(old))
    write(s:old_page_picture(old.id), "old bytes")
    old = assert(s:load(old.id))
    T.eq(s:page_picture(old), s:old_page_picture(old.id), "opens on the old one")
    T.eq(s:fill_page(old, { picture = { id = PIC, write = w } }, 1762700500), true)
    T.eq(calls(), 2, "not drawn again")
    T.eq(io.open(s:old_page_picture(old.id), "rb"), nil, "moved")
    T.same({ s:read_file(old.id, PIC) }, { "old bytes", "image/png" })

    -- A picture that cannot be written leaves the note as it was.
    local bad = assert(s:new_page(1762700001, BOOK, { n = 5, w = 600, h = 800, layout = "L" }, random))
    bad:apply(Ink.change({}, { box("r1") }))
    assert(s:save(bad))
    bad = assert(s:load(bad.id))
    local changed, err = s:fill_page(bad, { picture = { id = PIC, write = function() return false, "no room" end } }, 1762700600)
    T.eq(changed, nil)
    T.eq(err, "no room")
    T.eq(bad.page.picture, nil)
    T.eq(assert(s:load(bad.id)).page.picture, nil)

    -- Deleted with the note.
    s:delete(p.id)
    T.eq(io.open(s:files_dir(p.id) .. "/" .. PIC2 .. ".png", "rb"), nil)

    -- Filled in within the second it was written: a newer time all the same,
    -- or the hub, which was told of the ink, would not hear of it.
    local quick = assert(s:new_page(1762700001, BOOK, { n = 5, w = 600, h = 800, layout = "L" }, random))
    assert(s:save(quick))
    T.eq(s:fill_page(quick, { picture = { id = PIC, write = w } }, 1762700001), true)
    T.eq(quick.updated, 1762700002)
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("the anchor of a flowing page: checked, written once with the picture or alone, kept, indexed without its text", function()
    local A = { from = "/body/DocFragment[3]/body/p[12]/text().57", to = "/body/DocFragment[3]/body/p[15]/text().8",
        text = "It was the best of times", chapter = "Book the First" }
    T.same(Book.page({ n = 3, w = 6, h = 8, layout = "L", anchor = A }).anchor, A)
    T.eq(Book.page({ n = 3, w = 6, h = 8, anchor = { from = "p[3]" } }).anchor, nil, "no xpointer")
    T.eq(Book.page({ n = 3, w = 6, h = 8, anchor = "x" }).anchor, nil)
    T.same(Book.anchor({ from = "/a", to = 5, text = "", chapter = {} }), { from = "/a" }, "the rest is left out")
    T.eq(Book.anchor({ from = "/" .. string.rep("x", Book.XPOINTER_MAX) }), nil, "too long")
    -- The text is cut short, never inside a character.
    local long = string.rep("é", Book.ANCHOR_TEXT_MAX)
    local cut = Book.anchor({ from = "/a", text = long }).text
    T.eq(#cut, Book.ANCHOR_TEXT_MAX)
    cut = Book.anchor({ from = "/a", text = "x" .. long }).text
    T.eq(#cut, Book.ANCHOR_TEXT_MAX - 1, "a character that does not fit is left out whole")
    T.eq(cut:sub(-2), "é")

    local dir = fresh("anchor")
    local s = new_store(dir)
    local random = letters()
    -- A PDF page never gets one.
    local pdf = assert(s:new_page(1762700001, BOOK, PAGE, random))
    assert(s:save(pdf))
    T.eq(s:fill_page(assert(s:load(pdf.id)), { anchor = A }, 1762700100), false)

    -- Alone: saved with a new time, in the file, in the index without its
    -- text.
    local p = assert(s:new_page(1762700001, BOOK, { n = 3, w = 600, h = 800, layout = "L" }, random))
    p:apply(Ink.change({}, { box("r1") }))
    assert(s:save(p))
    T.eq(s:book_pages(BOOK, "L")[3].anchor, nil, "none yet")
    T.eq(s:fill_page(assert(s:load(p.id)), { anchor = A }, 1762700100), true)
    local loaded = assert(s:load(p.id))
    T.same(loaded.page.anchor, A)
    T.eq(loaded.updated, 1762700100)
    T.same(roundtrip(loaded).page.anchor, A, "kept in the file")
    T.eq(s:book_pages(BOOK, "L")[3].anchor, A.from, "the index knows where")
    T.eq(new_store(dir):book_pages(BOOK, "L")[3].anchor, A.from, "also from the index file")
    T.falsy(read(dir .. "/" .. Store.INDEX):find("best of times", 1, true), "the index holds no text")
    T.eq(s:fill_page(loaded, { anchor = { from = "/other" } }, 1762700200), false, "once, never replaced")
    T.same(assert(s:load(p.id)).page.anchor, A)
    -- Exported as the note's document.
    T.same(Book.page(codec.decode((s:export_document(p.id))).kobodraw.page).anchor, A, "in the export")

    -- Merged from the hub: the tablet's page block stays.
    local doc = codec.decode(codec.encode(loaded:to_table()))
    doc.kobodraw.page.anchor = nil
    doc.kobodraw.updated = 1762700300
    local mine = assert(s:load(p.id))
    mine:merge_document(doc)
    T.same(mine.page.anchor, A, "a hub copy without it takes nothing away")

    -- With the picture in one save; a picture that fails still leaves
    -- the anchor.
    local PIC = string.rep("c", 40)
    local q = assert(s:new_page(1762700001, BOOK, { n = 4, w = 600, h = 800, layout = "L" }, random))
    q:apply(Ink.change({}, { box("r1") }))
    assert(s:save(q))
    local saves, save = 0, s.save
    s.save = function(...) saves = saves + 1 return save(...) end
    T.eq(s:fill_page(assert(s:load(q.id)), { anchor = A, picture = { id = PIC, write = function(path)
        write(path, "png")
        return true
    end } }, 1762700400), true)
    T.eq(saves, 1, "one save")
    s.save = save
    local both = assert(s:load(q.id))
    T.eq(both.page.picture, PIC)
    T.same(both.page.anchor, A)
    local r = assert(s:new_page(1762700001, BOOK, { n = 5, w = 600, h = 800, layout = "L" }, random))
    r:apply(Ink.change({}, { box("r1") }))
    assert(s:save(r))
    local changed, err = s:fill_page(assert(s:load(r.id)), { anchor = A,
        picture = { id = PIC, write = function() return false, "no room" end } }, 1762700500)
    T.eq(changed, true)
    T.eq(err, "no room")
    T.same(assert(s:load(r.id)).page.anchor, A)
    T.eq(assert(s:load(r.id)).page.picture, nil)
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("the lines of a flowing page: checked, written once in place of a picture, kept, merged, not in the index", function()
    local L = { { x = 10, y = 20.5, w = 300, h = 40, text = "It was the best of times," },
        { x = 10, y = 60.5, w = 280, h = 40, text = "“Ä” it was the worst of" } }
    local function lines(v) return Book.page({ n = 3, w = 6, h = 8, layout = "L", lines = v }).lines end
    T.same(lines(L), L)
    for _, bad in ipairs({ "x", {}, { "x" }, { {} } }) do
        T.eq(lines(bad), nil, "no line in it")
    end
    local function with(field, v)
        local l = { x = 1, y = 2, w = 3, h = 4, text = "a", more = 5 }
        l[field] = v
        return lines({ l, L[1] })
    end
    T.same(with("more", 6), { { x = 1, y = 2, w = 3, h = 4, text = "a" }, L[1] }, "unknown fields are dropped")
    for _, b in ipairs({ { "x", "1" }, { "y", 0 / 0 }, { "x", math.huge }, { "y", -100001 }, { "w", 0 }, { "h", -1 },
            { "w", 100001 }, { "text", "" }, { "text", 5 }, { "text", string.rep("a", 1001) } }) do
        T.same(with(b[1], b[2]), { L[1] }, "a bad " .. b[1] .. " drops its line alone")
    end
    T.eq(#with("text", string.rep("a", 1000)), 2)
    local many = {}
    for i = 1, 205 do
        many[i] = { x = i == 3 and "x" or i, y = 2, w = 3, h = 4, text = "a" }
    end
    T.eq(#lines(many), 200)
    T.eq(lines(many)[200].x, 201, "counted without the bad one")

    local dir = fresh("lines")
    local s = new_store(dir)
    local random = letters()
    local PIC = string.rep("d", 40)
    local asked, drawn = 0, 0
    local function add(got)
        return { picture = { id = PIC, write = function(path)
            drawn = drawn + 1
            write(path, "png")
            return true
        end, lines = function()
            asked = asked + 1
            return got
        end } }
    end
    local function page(n)
        local p = assert(s:new_page(1762700001, BOOK, { n = n, w = 600, h = 800, layout = "L" }, random))
        p:apply(Ink.change({}, { box("r1") }))
        assert(s:save(p))
        return assert(s:load(p.id))
    end
    local p = page(3)
    T.same({ s:fill_page(p, add(L), 1762700100) }, { true, nil, true })
    local loaded = assert(s:load(p.id))
    T.same(loaded.page.lines, L)
    T.eq(loaded.page.picture, nil)
    T.eq(drawn, 0, "no picture")
    T.eq(loaded.updated, 1762700100, "a change like any other")
    T.same(roundtrip(loaded).page.lines, L, "kept in the file")
    T.eq(s:book_pages(BOOK, "L")[3].lines, true)
    T.eq(new_store(dir):book_pages(BOOK, "L")[3].lines, true, "also from the index file")
    T.falsy(read(dir .. "/" .. Store.INDEX):find("best of times", 1, true), "the index holds no text")
    T.eq(s:fill_page(loaded, add(L), 1762700200), false, "once")
    T.eq(asked, 1)
    local doc = codec.decode(codec.encode(loaded:to_table()))
    doc.kobodraw.page.lines = nil
    doc.kobodraw.updated = 1762700300
    loaded:merge_document(doc)
    T.same(loaded.page.lines, L, "a hub copy without them takes nothing away")

    -- More than text.
    p = page(4)
    T.eq(s:fill_page(p, add(nil), 1762700100), true)
    T.eq(p.page.picture, PIC)
    T.eq(p.page.lines, nil)
    T.eq(s:book_pages(BOOK, "L")[4].lines, nil)
    -- One that had a picture gets a picture again, never lines.
    os.remove(s:files_dir(p.id) .. "/" .. PIC .. ".png")
    asked, drawn = 0, 0
    T.eq(s:fill_page(p, add(L), 1762700200), true)
    T.same({ asked, drawn, p.page.lines, p.page.picture }, { 0, 1, nil, PIC })
    local old = page(5)
    write(s:old_page_picture(old.id), "old bytes")
    T.eq(s:fill_page(old, add(L), 1762700200), true)
    T.same({ asked, old.page.lines, old.page.picture }, { 0, nil, PIC })
    -- Not saved: not there.
    local q, save = page(6), s.save
    s.save = function() return false, "no room" end
    T.same({ s:fill_page(q, add(L), 1762700200) }, { nil, "no room" })
    T.eq(q.page.lines, nil)
    s.save = save
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("a page with only highlights counts as empty: listed empty, not counted as written, no file of the book alone", function()
    local Highlights = require("kobodraw.highlights")
    local dir = fresh("highlight-only")
    local s = new_store(dir)
    local random = letters()
    local hl = assert(s:new_page(1762700001, BOOK, PAGE, random))
    local rect = box("h1")
    rect.customData = codec.object({ kobodraw = true, [Highlights.FIELD] = { pos0 = "a", pos1 = "b", datetime = "t" } })
    hl:apply_quiet(Ink.change({}, { rect }))
    T.truthy(hl:is_empty(), "nothing of the owner's")
    assert(s:save(hl))
    T.same(s:book_pages(BOOK)[41], { id = hl.id, empty = true, updated = hl.updated })
    local listed = s:list()
    T.eq(listed[1].empty, true, "list says it is empty")
    local ids, written = s:book_page_ids(BOOK)
    T.same(ids, { hl.id })
    T.eq(written, 0, "no page written on")
    T.falsy(s:has_book_notes(BOOK), "a book with only highlight pages has no file on the Mac")
    -- Ink on another page: the book has notes.
    local p7 = assert(s:new_page(1762700002, BOOK, { n = 7, w = 1264, h = 1788 }, random))
    p7:apply(Ink.change({}, { box("r1") }))
    assert(s:save(p7))
    T.truthy(s:has_book_notes(BOOK))
    ids, written = s:book_page_ids(BOOK)
    T.eq(#ids, 2)
    T.eq(written, 1)
    -- The book's own note, even empty, gives the book its file.
    T.falsy(s:has_book_notes(OTHER))
    assert(s:create_book(1762700003, OTHER, random))
    T.truthy(s:has_book_notes(OTHER))
    os.execute('rm -rf "' .. dir .. '"')
end)
