--[[
Pure helpers for the note of a book: the book block a note carries in its
kobodraw block, references to a place in the book, and the page stamps.

A book note's kobodraw block has
  book = { title = string, authors = { strings }, file = path of the book
           on the tablet, id = KOReader's partial MD5 of the file,
           link = the web link the book names itself by (Book.web_link) }
Only title is required; the others are left out when unknown.

A page note (the note beside one page of a book) has the same book block
and
  page = { n = page number from 1, w, h = size of the page in note units
           (the page lies at x 0..w, y 0..h), of = the book's page count
           when the note was made (optional), layout = the layout the page
           was shown with, in a flowing book only (flowing_page.lua),
           picture = the file id of the picture of the page in the note's
           pictures folder, in a flowing book only, once it is written
           (page_notes.lua; no element shows it),
           lines = { { x, y, w, h, text }, ... }: the lines of text of a
           page that shows nothing but text, from top to bottom, in
           place of a picture, in a flowing book only, once they are
           written (page_lines.lua): the box from the line's first word
           to its last, in note units,
           anchor = { from, to, text, chapter }: where the page was in
           the book's text, in a flowing book only, once it is written
           (page_notes.lua): from the crengine xpointer of the page's
           start, to the one of the next page's start, text the page's
           text between them (both left out on the last page; at most
           ANCHOR_TEXT_MAX bytes), chapter the title of its chapter
           (optional). Unlike n it holds in every layout
           (flowing_page.lua),
           reached = the ink of the book's own note that reached onto the
           page on the canvas, "<note id>_<element id>" with a space
           between two (Pages:mark_reached): the Mac shows the page for
           it while that ink is there }
A page note is never the book's note: there is one of each page at most,
and in a flowing book one of each page of each layout.

A reference to a place in the book (customData.kobodraw_ref of a stamp or
a card header) is
  { file, id, title, page, label, xp, chapter }
with page the page number shown when it was made, label the book's own
label of that page when it has them (KOReader's reference page labels or
the page in its flow; nil otherwise), xp the xpointer of a reflowable book
(nil for PDF and other page based books) and chapter the title of the
chapter from the table of contents (may be empty). Labels and stamps show
the label where there is one; going there uses xp, or page.

No KOReader requires.
]]

local Excalidraw = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local Book = {}

-- Look of a page stamp: a small grey text just above the element it
-- belongs to.
Book.STAMP_SIZE = 16
Book.STAMP_COLOR = "#868e96"
Book.STAMP_GAP = 6
-- The longest chapter title a label shows before it is shortened.
Book.CHAPTER_CHARS = 32
-- The longest book title a new note's name takes.
Book.TITLE_CHARS = 80

local function str(v)
    return type(v) == "string" and v ~= "" and v or nil
end

-- Number of UTF-8 characters in s.
local function utf8_len(s)
    local n = 0
    for i = 1, #s do
        local b = s:byte(i)
        if b < 0x80 or b >= 0xC0 then
            n = n + 1
        end
    end
    return n
end

-- The first n UTF-8 characters of s.
local function utf8_head(s, n)
    local count = 0
    for i = 1, #s do
        local b = s:byte(i)
        if b < 0x80 or b >= 0xC0 then
            count = count + 1
            if count > n then
                return s:sub(1, i - 1)
            end
        end
    end
    return s
end

-- s on one line with runs of white space as one space, at most n
-- characters; a cut string ends in "...".
function Book.short(s, n)
    s = tostring(s or ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    if utf8_len(s) <= n then
        return s
    end
    return utf8_head(s, math.max(1, n - 3)):gsub(" $", "") .. "..."
end

-- KOReader keeps several authors in one string, one per line.
function Book.authors(s)
    local out = {}
    if type(s) == "table" then
        for _, a in ipairs(s) do
            if str(a) then
                out[#out + 1] = a
            end
        end
        return out
    end
    for line in (tostring(s or "") .. "\n"):gmatch("(.-)\n") do
        line = line:gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" then
            out[#out + 1] = line
        end
    end
    return out
end

-- The longest link of a book kept, in bytes (the hub's limit too): one
-- cut short would lead elsewhere, so a longer one is no link.
Book.LINK_MAX = 2048

-- v when it is a web link: http or https with a host, no white space or
-- control characters, not too long; else nil.
local function web_link(v)
    return type(v) == "string" and #v <= Book.LINK_MAX and v:find("^https?://[%w%[\128-\255]") and not v:find("[%s%c]")
        and v or nil
end

-- The web link in a book's identifiers as KOReader gives them (one per
-- line, each with its scheme in front when the book names one: "ISBN:...",
-- "someapp:https://..."): the first http or https link, up to the next
-- white space. nil when there is none, as for most books: nothing else
-- depends on it.
function Book.web_link(identifiers)
    return type(identifiers) == "string" and web_link(identifiers:match("https?://%S+")) or nil
end

-- The book block of a decoded kobodraw block as a plain table, or nil when
-- it is missing or has no title. Unknown fields are dropped.
function Book.block(t)
    if type(t) ~= "table" or not str(t.title) then
        return nil
    end
    return {
        title = t.title,
        authors = Book.authors(t.authors),
        file = str(t.file),
        id = str(t.id),
        link = web_link(t.link),
    }
end

-- The book block ready to encode.
function Book.encode(b)
    return codec.object({
        title = b.title,
        authors = codec.array(b.authors or {}),
        file = b.file,
        id = b.id,
        link = b.link,
    })
end

-- True when two book blocks (or a block and a summary) name the same
-- book: the same id when both have one, otherwise the same file.
function Book.same(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then
        return false
    end
    if a.id and b.id then
        return a.id == b.id
    end
    return a.file ~= nil and a.file == b.file
end

-- How the book block `b` of a note (or the { id, file } of a summary)
-- names `book`: 1 by the book's id, 2 by its file (so a moved or renamed
-- file still finds its note), nil when it does not.
function Book.match(b, book)
    if type(b) ~= "table" then
        return nil
    end
    if book.id and b.id == book.id then
        return 1
    end
    if book.file and b.file == book.file then
        return 2
    end
    return nil
end

-- The id of the note of a book among note summaries ({ id, book, page }),
-- found by the book's id first and then by its file, or nil. Without `n`
-- the book's own note, which is no page note; with `n` the note of page n.
function Book.find_note(summaries, book, n)
    local by_file
    for _, s in ipairs(summaries) do
        local how = s.page == n and Book.match(s.book, book)
        if how == 1 then
            return s.id
        elseif how == 2 then
            by_file = by_file or s.id
        end
    end
    return by_file
end

-- The name a new note of a book gets.
function Book.note_name(book)
    return Book.short(book.title, Book.TITLE_CHARS)
end

-- The name a new note of page n of a book gets.
function Book.page_name(book, n)
    return Book.note_name(book) .. " p. " .. n
end

-- v when it is a page number (a whole number from 1), else nil.
function Book.page_number(v)
    return type(v) == "number" and v >= 1 and v < math.huge and v == math.floor(v) and v or nil
end

local function size(v)
    return type(v) == "number" and v > 0 and v < math.huge
end

-- The page block of a decoded kobodraw block as a plain table, or nil
-- unless n is a whole number from 1 and w and h are sizes above 0. of is
-- left out unless it is a whole number from 1, layout unless it is a
-- string, picture unless it is a file id, lines and anchor unless
-- Book.lines and Book.anchor take them; unknown fields are dropped.
function Book.page(t)
    if type(t) ~= "table" or not Book.page_number(t.n) or not size(t.w) or not size(t.h) then
        return nil
    end
    local picture = require("kobodraw.ink").valid_file_id(t.picture) and t.picture or nil
    return { n = t.n, w = t.w, h = t.h, of = Book.page_number(t.of), layout = str(t.layout), picture = picture,
        lines = Book.lines(t.lines), anchor = Book.anchor(t.anchor), reached = str(t.reached) and #t.reached <= Book.REACHED_MAX and t.reached or nil }
end

-- The most lines a page block keeps, the most bytes of one's text and how
-- large its numbers get (the hub's limits too).
Book.LINES_MAX = 200
Book.LINE_TEXT_MAX = 1000
Book.LINE_NUMBER_MAX = 100000

-- The lines of a page block (see the top) as plain tables, those that are none
-- left out; nil when no line is left.
function Book.lines(t)
    local function number(v)
        return type(v) == "number" and v >= -Book.LINE_NUMBER_MAX and v <= Book.LINE_NUMBER_MAX
    end
    local out = {}
    for _, l in ipairs(type(t) == "table" and t or {}) do
        if #out < Book.LINES_MAX and type(l) == "table" and number(l.x) and number(l.y) and number(l.w) and l.w > 0
                and number(l.h) and l.h > 0 and str(l.text) and #l.text <= Book.LINE_TEXT_MAX then
            out[#out + 1] = { x = l.x, y = l.y, w = l.w, h = l.h, text = l.text }
        end
    end
    return out[1] and out or nil
end

-- The most bytes the reached field of a page block takes (the hub's limit
-- too).
Book.REACHED_MAX = 4096

-- The longest xpointer an anchor keeps, in bytes (the hub's limit too).
Book.XPOINTER_MAX = 1024

local function xpointer(v)
    return type(v) == "string" and v:sub(1, 1) == "/" and #v <= Book.XPOINTER_MAX and v or nil
end

-- The most bytes of a page's text an anchor keeps, and of its chapter:
-- a page of a book is about 2 kB of text (the hub's limits too).
Book.ANCHOR_TEXT_MAX = 4096
Book.ANCHOR_CHAPTER_MAX = 300

-- s cut to at most `max` bytes without splitting a UTF-8 character; nil
-- for what is no string or empty.
local function cut(s, max)
    if type(s) ~= "string" or s == "" then
        return nil
    end
    if #s <= max then
        return s
    end
    local i = max + 1
    -- Step back over continuation bytes to the start of the character at
    -- i, which is cut off with what follows.
    while i > 1 and s:byte(i) >= 0x80 and s:byte(i) < 0xC0 do
        i = i - 1
    end
    return s:sub(1, i - 1)
end

-- The anchor of a page block (see the top) as a plain table, or nil
-- unless from is an xpointer; a to that is none is left out, the text and
-- the chapter are cut short.
function Book.anchor(t)
    if type(t) ~= "table" or not xpointer(t.from) then
        return nil
    end
    return { from = t.from, to = xpointer(t.to), text = cut(t.text, Book.ANCHOR_TEXT_MAX),
        chapter = cut(t.chapter, Book.ANCHOR_CHAPTER_MAX) }
end

-- The anchor ready to encode.
function Book.encode_anchor(a)
    return codec.object({ from = a.from, to = a.to, text = a.text, chapter = a.chapter })
end

-- The summaries of `list` (Store:list) that are no page notes, in order.
function Book.without_pages(list)
    local out = {}
    for _, s in ipairs(list) do
        if not s.page then
            out[#out + 1] = s
        end
    end
    return out
end

-- The book's title in the name of one of its page notes (page_name).
function Book.title_of_page_name(name)
    return (tostring(name or ""):gsub(" p%. %d+$", ""))
end

-- The notes of the notes list, one per book: `notes` and `broken` as
-- Store:list gives them. A book has one line there, its own note: its
-- page notes get none. A book with page notes and no note of its own
-- (none that loads, none that does not) gets one line in its place,
-- made up here and written nowhere:
--   { book = { id, file }, name (the title), updated (its newest page
--     note's), stand_in = true }
-- An empty page note (nothing of the owner's, Note:is_empty: a page with
-- only highlights, or one wiped clean) makes no line and dates none.
-- The one place that decides what "the book's note" is for the list.
-- Returns the notes with the stand-ins, newest first, and `broken`
-- without page notes.
function Book.entries(notes, broken)
    local lines = {}
    local function line_of(b)
        for _, l in ipairs(lines) do
            if Book.match(b, l.book) then
                return l
            end
        end
        return nil
    end
    for _, list in ipairs({ notes, broken }) do
        for _, s in ipairs(list) do
            if s.book and not s.page then
                lines[#lines + 1] = { book = s.book }
            end
        end
    end
    local out = Book.without_pages(notes)
    for _, list in ipairs({ notes, broken }) do
        for _, s in ipairs(list) do
            if s.page and s.book and not s.empty then
                local l = line_of(s.book)
                if not l then
                    l = { book = s.book, name = Book.title_of_page_name(s.name), updated = s.updated, stand_in = true }
                    lines[#lines + 1] = l
                    out[#out + 1] = l
                elseif l.stand_in and (s.updated or 0) > (l.updated or 0) then
                    l.updated = s.updated
                end
            end
        end
    end
    table.sort(out, function(x, y)
        if (x.updated or 0) ~= (y.updated or 0) then
            return (x.updated or 0) > (y.updated or 0)
        end
        return (x.id or "") > (y.id or "")
    end)
    return out, Book.without_pages(broken)
end

-- The page block ready to encode.
function Book.encode_page(p)
    local anchor = p.anchor and Book.encode_anchor(p.anchor) or nil
    local lines
    if p.lines then
        lines = {}
        for i, l in ipairs(p.lines) do
            lines[i] = codec.object({ x = l.x, y = l.y, w = l.w, h = l.h, text = l.text })
        end
        lines = codec.array(lines)
    end
    return codec.object({ n = p.n, w = p.w, h = p.h, of = p.of, layout = p.layout, picture = p.picture,
        lines = lines, anchor = anchor, reached = p.reached })
end

-- References to a place in the book.

-- A reference as a plain table from its fields, or nil without a page or
-- xpointer to go to.
function Book.ref(t)
    if type(t) ~= "table" then
        return nil
    end
    local page = tonumber(t.page)
    local xp = str(t.xp)
    if not page and not xp then
        return nil
    end
    local label = t.label
    return {
        file = str(t.file),
        id = str(t.id),
        title = str(t.title),
        page = page and math.floor(page) or nil,
        label = (type(label) == "string" or type(label) == "number") and str(tostring(label)) or nil,
        xp = xp,
        chapter = type(t.chapter) == "string" and t.chapter or "",
    }
end

-- The reference an element carries, or nil.
function Book.ref_of(el)
    local data = type(el) == "table" and el.customData
    if type(data) ~= "table" then
        return nil
    end
    return Book.ref(data.kobodraw_ref)
end

-- The reference ready to go into customData.
function Book.encode_ref(ref)
    return codec.object({
        file = ref.file, id = ref.id, title = ref.title, page = ref.page, label = ref.label, xp = ref.xp,
        chapter = ref.chapter or "",
    })
end

-- The page as the book names it: its own label, else the number.
local function page_name(ref)
    return ref.label or ref.page
end

-- "Ch. title, p. 41", or "p. 41" without a chapter, with long chapter
-- titles shortened; the book's own page label where there is one.
function Book.label(ref)
    local page = page_name(ref) and ("p. " .. page_name(ref)) or ""
    local chapter = Book.short(ref.chapter, Book.CHAPTER_CHARS)
    if chapter == "" then
        return page
    end
    if page == "" then
        return "Ch. " .. chapter
    end
    return "Ch. " .. chapter .. ", " .. page
end

-- The text of the button that goes to a reference.
function Book.goto_text(ref)
    if page_name(ref) then
        return "Go to p. " .. page_name(ref)
    end
    return "Go to this place"
end

-- The page stamp for an element that starts at the canvas box `box`
-- { x1, y1, x2, y2 }: a small grey text element just above it.
function Book.stamp(id, ref, box, seed, now_ms)
    local el = Excalidraw.text(id, Book.STAMP_COLOR, box[1], 0, Book.label(ref), Book.STAMP_SIZE, seed, now_ms)
    el.y = box[2] - el.height - Book.STAMP_GAP
    el.customData = codec.object({ kobodraw = true, kobodraw_ref = Book.encode_ref(ref) })
    return el
end

return Book
