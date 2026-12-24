--[[
The reader side of book notes: what the open book is, where the reader is
in it, and going back to a place in a book, in the open reader or by
opening the book.

Everything here needs KOReader's reader (ReaderUI). The pure parts live in
book.lua.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local Book = require("kobodraw.book")
local Cards = require("kobodraw.cards")

local BookUI = {}

-- The note KOReader shows on a highlight that has a drawing, so the reader
-- can see it has one, in the language KOReader shows. A tap on such a
-- highlight offers the drawing. MARK_TEXT is the untranslated text.
BookUI.MARK_TEXT = "Drawing in Draw"
BookUI.MARK = _(BookUI.MARK_TEXT)
-- The field of the annotation that says it has a drawing, whatever
-- language its note was written in. KOReader keeps the annotation table
-- as it is in the book's settings.
BookUI.MARK_FIELD = "kobodraw_drawing"

local function tell(text)
    UIManager:show(InfoMessage:new{ text = text })
end

-- The file name of a path without folder and extension.
local function base_name(path)
    local name = tostring(path or ""):match("([^/]+)$") or ""
    return (name:gsub("%.[^.]*$", ""))
end

-- A title that has something to show, or nil: KOReader keeps a title of
-- only white space as it is.
local function title_text(v)
    return type(v) == "string" and v:find("%S") and v or nil
end

-- The book a reader shows as a book block (book.lua), or nil when the
-- reader has no document. Reads doc_props, so call it once the reader is
-- ready (ReaderReady) or later.
function BookUI.book_of(ui)
    local doc = ui and ui.document
    if not (doc and doc.file) then
        return nil
    end
    local props = ui.doc_props or {}
    local title = title_text(props.title) or title_text(props.display_title) or base_name(doc.file)
    local id = ui.doc_settings and ui.doc_settings:readSetting("partial_md5_checksum")
    -- doc_props has only what KOReader's Book information shows; the
    -- identifiers are in what it stores of the document.
    local stored = ui.doc_settings and ui.doc_settings:readSetting("doc_props")
    local link = type(stored) == "table" and Book.web_link(stored.identifiers) or nil
    return Book.block{ title = title, authors = props.authors, file = doc.file, id = id, link = link }
end

-- The title of the chapter at a page number or xpointer, or "".
function BookUI.chapter(ui, where)
    if not ui.toc then
        return ""
    end
    local ok, title = pcall(ui.toc.getTocTitleByPage, ui.toc, where)
    return ok and type(title) == "string" and title or ""
end

-- The place in the book the reader shows: page number, chapter title and,
-- for a reflowable book, the xpointer of the top of the page.
-- The book's own label of page `page` (KOReader's reference page labels,
-- or the page in its flow when the book hides some flows), or nil when
-- the book has none, as KOReader's annotation list shows it. `where` is
-- the xpointer in a reflowable book, else nil.
local function page_label(ui, where, page)
    local annotation = ui.annotation
    if not (page and annotation and annotation.getPageRef) then
        return nil
    end
    local ok, label = pcall(annotation.getPageRef, annotation, where or page, page)
    return ok and label or nil
end

function BookUI.here(ui, book)
    local xp
    if ui.rolling then
        xp = ui.document:getXPointer()
    end
    local page = ui:getCurrentPage()
    return Book.ref{ file = book.file, id = book.id, title = book.title, page = page, xp = xp,
        label = page_label(ui, xp, page), chapter = BookUI.chapter(ui, xp or page) }
end

-- The place of page `page` of a page based book, which in scroll mode
-- need not be the page the reader counts as shown.
function BookUI.page_ref(ui, book, page)
    return Book.ref{ file = book.file, id = book.id, title = book.title, page = page,
        label = page_label(ui, nil, page), chapter = BookUI.chapter(ui, page) }
end

-- Highlights.

local function xy(p)
    if type(p) == "table" then
        return { x = p.x, y = p.y }
    end
    return p
end

-- The link of a card to a KOReader annotation (cards.lua).
function BookUI.item_link(ui, item)
    if ui.paging then
        return Cards.link{ datetime = item.datetime, page = item.page, pos0 = xy(item.pos0), pos1 = xy(item.pos1),
            boxes = item.pboxes }
    end
    return Cards.link{ datetime = item.datetime, page = item.page, pos0 = item.pos0, pos1 = item.pos1 }
end

-- The highlight of a page based book on page `page` whose text has the
-- boxes `boxes` (KOReader's pboxes), or nil.
local function highlight_with_boxes(ui, page, boxes)
    local annotations = ui.annotation and ui.annotation.annotations
    if not (annotations and page and boxes) then
        return nil
    end
    for __, item in ipairs(annotations) do
        if item.page == page and Cards.same_boxes(item.pboxes, boxes) then
            return item
        end
    end
    return nil
end

-- The links a text selection can have to a card: its own positions and,
-- in a reflowable book, the positions KOReader's Highlight would save
-- (extended to the sentence segment). In a page based book the positions
-- are where the finger went down and up, so the same words selected again
-- have others: there the link carries the word boxes, which a card keeps
-- too, and the highlight of the same words on that page, when there is
-- one, gives its link as well (for cards made before they kept boxes).
function BookUI.selection_links(ui, sel)
    if ui.paging then
        local page = type(sel.pos0) == "table" and sel.pos0.page or nil
        local out = { Cards.link{ page = page, pos0 = xy(sel.pos0), pos1 = xy(sel.pos1), boxes = sel.pboxes } }
        local item = highlight_with_boxes(ui, page, sel.pboxes)
        if item then
            out[2] = BookUI.item_link(ui, item)
        end
        return out
    end
    local out = { Cards.link{ pos0 = sel.pos0, pos1 = sel.pos1 } }
    local ok, ext = pcall(ui.document.extendXPointersToSentenceSegment, ui.document, sel.pos0, sel.pos1)
    if ok and type(ext) == "table" and ext.pos0 and ext.pos1 then
        out[2] = Cards.link{ pos0 = ext.pos0, pos1 = ext.pos1 }
    end
    return out
end

-- The card of a text selection among `cards`, or nil.
function BookUI.card_for_selection(ui, cards, sel)
    for _, link in ipairs(BookUI.selection_links(ui, sel)) do
        local card = Cards.find_link(cards, link)
        if card then
            return card
        end
    end
    return nil
end

-- The place of an annotation in the book.
function BookUI.item_ref(ui, book, item)
    local xp = not ui.paging and type(item.pos0) == "string" and item.pos0 or nil
    local page = tonumber(item.pageno) or (type(item.page) == "number" and item.page) or nil
    -- KOReader keeps the label of a highlight's page as pageref.
    return Book.ref{ file = book.file, id = book.id, title = book.title, page = page, xp = xp,
        label = item.pageref or page_label(ui, xp, page),
        chapter = type(item.chapter) == "string" and item.chapter or "" }
end

-- Marks a highlight as having a drawing: the field MARK_FIELD, and the
-- note that says so, the way KOReader's own note editor does: the counts
-- of highlights and notes follow, and a PDF gets the note written into it
-- when KOReader writes highlights there. A highlight that has a note
-- already keeps it and gets the field only.
function BookUI.mark_drawing(ui, item)
    item[BookUI.MARK_FIELD] = true
    if item.note then
        return
    end
    item.note = BookUI.MARK
    ui:handleEvent(Event:new("AnnotationsModified", { item, nb_highlights_added = -1, nb_notes_added = 1 }))
    if ui.highlight and ui.highlight.writePdfAnnotation then
        ui.highlight:writePdfAnnotation("content", item, BookUI.MARK)
    end
end

-- True when an annotation is marked as having a drawing: by the field,
-- or by its note in English or in the language KOReader shows now (marks
-- made before the field).
function BookUI.is_marked(item)
    if type(item) ~= "table" then
        return false
    end
    if item[BookUI.MARK_FIELD] == true then
        return true
    end
    local note = item.note
    return type(note) == "string"
        and (note:find(BookUI.MARK_TEXT, 1, true) ~= nil or note:find(BookUI.MARK, 1, true) ~= nil)
end

-- Pictures of the page.

-- A copy of what the screen shows now, the size of the screen. Copying
-- through blitFrom undoes the software night mode inversion, so the
-- copy holds the page as it is by day. The caller frees it.
function BookUI.page_picture()
    local screen = Device.screen
    local w, h = screen:getWidth(), screen:getHeight()
    local bb = Blitbuffer.new(w, h, screen.bb:getType())
    bb:blitFrom(screen.bb, 0, 0, 0, 0, w, h)
    return bb
end

-- The PNG bytes of the part `r` ({ x, y, w, h }) of a picture made by
-- page_picture, written through a file in `dir`. Returns the bytes, or
-- nil and why not.
function BookUI.png_of(bb, r, dir)
    local part = Blitbuffer.new(r.w, r.h, bb:getType())
    part:blitFrom(bb, 0, 0, r.x, r.y, r.w, r.h)
    local data, err = BookUI.png_bytes(part, dir)
    part:free()
    return data, err
end

-- The PNG bytes of a whole BlitBuffer, written through a file in `dir`.
-- Returns the bytes, or nil and why not. Whatever KOReader shows on the
-- screen (a copy of the screen, a page or a picture of the book) has its
-- colours in the screen's own order.
function BookUI.png_bytes(bb, dir)
    local path = dir .. "/.page-" .. tostring(os.time()) .. ".png"
    local ok, err = pcall(bb.writePNG, bb, path, Device:hasBGRFrameBuffer())
    local f = ok and io.open(path, "rb")
    local data = f and f:read("*a")
    if f then
        f:close()
    end
    os.remove(path)
    if not data or data == "" then
        return nil, tostring(err or "could not write the picture")
    end
    return data
end

-- True when the reader shows the book a reference points into.
local function shows(reader, ref)
    local doc = reader and reader.document
    if not doc then
        return false
    end
    if doc.file == ref.file then
        return true
    end
    local md5 = ref.id and reader.doc_settings and reader.doc_settings:readSetting("partial_md5_checksum")
    return md5 ~= nil and md5 == ref.id
end

-- Moves a reader to a reference. The place left is put on KOReader's
-- location stack first, so its Back goes there again.
local function move(reader, ref)
    if reader.link and reader.link.addCurrentLocationToStack then
        reader.link:addCurrentLocationToStack()
    end
    if reader.rolling and ref.xp then
        reader:handleEvent(Event:new("GotoXPointer", ref.xp, ref.xp))
    elseif ref.page then
        reader:handleEvent(Event:new("GotoPage", ref.page))
    end
end

local function is_file(path)
    return path ~= nil and lfs.attributes(path, "mode") == "file"
end

-- The file of the book a reference points into: the one it names or,
-- when that is gone, the file of `book` (the book block of the note it
-- is in, brought up to date when the book is opened from a new place)
-- when that is the same book. nil when neither is there.
local function file_of(ref, book)
    if is_file(ref.file) then
        return ref.file
    end
    if book and Book.same(ref, book) and is_file(book.file) then
        return book.file
    end
    return nil
end

-- Runs fn(reader) with the reader showing the book a reference points
-- into: at once when it shows that book, otherwise once the book opened
-- there, from where `book` (the note's book block, or nil) says it is now
-- when it was moved; before_open() runs just before a book is opened.
-- Returns false, and does nothing, when the file is gone.
function BookUI.in_reader(ref, book, fn, before_open)
    local ReaderUI = require("apps/reader/readerui")
    local reader = ReaderUI.instance
    if shows(reader, ref) then
        fn(reader)
        return true
    end
    local file = file_of(ref, book)
    if not file then
        return false
    end
    logger.info("kobodraw: opening", file)
    if before_open then
        before_open()
    end
    if reader then
        reader:switchDocument(file, false, fn)
    else
        ReaderUI:showReader(file, nil, nil, nil, fn)
    end
    return true
end

-- Goes to a place in a book (in_reader). Says so when the file is gone.
function BookUI.go_to(ref, book)
    if not BookUI.in_reader(ref, book, function(reader) move(reader, ref) end) then
        tell(T(_("The book is not on the tablet at its old place any more:\n%1"), ref.file or ref.title or "?"))
    end
end

return BookUI
