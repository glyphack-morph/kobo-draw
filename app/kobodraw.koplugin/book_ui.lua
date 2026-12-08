--[[
The reader side of book notes: what the open book is, where the reader is
in it, and going back to a place in a book, in the open reader or by
opening the book.

Everything here needs KOReader's reader (ReaderUI). The pure parts live in
book.lua.
]]

local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local Book = require("kobodraw.book")

local BookUI = {}

local function tell(text)
    UIManager:show(InfoMessage:new{ text = text })
end

-- The file name of a path without folder and extension.
local function base_name(path)
    local name = tostring(path or ""):match("([^/]+)$") or ""
    return name:gsub("%.[^.]*$", "")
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
    local title = props.title
    if type(title) ~= "string" or title == "" then
        title = props.display_title
    end
    if type(title) ~= "string" or title == "" then
        title = base_name(doc.file)
    end
    local id = ui.doc_settings and ui.doc_settings:readSetting("partial_md5_checksum")
    return Book.block{ title = title, authors = props.authors, file = doc.file, id = id }
end

-- The place in the book the reader shows: page number, chapter title and,
-- for a reflowable book, the xpointer of the top of the page.
function BookUI.here(ui, book)
    local xp
    if ui.rolling then
        xp = ui.document:getXPointer()
    end
    local page = ui:getCurrentPage()
    local chapter = ""
    if ui.toc then
        local ok, title = pcall(ui.toc.getTocTitleByPage, ui.toc, xp or page)
        chapter = ok and type(title) == "string" and title or ""
    end
    return Book.ref{ file = book.file, id = book.id, title = book.title, page = page, xp = xp, chapter = chapter }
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

-- Goes to a place in a book: in the reader when it shows that book,
-- otherwise by opening the book there. Says so when the file is gone.
function BookUI.go_to(ref)
    local ReaderUI = require("apps/reader/readerui")
    local reader = ReaderUI.instance
    if shows(reader, ref) then
        move(reader, ref)
        return
    end
    if not (ref.file and lfs.attributes(ref.file, "mode") == "file") then
        tell(T(_("The book is not on the tablet at its old place any more:\n%1"), ref.file or ref.title or "?"))
        return
    end
    logger.info("kobodraw: opening", ref.file, "to go to page", ref.page)
    local after = function(opened) move(opened, ref) end
    if reader then
        reader:switchDocument(ref.file, false, after)
        return
    end
    ReaderUI:showReader(ref.file, nil, nil, nil, after)
end

return BookUI
