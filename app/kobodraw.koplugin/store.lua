--[[
Notes on disk: one Excalidraw document per note at <dir>/<id>.excalidraw.
The bytes of a note's pictures live next to it as
<dir>/<id>.files/<file id>.png or .jpg; the document's files map holds only
their metadata. The picture of the page of a page note of a flowing book
lies there too, as the file its page block names (page.picture), which
no element shows. A picture larger than the screen may also have a stored
copy there, <file id>.copy (stored_copy.lua): it is only for drawing on
this tablet, so nothing here that reads, lists, sends or exports pictures
ever returns it, and it goes when its picture or note goes.
Writes go to a temporary file first and are then renamed over the old file,
so a crash never leaves half a note. Directory listing and folder creation
are passed in, so this module runs both inside KOReader and under plain
luajit.

While a note is open and the owner writes, the timed autosave does not write
the whole file again: it appends what changed to a file of changes,
<dir>/<id>.excalidraw.changes (save_changes, changes.lua). Every other save
writes the note file whole and only then removes that file (save), so
whenever another program can see a note (closed, sleep, USB mode, power off,
KOReader ended) its file is whole and alone. Only a crash or an empty
battery leaves a file of changes: load() puts it into the note file, and
load_index, which main.lua calls when KOReader starts, does that for every
note that has one. So nothing else knows of it.

A note file that cannot be loaded (cut short, damaged, saved by a newer
Draw, or not readable at all) is never written over, renamed over or
deleted here, except by delete(): list() returns it apart with its last
known name and why it cannot be read, a new note never takes its id, and
nothing saves a note that did not load.

A deleted note moves to a second Store in a folder of this one
(move, deleted_notes.lua); delete() is for good.
]]

local Book = require("kobodraw.book")
local Changes = require("kobodraw.changes")
local DocJson = require("kobodraw.docjson")
local Excalidraw = require("kobodraw.excalidraw")
local ImageFiles = require("kobodraw.image_files")
local Ink = require("kobodraw.ink")
local codec = require("kobodraw.jsoncodec")

-- KOReader's fsync helpers; absent under plain luajit, where writes simply
-- skip the sync.
local has_ffi_util, ffi_util = pcall(require, "ffi/util")
if not has_ffi_util or type(ffi_util) ~= "table" then
    ffi_util = {}
end

local Store = {}
Store.__index = Store

Store.EXT = ".excalidraw"
Store.INDEX = ".index.json"
-- What the name of a note's file of changes has after that of its file.
Store.CHANGES = ".changes"
-- The most bytes a file of changes gets before the note is written whole.
Store.CHANGES_MAX = 1024 * 1024
-- Extension of a picture's stored copy in the note's picture folder.
Store.COPY_EXT = "copy"

-- opts: dir (notes folder), list_dir (function(dir) returning a list of file
-- names), make_dir (function(dir)), clock (unix ms, for new elements),
-- modified (function(path) returning the file's modification time, or
-- nil; optional, without it a file counts as changed only by its size).
function Store.new(opts)
    local self = setmetatable({
        dir = opts.dir,
        list_dir = opts.list_dir,
        make_dir = opts.make_dir,
        clock = opts.clock,
        modified = opts.modified,
        summaries = nil,
        -- Note files that did not load, by id: { size, modified, error,
        -- kind }, so listing again does not decode them again while they
        -- stay as they were (unchanged).
        bad_files = {},
        -- Ids handed to notes not written yet (new_page), so no other new
        -- note takes them; an id leaves once its note is on disk.
        reserved = {},
        -- True while the index knows every note file (_look).
        listed = false,
        -- The notes deleted here (deleted_notes.lua), which sets it; nil
        -- for a store without a Recently deleted.
        deleted = nil,
    }, Store)
    if self.make_dir then
        self.make_dir(self.dir)
    end
    return self
end

function Store:path(id)
    return self.dir .. "/" .. id .. Store.EXT
end

function Store:changes_path(id)
    return self:path(id) .. Store.CHANGES
end

-- Where 0.14.0 book.10 and before kept the picture of the page of a page
-- note of a flowing book: beside the note. fill_page moves it into
-- the note's pictures folder.
function Store:old_page_picture(id)
    return self.dir .. "/" .. id .. ".page.png"
end

-- The errno io.open gives for a file that is not there.
local ENOENT = 2

-- The bytes of a file, or nil, the error and its errno.
local function read_file(path)
    local f, err, code = io.open(path, "rb")
    if not f then
        return nil, err, code
    end
    local data, rerr = f:read("*a")
    f:close()
    if not data then
        return nil, rerr
    end
    return data
end

local function file_size(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local size = f:seek("end")
    f:close()
    return size
end

-- Syncs the folder of the file `path`, whose name is new or gone there.
local function sync_folder(path)
    if ffi_util.fsyncDirectory then
        pcall(ffi_util.fsyncDirectory, path)
    end
end

-- Writes `data` to a file opened with `mode` and syncs it to storage. A full
-- disk may only show when the buffered bytes go out, so the write, the
-- flush and the close must all succeed.
local function write_file(path, mode, data)
    local f, err = io.open(path, mode)
    if not f then
        return false, err
    end
    local ok, werr = f:write(data)
    if ok then
        ok, werr = f:flush()
    end
    if ok and ffi_util.fsyncOpenedFile then
        pcall(ffi_util.fsyncOpenedFile, f)
    end
    local closed, cerr = f:close()
    if not (ok and closed) then
        return false, werr or cerr
    end
    return true
end

-- Writes `data` to `path` through a temporary file and a rename. The file
-- is synced to storage before the rename and the folder after it, so a
-- power loss leaves either the old or the new note, never a broken one: a
-- file that was cut off never takes the place of the whole note.
function Store.write_atomic(path, data)
    local tmp = path .. ".tmp"
    local ok, err = write_file(tmp, "wb", data)
    if not ok then
        os.remove(tmp)
        return false, err
    end
    local renamed, rerr = os.rename(tmp, path)
    if not renamed then
        os.remove(tmp)
        return false, rerr
    end
    sync_folder(path)
    return true
end

-- Pictures.

-- The folder holding a note's pictures.
function Store:files_dir(id)
    return self.dir .. "/" .. id .. ".files"
end

-- Path of a stored picture of a note and its extension, or nil.
function Store:file_path(id, file_id)
    if not Ink.valid_file_id(file_id) then
        return nil
    end
    for _, ext in ipairs({ "png", "jpg" }) do
        local path = self:files_dir(id) .. "/" .. file_id .. "." .. ext
        local f = io.open(path, "rb")
        if f then
            f:close()
            return path, ext
        end
    end
    return nil
end

-- The size in bytes of a stored picture of a note, or nil.
function Store:file_size(id, file_id)
    local path = self:file_path(id, file_id)
    local f = path and io.open(path, "rb")
    if not f then
        return nil
    end
    local size = f:seek("end")
    f:close()
    return size
end

function Store:has_file(id, file_id)
    return self:file_path(id, file_id) ~= nil
end

-- Path of the stored copy of a picture of a note (it may not exist), or
-- nil for a bad file id.
function Store:copy_path(id, file_id)
    if not Ink.valid_file_id(file_id) then
        return nil
    end
    return self:files_dir(id) .. "/" .. file_id .. "." .. Store.COPY_EXT
end

-- The bytes of a stored picture and its MIME type, or nil.
function Store:read_file(id, file_id)
    local path, ext = self:file_path(id, file_id)
    local data = path and read_file(path)
    if not data then
        return nil
    end
    return data, ext == "png" and ImageFiles.PNG or ImageFiles.JPEG
end

-- Stores the bytes of a picture of a note, once: a picture that is already
-- there is kept. Returns the MIME type, width and height, or nil and why
-- not.
function Store:write_file(id, file_id, data)
    if not Ink.valid_file_id(file_id) then
        return nil, "bad file id"
    end
    local mime, ext, w, h = ImageFiles.check(data)
    if not mime then
        return nil, ext
    end
    if not self:has_file(id, file_id) then
        if self.make_dir then
            self.make_dir(self:files_dir(id))
        end
        local ok, err = Store.write_atomic(self:files_dir(id) .. "/" .. file_id .. "." .. ext, data)
        if not ok then
            return nil, err
        end
    end
    return mime, w, h
end

-- The files the plugin keeps in a note's picture folder: pictures, their
-- stored copies and the temporary files of a write that never finished,
-- as a list of { name, file_id, kind = "picture", "copy" or "temp" }.
function Store:folder_files(id)
    local out = {}
    if not self.list_dir then
        return out
    end
    for _, name in ipairs(self.list_dir(self:files_dir(id))) do
        local file_id, ext = name:match("^([%w_%-]+)%.(%a+)$")
        local kind
        if file_id and (ext == "png" or ext == "jpg") then
            kind = "picture"
        elseif file_id and ext == Store.COPY_EXT then
            kind = "copy"
        else
            file_id, ext = name:match("^([%w_%-]+)%.(%a+)%.tmp$")
            if file_id and (ext == "png" or ext == "jpg" or ext == Store.COPY_EXT) then
                kind = "temp"
            end
        end
        if kind then
            out[#out + 1] = { name = name, file_id = file_id, kind = kind }
        end
    end
    return out
end

-- The picture of the page of a page note of a flowing book (page_notes.lua)
-- that is on disk: the file its page block names, else the one kept beside
-- the note by 0.14.0 book.10 and before. Its path, or nil.
function Store:page_picture(note)
    local page = note.page
    local path = page and page.picture and self:file_path(note.id, page.picture)
    if path then
        return path
    end
    path = self:old_page_picture(note.id)
    return file_size(path) and path or nil
end

-- Gives the page note `note` of a flowing book, which loaded from disk,
-- what its page block lacks of `add`, in one save: add.anchor (where the
-- page is in the text, Book.anchor), once, and add.picture = { id, write,
-- lines } what shows its page, once: unless its page block has lines or
-- names a picture that is on disk, it gets the lines of its page (Book.lines)
-- when lines() (optional) gives any and it never had a picture; else the one
-- 0.14.0 book.10 and before kept beside the note is moved into its pictures
-- folder, or else write(path) writes it there, as the picture `id` (a new
-- id, ImageFiles.new_id). add.words: the caller
-- gave elements their words (word_anchor.lua), so the note is saved also
-- when the page block lacks nothing; words alone are no change of the
-- note, which keeps its updated time then: they reach the hub the next
-- time the whole note goes there, and the hub has no use for them. The
-- page block then
-- names what it got and the note is saved with `now` as its updated
-- time, or a later one when it was changed in this second already (the hub
-- tells notes apart by it), a change like any other: the hub gets the note and asks for the
-- picture's bytes. Nothing the page block has is replaced. Returns true
-- when the note changed, false when it lacked nothing of `add` or is no
-- page note of a flowing book, nil when nothing could be added; why
-- the picture or the save failed (an anchor is still added when only the
-- picture failed); and true when the hub has to hear of the change.
function Store:fill_page(note, add, now)
    local page = note.page
    if not (page and page.layout) then
        return false
    end
    local anchor = not page.anchor and Book.anchor(add.anchor) or nil
    local picture = add.picture
    if picture and (not Ink.valid_file_id(picture.id) or page.lines
            or (page.picture and self:has_file(note.id, page.picture))) then
        picture = nil
    end
    if not (anchor or picture or add.words) then
        return false
    end
    local lines
    if picture and picture.lines and not page.picture and not file_size(self:old_page_picture(note.id)) then
        lines = Book.lines(picture.lines())
        picture = not lines and picture or nil
    end
    local path, old, moved, failed
    if picture then
        if self.make_dir then
            self.make_dir(self:files_dir(note.id))
        end
        path = self:files_dir(note.id) .. "/" .. picture.id .. ".png"
        old = self:old_page_picture(note.id)
        moved = file_size(old) ~= nil
        local ok, err
        if moved then
            ok, err = os.rename(old, path)
        else
            ok, err = picture.write(path)
        end
        if not ok then
            picture, failed = nil, err
            if not (anchor or add.words) then
                return nil, failed
            end
        end
    end
    local had_picture, had_anchor, updated = page.picture, page.anchor, note.updated
    page.picture = picture and picture.id or had_picture
    page.anchor = anchor or had_anchor
    page.lines = lines or page.lines
    local more = anchor ~= nil or picture ~= nil or lines ~= nil
    if more then
        note:touch(math.max(now, note.updated + 1))
    end
    local ok, err = self:save(note)
    if not ok then
        page.picture, page.anchor, note.updated = had_picture, had_anchor, updated
        page.lines = not lines and page.lines or nil
        if picture and moved then
            os.rename(path, old)
        elseif picture then
            os.remove(path)
        end
        return nil, err
    end
    return true, failed, more
end

-- Deletes the stored pictures no element of the note shows, with their
-- stored copies and metadata, and what an interrupted write left. The
-- file of a picture element the tablet cannot read stays (Note:file_ids
-- with_unread), as does the picture of its page (page.picture). Run when
-- a note is opened, before any undo history exists that could bring an
-- element back; never while the note is open.
function Store:prune_files(note)
    local keep = {}
    for _, file_id in ipairs(note:file_ids(true)) do
        keep[file_id] = true
    end
    if note.page and note.page.picture then
        keep[note.page.picture] = true
    end
    for _, f in ipairs(self:folder_files(note.id)) do
        if f.kind == "temp" or not keep[f.file_id] then
            os.remove(self:files_dir(note.id) .. "/" .. f.name)
        end
    end
    for file_id in pairs(note.files) do
        if not keep[file_id] then
            note.files[file_id] = nil
        end
    end
end

-- Pictures a note shows whose bytes are not stored: a list of file ids.
function Store:missing_files(id, file_ids)
    local out = {}
    for _, file_id in ipairs(file_ids or {}) do
        if Ink.valid_file_id(file_id) and not self:has_file(id, file_id) then
            out[#out + 1] = file_id
        end
    end
    return out
end

-- The note as a stand-alone Excalidraw document: its pictures' bytes go
-- into the files map as data URLs, so excalidraw.com shows them, also
-- those of picture elements the tablet cannot read, which the document
-- holds as the note's file does. Pictures whose bytes the tablet lacks
-- are left out of the map. Returns the JSON text and the note, or nil and
-- an error.
function Store:export_document(id)
    local note, err = self:load(id)
    if not note then
        return nil, err
    end
    local t = note:to_table()
    local files = {}
    for _, file_id in ipairs(note:file_ids(true)) do
        local data, mime = self:read_file(id, file_id)
        if data then
            local meta = note.files[file_id] or ImageFiles.meta(file_id, mime, note.clock())
            files[file_id] = codec.object({
                mimeType = mime,
                id = file_id,
                dataURL = ImageFiles.data_url(mime, data),
                created = meta.created,
                lastRetrieved = meta.lastRetrieved or meta.created,
            })
        end
    end
    t.files = codec.object(files)
    return DocJson.encode(t), note
end

-- How many file names Export tries for one note.
Store.EXPORT_TRIES = 100

-- Writes note `id` as a document of its own (export_document) into the
-- folder `dir`, named after the note (Excalidraw.safe_name):
-- <name>.excalidraw, else <name> (2).excalidraw and so on. A file there
-- is written over only when it holds this note's own earlier export (its
-- kobodraw.id), so two notes of one name never share a file and nothing
-- else in the folder is lost. Returns the path, or nil and an error.
function Store:export(id, dir)
    local raw, note = self:export_document(id)
    if not raw then
        return nil, note
    end
    local base = dir .. "/" .. Excalidraw.safe_name(note.name)
    for n = 1, Store.EXPORT_TRIES do
        local path = base .. (n > 1 and " (" .. n .. ")" or "") .. Store.EXT
        local data, __, code = read_file(path)
        local t = data and codec.decode(data)
        if code == ENOENT or (type(t) == "table" and type(t.kobodraw) == "table" and t.kobodraw.id == id) then
            local ok, err = Store.write_atomic(path, raw)
            if not ok then
                return nil, err
            end
            return path
        end
    end
    return nil, "no free file name"
end

-- Loads a note by id. What a crash left in its file of changes is part of it
-- and goes into the note file at once. Returns the note, or nil, an error
-- and what kind of failure it is (Messages.note_unreadable says it to the
-- owner):
--   missing  there is no such file
--   open     the file is there but cannot be opened or read
--   empty    the file is empty
--   json     the file is no complete JSON: cut short or damaged
--   format   saved by a newer Draw, in a note format this one does not know
--   invalid  JSON, but no note of this plugin
-- With `book`, the book open in the reader that the note belongs to, the
-- note gets the book's link: one made before links were kept, or before
-- the book had one, has it from its next save on.
function Store:load(id, book)
    local data, rerr, code = read_file(self:path(id))
    if not data then
        if code == ENOENT then
            return nil, "not found", "missing"
        end
        return nil, tostring(rerr), "open"
    end
    if data == "" then
        return nil, "empty file", "empty"
    end
    local t, err = codec.decode(data)
    if not t then
        return nil, tostring(err), "json"
    end
    local lines, lerr = self:_changes(id)
    if not lines then
        return nil, tostring(lerr), "open"
    end
    local last = lines[#lines]
    if type(t) == "table" and t.type == "excalidraw" and t.kobodraw == nil then
        self:load_index()
        t.kobodraw = Ink.block_of(id, self.summaries[id]) or last and last.kobodraw
    end
    local note, derr = Ink.note_from_table(t, self.clock)
    if note and last then
        note, derr = Changes.fold(note, t, lines, self.clock)
    end
    if not note then
        local meta = type(t) == "table" and t.kobodraw
        local format = type(meta) == "table" and tonumber(meta.format)
        return nil, tostring(derr), (format and format > Ink.FORMAT) and "format" or "invalid"
    end
    note.id = id
    if note.book and book and book.link then
        note.book.link = book.link
    end
    if last then
        self:save(note)
    else
        note.saved = Changes.saved(note, note:sum())
    end
    return note
end

-- The lines of the file of changes of note `id` as documents, the oldest
-- first; none when there is no such file. A line that a power cut left
-- unfinished, which only the last can be, is left out. nil and an error when
-- the file cannot be read.
function Store:_changes(id)
    local data, err, code = read_file(self:changes_path(id))
    if not data and code ~= ENOENT then
        return nil, err
    end
    local out = {}
    for line in (data or ""):gmatch("[^\n]+") do
        local t = codec.decode(line)
        if type(t) == "table" and type(t.changes) == "table" then
            out[#out + 1] = t
        end
    end
    return out
end

-- The bytes of a note's file, as another program reads them: of an open note
-- without its file of changes.
function Store:read_raw(id)
    return read_file(self:path(id))
end

function Store:encode(note)
    return DocJson.encode(note:to_table())
end

-- Writes the note whole and its index entry, and removes its file of
-- changes. The first save of a note made by new_page never writes over a
-- file that took its id meanwhile from outside Draw. on_save(note), when
-- the owner of the store set it, hears of every note written.
function Store:save(note)
    if self.reserved[note.id] and self:exists(note.id) then
        return false, "note id taken"
    end
    if self.make_dir then
        self.make_dir(self.dir)
    end
    local data = self:encode(note)
    local ok, err = Store.write_atomic(self:path(note.id), data)
    if ok then
        self.reserved[note.id] = nil
        local s = note:summary()
        note.saved = Changes.saved(note, s.sum)
        if os.remove(self:changes_path(note.id)) then
            sync_folder(self:path(note.id))
        end
        -- Before the index is read the first listing finds the note on disk.
        if self.summaries then
            s.size = #data
            s.modified = self.modified and self.modified(self:path(note.id))
            self.summaries[note.id] = s
            self.index_dirty = true
        end
    end
    if ok and self.on_save then
        self.on_save(note)
    end
    return ok, err
end

-- Saves an open note while the owner writes: appends what changed since its
-- last save to its file of changes. Writes it whole (save) when that file
-- would pass CHANGES_MAX or is not as this note left it (a write that
-- failed halfway), and when the note file is not there. The index
-- entry stays as it is: who asks about an open note asks the note.
function Store:save_changes(note)
    local saved, path = note.saved, self:changes_path(note.id)
    if saved and self:exists(note.id) and (file_size(path) or 0) == saved.bytes then
        local t = note:to_table()
        local list = t.elements
        t.elements, t.changes = Changes.since(saved, list)
        local line = DocJson.encode(t) .. "\n"
        if saved.bytes + #line <= Store.CHANGES_MAX and write_file(path, "ab", line) then
            if saved.bytes == 0 then
                sync_folder(path)
            end
            Changes.remember(saved, list)
            saved.bytes = saved.bytes + #line
            if self.on_save then
                self.on_save(note)
            end
            return true
        end
    end
    return self:save(note)
end

-- Folds a decoded document from the hub into the stored note with the same
-- id and saves it when that changed anything (apply_remote). Returns true
-- when it saved.
function Store:merge_document(doc)
    local meta = type(doc) == "table" and doc.kobodraw
    if type(meta) ~= "table" or type(meta.id) ~= "string" then
        return false
    end
    return self:apply_remote(meta.id, { { t = "note", note = doc } }) ~= nil
end

-- Applies changes the hub sent for a note that is not open, one load and at
-- most one save for all of them, with Note:apply_remote as for an open
-- note: what the tablet has and the hub had not seen stays. The hub only
-- changes notes the tablet has: for a note that is not here, or a file
-- that does not load, nothing is made or written. Calls
-- on_hub_change(note) once it saved. Returns the note when it saved, else
-- nil.
function Store:apply_remote(id, msgs)
    if type(id) ~= "string" then
        return nil
    end
    local note = self:load(id)
    if not note then
        return nil
    end
    local changed = false
    local updated = note.updated
    for _, msg in ipairs(msgs) do
        if note:apply_remote(msg) then
            changed = true
        end
    end
    if not (changed or note.updated ~= updated) or self:save(note) ~= true then
        return nil
    end
    if self.on_hub_change then
        self.on_hub_change(note)
    end
    return note
end

-- Moves note `id` with its pictures into the store `to`, whose folder is
-- on the same disk, as it is: its file is not read, so one that does not
-- load moves too. A note there already is never written over. The file
-- goes first: it alone says where the note is, and after a power cut
-- move_parts brings the rest to it. Each folder is synced before the next
-- note, the one that got the file first, so its name is never in neither.
-- Returns true, or false and an error.
function Store:move(id, to)
    if to:exists(id) then
        return false, "note id taken"
    end
    self:load_index()
    to:load_index()
    if to.make_dir then
        to.make_dir(to.dir)
    end
    local ok, err = os.rename(self:path(id), to:path(id))
    if not ok then
        return false, err
    end
    self:move_parts(id, to)
    if ffi_util.fsyncDirectory then
        pcall(ffi_util.fsyncDirectory, to.dir)
        pcall(ffi_util.fsyncDirectory, self.dir)
    end
    -- What the index knew goes along: the name of a note that does not load
    -- is known nowhere else.
    to.summaries[id], self.summaries[id] = self.summaries[id], nil
    to.index_dirty, self.index_dirty = true, true
    to.listed = false
    return true
end

-- Moves what belongs to note `id` beside its file, its pictures, the old
-- picture of its page and the file of changes of a note that does not load,
-- into the store `to`. A picture that is there already stays: the same file
-- id is the same picture.
function Store:move_parts(id, to)
    local function move(from, target)
        if file_size(target) then
            os.remove(from)
        else
            os.rename(from, target)
        end
    end
    move(self:old_page_picture(id), to:old_page_picture(id))
    move(self:changes_path(id), to:changes_path(id))
    local from, target = self:files_dir(id), to:files_dir(id)
    if os.rename(from, target) then
        return
    end
    -- There is no such folder here, or one there with pictures in it.
    for __, f in ipairs(self:folder_files(id)) do
        move(from .. "/" .. f.name, target .. "/" .. f.name)
    end
    os.remove(from)
end

-- Deletes a note for good, with its pictures, their stored copies and the
-- picture of its page.
function Store:delete(id)
    os.remove(self:old_page_picture(id))
    os.remove(self:changes_path(id))
    if self.summaries then
        self.summaries[id] = nil
        self.index_dirty = true
    end
    for __, f in ipairs(self:folder_files(id)) do
        os.remove(self:files_dir(id) .. "/" .. f.name)
    end
    os.remove(self:files_dir(id))
    return os.remove(self:path(id))
end

-- True when the note's file is there, also when it cannot be opened: only
-- a file that is not there at all counts as missing.
function Store:exists(id)
    local f, _, code = io.open(self:path(id), "rb")
    if not f then
        return code ~= ENOENT
    end
    f:close()
    return true
end

-- v when it is a whole number from 0, else nil.
local function count(v)
    return type(v) == "number" and v >= 0 and v < math.huge and v == math.floor(v) and v or nil
end

-- Loads the summary index kept next to the notes, once, after putting every
-- file of changes a crash left into its note file (load). A page note of a
-- flowing book whose entry is from before ink was tied to words has no
-- placed, loose and unplaced: unknown until its own layout shows again
-- (page_notes.lua), so the update costs no reading of every note.
function Store:load_index()
    if self.summaries then
        return
    end
    self.summaries = {}
    local data = read_file(self.dir .. "/" .. Store.INDEX)
    local t = data and codec.decode(data)
    for id, s in pairs(type(t) == "table" and t or {}) do
        if type(s) == "table" and type(id) == "string" then
            s.id = id
            -- An entry from before pictures has no files list, one from
            -- before page notes no empty, one from before the sync compared
            -- fingerprints no sum: such an entry keeps the last
            -- known name and book of a note that does not load, but the
            -- note is read again once (stale) to fill in what it lacks.
            if type(s.files) ~= "table" or type(s.empty) ~= "boolean" or type(s.sum) ~= "string" then
                s.files = type(s.files) == "table" and s.files or {}
                s.stale = true
            end
            if type(s.book) ~= "table" then
                s.book = nil
            end
            s.page = Book.page_number(s.page)
            if type(s.layout) ~= "string" then
                s.layout = nil
            end
            if not Ink.valid_file_id(s.picture) then
                s.picture = nil
            end
            s.lines = s.lines == true or nil
            s.anchor = Book.anchor({ from = s.anchor }) and s.anchor or nil
            s.anchor_to = Book.anchor({ from = s.anchor_to }) and s.anchor_to or nil
            s.placed, s.loose, s.unplaced = count(s.placed), count(s.loose), count(s.unplaced)
            s.written = count(s.written)
            if type(s.modified) ~= "number" then
                s.modified = nil
            end
            self.summaries[id] = s
        end
    end
    for _, name in ipairs(self.list_dir and self.list_dir(self.dir) or {}) do
        local id = name:match("^(.+)%.excalidraw%.changes$")
        if id then
            self:load(id)
        end
    end
end

function Store:_save_index()
    local t = {}
    for id, s in pairs(self.summaries) do
        t[id] = { name = s.name, created = s.created, updated = s.updated, size = s.size, modified = s.modified,
            files = codec.array(s.files or {}),
            book = s.book and codec.object({ id = s.book.id, file = s.book.file }) or nil,
            page = s.page, w = s.w, h = s.h, layout = s.layout, picture = s.picture, lines = s.lines, empty = s.empty,
            anchor = s.anchor, anchor_to = s.anchor_to, placed = s.placed, loose = s.loose,
            unplaced = s.unplaced, written = s.written, sum = s.sum }
    end
    if Store.write_atomic(self.dir .. "/" .. Store.INDEX, codec.encode(codec.object(t))) then
        self.index_dirty = false
    end
end

-- Writes the index when it changed: list() does, and the plugin when it
-- goes (main.lua), so what is on disk tells the book and page of each note
-- before another program writes over it (Ink.block_of).
function Store:save_index()
    if self.index_dirty then
        self:_save_index()
    end
end

-- The size and modification time of a note file, nil for what is not
-- known.
function Store:_stamp(id)
    local path = self:path(id)
    return file_size(path), self.modified and self.modified(path)
end

-- True when an entry { size, modified } of what was read from a file still
-- describes it: the same size and the same modification time. An index
-- entry from before times were kept goes by its size until the note is
-- read or saved again.
local function unchanged(entry, size, modified)
    return entry.size == size and (entry.modified == nil or entry.modified == modified)
end

-- The summary of one note file: the indexed one while the file is
-- unchanged, else one decoded from the file and indexed. When the file
-- does not load: nil and { size, modified, error, kind } (kind as for
-- load). The index entry of such a file stays, for its last known name and
-- book.
function Store:_summary(id)
    local size, modified = self:_stamp(id)
    local s = self.summaries[id]
    if s and not s.stale and unchanged(s, size, modified) then
        return s
    end
    local bad = self.bad_files[id]
    if bad and unchanged(bad, size, modified) then
        return nil, bad
    end
    local note, err, kind = self:load(id)
    if not note then
        bad = { size = size, modified = modified, error = err, kind = kind }
        self.bad_files[id] = bad
        return nil, bad
    end
    self.bad_files[id] = nil
    s = note:summary()
    s.size, s.modified = size, modified
    self.summaries[id] = s
    self.index_dirty = true
    return s
end

-- Brings the index entry of a note just loaded up to date with what
-- Note:summary says today, for a note that was looked at and needed no
-- change: its file stays as it is.
function Store:refresh_summary(note)
    self:load_index()
    local old = self.summaries[note.id]
    if not old then
        return
    end
    local s = note:summary()
    s.size, s.modified = old.size, old.modified
    self.summaries[note.id] = s
    self.index_dirty = true
end

-- The summary of the note file `id` (as list() gives them), as the notes
-- list last found it: the file is decoded again only when its size or
-- modification time changed since. nil when it does not load.
function Store:summary(id)
    self:load_index()
    return (self:_summary(id))
end

-- True when the note file `id` loads (summary).
function Store:loads(id)
    return self:summary(id) ~= nil
end

-- Reads one note file the index has no fresh entry for, so list() is quick
-- after enough of these: an index from an older version lacks something of
-- every note. Returns true when it read one, false when none is left.
function Store:read_next()
    self:load_index()
    for _, name in ipairs(self.list_dir(self.dir)) do
        local id = name:match("^(.+)%.excalidraw$")
        if id then
            local s, bad = self.summaries[id], self.bad_files[id]
            self:_summary(id)
            if self.summaries[id] ~= s or self.bad_files[id] ~= bad then
                return true
            end
        end
    end
    return false
end

-- Order of the lists: the latest updated first, then the larger id.
local function newest_first(a, b)
    if (a.updated or 0) ~= (b.updated or 0) then
        return (a.updated or 0) > (b.updated or 0)
    end
    return a.id > b.id
end

-- Summaries {id, name, created, updated, files, book, page, empty, sum} of
-- every note that loads, newest first; files lists the file ids its
-- pictures show, book is { id, file } for the note of a book or of one of
-- its pages, page the page number of a page note, empty as
-- Note:is_empty, sum as Note:sum. A note file is only decoded when the
-- index has no entry for it or its size or modification time changed, so
-- listing many notes stays quick.
-- Second: the note files that do not load, newest first, as { id, name,
-- updated, book, page, error, kind, unreadable = true }, with the name,
-- time, book and page the index last knew (the id for a name when it knew
-- none) and kind as for load. Everything that sends, merges or finds pictures uses only
-- the first list, so it never touches them.
function Store:list()
    self:load_index()
    local out, broken, present = {}, {}, {}
    for _, name in ipairs(self.list_dir(self.dir)) do
        local id = name:match("^(.+)%.excalidraw$")
        if id then
            present[id] = true
            local s, bad = self:_summary(id)
            if s then
                out[#out + 1] = { id = id, name = s.name, created = s.created, updated = s.updated,
                    files = s.files or {}, book = s.book, page = s.page, empty = s.empty == true, sum = s.sum }
            elseif bad.kind ~= "missing" then
                local old = self.summaries[id] or {}
                broken[#broken + 1] = { id = id, name = old.name or id, updated = old.updated, book = old.book,
                    page = old.page, error = bad.error, kind = bad.kind, unreadable = true }
            end
        end
    end
    for id in pairs(self.bad_files) do
        if not present[id] then
            self.bad_files[id] = nil
        end
    end
    for id in pairs(self.summaries) do
        if not present[id] then
            self.summaries[id] = nil
            self.index_dirty = true
        end
    end
    self:save_index()
    self.listed = true
    table.sort(out, newest_first)
    table.sort(broken, newest_first)
    return out, broken
end

-- How many ids a new note tries before it gives up.
Store.CREATE_TRIES = 100

-- An id for a new note made at `now` that no file has, readable or not,
-- a deleted note's included, and no note made by new_page holds; nil when
-- none was found.
function Store:_free_id(now, random)
    for _ = 1, Store.CREATE_TRIES do
        local try = Ink.new_note_id(now, random)
        if not self:exists(try) and not self.reserved[try]
                and not (self.deleted and self.deleted.trash:exists(try)) then
            return try
        end
    end
    return nil
end

-- Creates, saves and returns an empty note named after `now`, under a
-- free id (_free_id). nil and why not when no free id was found or the
-- note could not be saved.
function Store:create(now, random)
    local id = self:_free_id(now, random)
    if not id then
        return nil, "no free note id"
    end
    local note = Ink.new_note{
        id = id,
        name = Ink.default_name(now),
        created = now,
        updated = now,
        clock = self.clock,
    }
    local ok, err = self:save(note)
    if not ok then
        return nil, tostring(err)
    end
    return note
end

-- Lists the notes folder when another program may have put a note there
-- since the last time: once in a session (USB mode ends it), after the
-- device slept (main.lua) and after a move from another folder. The notes
-- list and each sync list it themselves. In between, save, move and delete
-- keep the index right, and who looks for the notes of a book only walks
-- it. The one place that decides this.
function Store:_look()
    if not self.listed then
        self:list()
    end
end

-- The id of the note of a book (book.lua), found by the book's id first
-- and then by its file, or nil. A note that loads comes first; else one
-- that does not load but whose book the index knew, so a note of the book
-- that cannot be read is never replaced by a second one.
-- Page notes never count.
function Store:find_book(book)
    self:_look()
    local notes, broken = {}, {}
    for id, s in pairs(self.summaries) do
        if Book.match(s.book, book) then
            table.insert(self.bad_files[id] and broken or notes, s)
        end
    end
    table.sort(notes, newest_first)
    table.sort(broken, newest_first)
    return Book.find_note(notes, book) or Book.find_note(broken, book)
end

-- The page notes of a book, from the index without decoding a note, by
-- layout ("" for a book with fixed pages, whose notes have none) and page:
-- { [layout] = { [n] = { id = note id, empty = true when it has no
-- elements, picture = the file id of the picture of its page, lines =
-- true when it has the lines of its page instead, anchor =
-- the xpointer of where the page started in the text (Note:summary),
-- updated = when the note last changed, anchor_to, written, placed, loose
-- and unplaced as in Note:summary (nil: not known) } } }. The reader asks at
-- every page turn. Of two notes of one page the one find_page gives: a note
-- that loads first, then one that is not empty (a note put back after its
-- page got an empty one for its highlights shows again), then by the book's
-- id before its file, then the newest; a page note that does not load counts
-- as not empty.
function Store:page_notes(book)
    self:_look()
    local best = {}
    for id, s in pairs(self.summaries) do
        local how = s.page and Book.match(s.book, book)
        if how then
            local bad = self.bad_files[id] ~= nil
            local rank = how + (bad and 4 or s.empty and 2 or 0)
            local layout = s.layout or ""
            best[layout] = best[layout] or {}
            local b = best[layout][s.page]
            if not b or rank < b.rank or (rank == b.rank and newest_first(s, b.s)) then
                best[layout][s.page] = { rank = rank, s = s, bad = bad }
            end
        end
    end
    local out = {}
    for layout, pages in pairs(best) do
        out[layout] = {}
        for n, b in pairs(pages) do
            out[layout][n] = { id = b.s.id, empty = not b.bad and b.s.empty == true, picture = b.s.picture,
                lines = b.s.lines, anchor = b.s.anchor, updated = b.s.updated, anchor_to = b.s.anchor_to, placed = b.s.placed,
                loose = b.s.loose, unplaced = b.s.unplaced, written = b.s.written }
        end
    end
    return out
end

-- True when a book has a file on the Mac: its own note (empty or not),
-- or a page note holding something of the owner's (Note:is_empty; one
-- that cannot be read counts). From the index, as page_notes.
function Store:has_book_notes(book)
    self:_look()
    for id, s in pairs(self.summaries) do
        if Book.match(s.book, book) and (not s.page or s.empty ~= true or self.bad_files[id]) then
            return true
        end
    end
    return false
end

-- The page notes of a book shown with `layout` (nil for fixed pages):
-- { [n] = { id, empty, picture, lines, anchor } } as for page_notes.
function Store:book_pages(book, layout)
    return self:page_notes(book)[layout or ""] or {}
end

-- The id of the note of page n of a book shown with `layout`, or nil; a
-- page note that cannot be read still counts, so it is never replaced by a
-- second one.
function Store:find_page(book, n, layout)
    local p = self:book_pages(book, layout)[n]
    return p and p.id
end

-- A new, empty note of page `page` (Book.page) of `book`, named after the
-- book and the page, under a free id it keeps until its first save, which
-- writes it: a page the owner only looked at leaves no file. nil and why
-- not for a bad page block or when no free id was found.
function Store:new_page(now, book, page, random)
    page = Book.page(page)
    if not page then
        return nil, "bad page"
    end
    local id = self:_free_id(now, random)
    if not id then
        return nil, "no free note id"
    end
    self.reserved[id] = true
    return Ink.new_note{
        id = id,
        name = Book.page_name(book, page.n),
        created = now,
        updated = now,
        clock = self.clock,
        book = book,
        page = page,
    }
end

-- True for a note made by new_page that was never saved and holds
-- nothing (Note:is_empty: the copy of its page's highlights alone counts
-- as nothing): there is nothing to write, and the hub is not told of it,
-- so a page only looked at, or only highlighted, in the canvas leaves no
-- file and sends nothing. The note of a page with highlights is written
-- by highlight_pages.lua alone, after the canvas closed. One whose ink was
-- all taken away again is written: the hub may have heard of that ink.
function Store:unwritten(note)
    return self.reserved[note.id] == true and note:is_empty() and next(note.deleted) == nil
end

-- A new, empty note of a book, named after its title, under a free id it
-- keeps until its first save, as new_page: the free sheet of a book
-- canvas leaves no file until it gets ink. nil and why not when no free
-- id was found.
function Store:new_book(now, book, random)
    local id = self:_free_id(now, random)
    if not id then
        return nil, "no free note id"
    end
    self.reserved[id] = true
    return Ink.new_note{
        id = id,
        name = Book.note_name(book),
        created = now,
        updated = now,
        clock = self.clock,
        book = book,
    }
end

-- Creates, saves and returns the note of a book (new_book); nil and why
-- not as for create.
function Store:create_book(now, book, random)
    local note, err = self:new_book(now, book, random)
    if not note then
        return nil, err
    end
    local ok, serr = self:save(note)
    if not ok then
        return nil, tostring(serr)
    end
    return note
end

-- The ids of every page note of a book, of every layout, also those that
-- cannot be read and a second note of one page: all the files Delete of
-- the book's note removes. Second: how many of them hold something of the
-- owner's (not empty, as Note:is_empty; a note that cannot be read counts),
-- the pages the owner wrote on.
function Store:book_page_ids(book)
    self:_look()
    local out, written = {}, 0
    for id, s in pairs(self.summaries) do
        if s.page and Book.match(s.book, book) then
            out[#out + 1] = id
            if s.empty ~= true or self.bad_files[id] then
                written = written + 1
            end
        end
    end
    table.sort(out)
    return out, written
end

--[[
Autosaver writes a note a fixed delay after the last change, never while the
pen is down, and on demand when the canvas closes. It waits while the pen is
near, except that changes waiting longer than max_age are saved once the pen
only hovers, so a pen held over the screen cannot hold off a save for ever.
These saves write only what changed (Store:save_changes); one on demand
(flush), and one once the pen rested for REST seconds, writes the note whole,
also when nothing changed since the last of these. So closing a note seldom
waits for that, and a crash leaves little beside the note file. A moved view
alone is no reason to write: it goes along with the next save or flush.
]]
local Autosaver = {}
Autosaver.__index = Autosaver
Store.Autosaver = Autosaver

local REST = 30

-- opts: store (a Store; one without save_changes saves whole each time), note,
-- delay (seconds), schedule(seconds, fn), unschedule(fn),
-- busy() true while the pen is near, down() true while it touches (busy by
-- default), max_age (seconds, or nil for no limit), now() seconds (os.time
-- by default).
function Autosaver.new(opts)
    local busy = opts.busy or function() return false end
    local self = setmetatable({
        store = opts.store,
        note = opts.note,
        delay = opts.delay or 2,
        schedule = opts.schedule,
        unschedule = opts.unschedule,
        busy = busy,
        down = opts.down or busy,
        max_age = opts.max_age,
        now = opts.now or os.time,
        -- Changes wait to be saved, since dirty_since; the view moved.
        dirty = false,
        moved = false,
    }, Autosaver)
    self.task = function() self:run() end
    return self
end

function Autosaver:mark_dirty()
    if not self.dirty then
        self.dirty = true
        self.dirty_since = self.now()
    end
    self.unschedule(self.task)
    self.schedule(self.delay, self.task)
end

function Autosaver:mark_moved()
    self.moved = true
end

-- True when the note has a file of changes beside its own file.
function Autosaver:behind()
    local saved = self.note.saved
    return saved ~= nil and saved.bytes > 0
end

function Autosaver:run()
    if not (self.dirty or self:behind()) then
        return
    end
    if self.busy() and not self:overdue() then
        self.schedule(0.5, self.task)
        return
    end
    self:flush(self.dirty)
end

-- True when unsaved changes wait longer than max_age and the pen does not
-- touch the screen.
function Autosaver:overdue()
    return self.dirty and self.max_age ~= nil and self.now() - self.dirty_since > self.max_age and not self.down()
end

-- Saves now, whole, if anything changed or the view moved since the note was
-- last written whole; with `changes_only`, for the timed saves, only what
-- changed. Returns true when the note is on disk, or has nothing to write
-- (Store:unwritten), else nil and why the save failed (Store:save).
function Autosaver:flush(changes_only)
    self.unschedule(self.task)
    if not (self.dirty or self.moved or (not changes_only and self:behind())) then
        return true
    end
    local ok, err = true, nil
    if not (self.store.unwritten and self.store:unwritten(self.note)) then
        local save = changes_only and self.store.save_changes or self.store.save
        ok, err = save(self.store, self.note)
    end
    if ok then
        self.dirty, self.moved = false, false
        if self:behind() then
            self.schedule(REST, self.task)
        end
    end
    return ok, err
end

-- Saves what changed at once, the pen near or not, when the save is overdue
-- (see overdue); the canvas asks when the pen lifts.
function Autosaver:flush_if_overdue()
    if not self:overdue() then
        return false
    end
    return self:flush(true)
end

return Store
