local T = require("helper")
local Book = require("kobodraw.book")
local Ink = require("kobodraw.ink")
local Store = require("kobodraw.store")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local BOOK = { title = "The Name of the Rose", authors = { "Umberto Eco" }, file = "/mnt/onboard/rose.epub",
    id = "0123456789abcdef0123456789abcdef" }

local function roundtrip(note)
    return assert(Ink.note_from_table(codec.decode(codec.encode(note:to_table())), function() return 5 end))
end

T.case("authors come from KOReader's one string per line, or a list", function()
    T.same(Book.authors("Umberto Eco\n  William Weaver \n\n"), { "Umberto Eco", "William Weaver" })
    T.same(Book.authors({ "A", "", 3, "B" }), { "A", "B" })
    T.same(Book.authors(nil), {})
end)

T.case("a book block needs a title and drops unknown fields", function()
    T.eq(Book.block(nil), nil)
    T.eq(Book.block({ file = "/x.epub" }), nil)
    local b = Book.block({ title = "T", authors = "A\nB", file = "", id = 7, extra = true })
    T.same(b, { title = "T", authors = { "A", "B" } })
end)

T.case("the web link of a book is the first one in its identifiers, without what is in front", function()
    for _, none in ipairs({ false, 7, {}, "", "9780441172696", "ISBN:978 123", "urn:uuid:1234\nsomeapp:x",
            "http://", "https://\nISBN:978", "https:/ex.org", "https:///a", "https://ex.org/\1",
            "https://ex.org/" .. ("x"):rep(2048) }) do
        T.eq(Book.web_link(none), nil, tostring(none):sub(1, 30))
        T.eq(Book.block({ title = "T", link = none }).link, nil)
    end
    T.eq(Book.web_link(nil), nil)
    T.eq(Book.web_link("urn:uuid:1234\nISBN:978 123"), nil)
    T.eq(Book.web_link("someapp:https://ex.org/a/b?x=1&y=2,3;z#frag"), "https://ex.org/a/b?x=1&y=2,3;z#frag")
    T.eq(Book.web_link("ISBN:978 123\nURI:http://ex.org/a\nhttps://ex.org/b"), "http://ex.org/a")
end)

T.case("a page block keeps the names of the ink that reached it, when they are not too long", function()
    local function reached(v)
        return Book.page({ n = 1, w = 2, h = 3, reached = v }).reached
    end
    T.eq(reached("own_a own_b"), "own_a own_b")
    T.eq(Book.encode_page(Book.page({ n = 1, w = 2, h = 3, reached = "own_a" })).reached, "own_a")
    for _, v in ipairs({ "", 7, false, {}, string.rep("a", Book.REACHED_MAX + 1) }) do
        T.eq(reached(v), nil)
    end
end)

T.case("the book block survives save, load and an encode round trip", function()
    local note = Ink.new_note{ id = "n1", name = "Rose", created = 1, updated = 1, book = BOOK }
    local t = codec.decode(codec.encode(note:to_table()))
    T.same(t.kobodraw.book, BOOK)
    local back = roundtrip(note)
    T.same(back.book, BOOK)
    -- A free note has no book field at all.
    local free = Ink.new_note{ id = "n2", created = 1, updated = 1 }
    T.eq(codec.decode(codec.encode(free:to_table())).kobodraw.book, nil)
    T.eq(roundtrip(free).book, nil)
end)

T.case("an empty author list stays a list", function()
    local note = Ink.new_note{ id = "n1", created = 1, updated = 1, book = { title = "T", authors = {} } }
    local text = codec.encode(note:to_table())
    T.truthy(text:find('"authors":%[%]'), text)
end)

T.case("merge keeps the tablet's book block and fills in a missing one", function()
    local note = Ink.new_note{ id = "n1", created = 1, updated = 1, book = BOOK }
    local other = Ink.new_note{ id = "n1", created = 1, updated = 2,
        book = { title = "Changed", authors = {}, file = "/elsewhere.epub" } }
    note:merge_document(codec.decode(codec.encode(other:to_table())))
    T.same(note.book, BOOK)
    local bare = Ink.new_note{ id = "n1", created = 1, updated = 1 }
    local from_hub = Ink.new_note{ id = "n1", created = 1, updated = 2, book = BOOK }
    bare:merge_document(codec.decode(codec.encode(from_hub:to_table())))
    T.same(bare.book, BOOK)
    -- A hub copy without the block leaves it alone.
    note:merge_document(codec.decode(codec.encode(bare:to_table())))
    T.same(note.book, BOOK)
end)

T.case("the note of a book is found by id first, then by file", function()
    local list = {
        { id = "a", book = { file = "/books/old.epub" } },
        { id = "b", book = { id = "md5", file = "/books/moved.epub" } },
        { id = "c" },
    }
    T.eq(Book.find_note(list, { id = "md5", file = "/books/other.epub" }), "b")
    T.eq(Book.find_note(list, { id = "nope", file = "/books/old.epub" }), "a")
    T.eq(Book.find_note(list, { file = "/books/moved.epub" }), "b")
    T.eq(Book.find_note(list, { id = "x", file = "/y" }), nil)
end)

T.case("the store indexes book notes and finds them after a reload", function()
    local dir = os.tmpname()
    os.remove(dir)
    dir = dir .. "-kobodraw-books"
    local function list_dir(d)
        local out = {}
        local p = io.popen('ls -a "' .. d .. '" 2>/dev/null')
        for name in p:lines() do out[#out + 1] = name end
        p:close()
        return out
    end
    local function make_dir(d) os.execute('mkdir -p "' .. d .. '"') end
    local store = Store.new{ dir = dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end }
    store:create(1762700000, function() return 1 end)
    local note = store:create_book(1762700001, BOOK, function() return 2 end)
    T.eq(note.name, BOOK.title)
    T.eq(store:find_book({ id = BOOK.id }), note.id)
    -- A fresh store reads the index from disk.
    local again = Store.new{ dir = dir, list_dir = list_dir, make_dir = make_dir, clock = function() return 1 end }
    T.eq(again:find_book({ id = "other", file = BOOK.file }), note.id)
    T.same(again:load(note.id).book, BOOK)
    os.execute('rm -rf "' .. dir .. '"')
end)

T.case("labels name the chapter and page, shortened", function()
    T.eq(Book.label({ chapter = "Prologue", page = 3 }), "Ch. Prologue, p. 3")
    T.eq(Book.label({ chapter = "", page = 41 }), "p. 41")
    local long = Book.label({ chapter = "A very long chapter title that goes on and on and on", page = 7 })
    T.eq(long, "Ch. A very long chapter title tha..., p. 7")
    T.eq(Book.short("  two\n lines  ", 20), "two lines")
    -- Multi-byte characters are counted as one and never cut in half.
    T.eq(Book.short("ééééééééé", 6), "ééé...")
    T.eq(Book.goto_text({ page = 41 }), "Go to p. 41")
end)

T.case("the book's own page label shows where it has one; the page number stays for going there", function()
    local ref = Book.ref({ file = BOOK.file, page = 17, xp = "/x", label = "xii", chapter = "Preface" })
    T.eq(ref.page, 17)
    T.eq(ref.label, "xii")
    T.eq(Book.label(ref), "Ch. Preface, p. xii")
    T.eq(Book.goto_text(ref), "Go to p. xii")
    T.eq(Book.ref({ page = 5, label = 41 }).label, "41", "a number label as text")
    T.eq(Book.ref({ page = 5, label = "" }).label, nil)
    local el = Book.stamp("t1", ref, { 0, 100, 10, 110 }, 1, 1)
    T.eq(el.text, "Ch. Preface, p. xii")
    T.same(Book.ref_of(codec.decode(codec.encode(el))), ref, "the label is kept in the file")
end)

T.case("a reference needs a page or an xpointer", function()
    T.eq(Book.ref({ file = "/b" }), nil)
    T.same(Book.ref({ page = "12", file = "/b", id = "", chapter = 3 }), { page = 12, file = "/b", chapter = "" })
    T.same(Book.ref({ xp = "/body/p[2]", page = 4.0, chapter = "One" }), { xp = "/body/p[2]", page = 4, chapter = "One" })
end)

T.case("a stamp is a small grey text just above the element, carrying its reference", function()
    local ref = Book.ref({ file = BOOK.file, id = BOOK.id, title = BOOK.title, page = 41, xp = "/x", chapter = "Three" })
    local el = Book.stamp("t9", ref, { 100, 200, 300, 260 }, 4, 77)
    T.eq(el.type, "text")
    T.eq(el.text, "Ch. Three, p. 41")
    T.eq(el.strokeColor, Book.STAMP_COLOR)
    T.eq(el.fontSize, Book.STAMP_SIZE)
    T.eq(el.x, 100)
    T.near(el.y + el.height + Book.STAMP_GAP, 200, 1e-9)
    T.truthy(Ink.validate_element(el))
    local back = codec.decode(codec.encode(el))
    T.same(Book.ref_of(back), ref)
    T.eq(Book.ref_of(X.box("r", "rectangle", "#000", 1, 0, 0, 1, 1)), nil)
end)

T.case("the notes list has one line per book: its own note, or a stand-in for page notes alone", function()
    local rose = { id = "r", file = "/books/rose.epub" }
    local mech = { id = "m", file = "/books/mech.pdf" }
    local notes = {
        { id = "n1", name = "Shopping", updated = 5 },
        { id = "n2", name = "The Name of the Rose", book = rose, updated = 3 },
        { id = "n3", name = "The Name of the Rose p. 4", book = rose, page = { n = 4 }, updated = 9 },
        { id = "n4", name = "Mechanics p. 2", book = mech, page = { n = 2 }, updated = 4 },
        { id = "n5", name = "Mechanics p. 7", book = mech, page = { n = 7 }, updated = 8 },
    }
    local broken = { { id = "b1", name = "Mechanics p. 9", book = mech, page = { n = 9 }, updated = 1 } }
    local out, still_broken = Book.entries(notes, broken)
    T.eq(#out, 3)
    T.eq(out[1].stand_in, true)
    T.eq(out[1].name, "Mechanics")
    T.eq(out[1].updated, 8, "the newest page note's time")
    T.eq(out[2].id, "n1")
    T.eq(out[3].id, "n2", "a book's own note is its line, its page notes get none")
    T.eq(#still_broken, 0, "a broken page note gets no line of its own")
    -- A broken own note of the book counts as its line: no stand-in.
    out = Book.entries(notes, { { id = "b2", name = "Mechanics", book = mech } })
    T.eq(#out, 2)
end)

T.case("an empty page note (only highlights, or wiped clean) makes no line and dates none", function()
    local mech = { id = "m", file = "/books/mech.pdf" }
    local dune = { id = "d", file = "/books/dune.epub" }
    local notes = {
        { id = "n1", name = "Mechanics p. 2", book = mech, page = { n = 2 }, updated = 4 },
        { id = "n2", name = "Mechanics p. 7", book = mech, page = { n = 7 }, updated = 8, empty = true },
        { id = "n3", name = "Dune p. 3", book = dune, page = { n = 3 }, updated = 9, empty = true },
    }
    local out = Book.entries(notes, {})
    T.eq(#out, 1, "no line for a book with only highlight pages")
    T.eq(out[1].name, "Mechanics")
    T.eq(out[1].updated, 4, "the highlight page does not date the line")
end)
