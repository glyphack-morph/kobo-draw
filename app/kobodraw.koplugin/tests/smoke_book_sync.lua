--[[
Smoke test of changes from the hub to the notes of a book (its own note,
the free sheet, and its page notes) in every state they can be in on the
tablet: shown in the book canvas as the active note, as a passive page or
sheet, on the card screen, held nowhere, in One page at a time, with no
canvas open, not on the tablet yet, new and unwritten, and deleted on the
Mac. The lines go
through the real sync client (SyncClient:_apply_line, the path every line
from the hub takes), the real main.lua and canvas_widget.lua over the
stand-ins of tests/smoke_env.lua, with the fake reader of
tests/page_reader.lua (a PDF of 10 pages of 300 by 420 points), as
smoke_book_canvas.lua.
Run on its own:

  luajit tests/smoke_book_sync.lua
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_book_sync.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Cards = require("kobodraw.cards")
local Column = require("kobodraw.page_column")
local Event = require("ui/event")
local Highlights = require("kobodraw.highlights")
local Ink = require("kobodraw.ink")
local NotesBrowser = require("kobodraw.notes_browser")
local PageNotes = require("kobodraw.page_notes")
local PageOverlay = require("kobodraw.page_overlay")
local PageReader = dofile(tests_dir .. "/page_reader.lua")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local close = PageReader.close

local book_file = Env.data_dir .. "/Mechanics.pdf"
io.open(book_file, "wb"):close()
local reader = PageReader.new_reader(Env, { file = book_file, page = 3, title = "Mechanics" })
Env.ReaderUI.instance = reader
local plugin = KoboDraw:new{ ui = reader }
reader.kobodraw = plugin
local store, settings, sync = plugin.shared.store, plugin.shared.settings, plugin.shared.sync
local book = plugin:open_book()

-- KOReader highlights the canvas deleted (Canvas:highlight_effects is the
-- only place that does).
local effects = 0
local real_effects = Canvas.highlight_effects
function Canvas:highlight_effects(list)
    for _, e in ipairs(list) do
        effects = effects + #e.removed
    end
    return real_effects(self, list)
end

-- A line from the hub, as the sync client reads it off the connection;
-- the changes it keeps for notes that are not open are written at the end
-- of the pass, as waitEvent does once the pen is away.
-- A canvas whose active page is new and unwritten has no connection
-- (Canvas:sync_page_note): no line reaches the tablet then.
local function hub(msg)
    local c = Canvas.current()
    if c and not c.sync then
        return false
    end
    sync:_apply_line(codec.encode(msg))
    sync:_store_changes()
    return true
end

local function pan(c, dx, dy, steps)
    c:onTouch()
    for i = 1, steps do
        Env.advance(0.06)
        c:onPan(nil, { relative = { x = dx * i / steps, y = dy * i / steps } })
    end
    c:onPanRelease()
    Env.advance(1)
end

local function open(n)
    reader:handleEvent(Event:new("GotoPage", n))
    reader.view.state.page = n
    plugin:onKoboDrawPageNotes()
    Env.tick()
    return Canvas.current()
end

local function stroke_el(id, x, y, updated)
    return X.freedraw(id, "#1e1e1e", 4, { x, x + 40, x + 80 }, { y, y + 10, y }, { 0.5, 0.5, 0.5 }, 1,
        updated or 5)
end

local function page_note(n, els)
    local note = assert(store:new_page(os.time(), book, { n = n, w = 600, h = 840, of = 10 }))
    note:apply(Ink.change({}, els or { stroke_el("p" .. n, 100, 100) }))
    assert(store:save(note))
    return note
end

-- The screen point of point (x, y) of the note of a held entry.
local function screen_of(c, e, x, y)
    local v = Column.note_view(c:column_view(), c:entry_origin(e), e.k)
    local sx, sy = v:to_screen(x, y)
    return math.floor(sx + 0.5), math.floor(sy + 0.5)
end

local function shows(c, n, x, y)
    local sx, sy = screen_of(c, c.column.held[n], x, y)
    return PageReader.ink_at(c, sx, sy)
end

-- Counts the whole-screen redraws while fn runs.
local function full_redraws(c, fn)
    local count = 0
    local real = c.redraw_all
    c.redraw_all = function(...)
        count = count + 1
        return real(...)
    end
    fn()
    c.redraw_all = real
    return count
end

-- KOReader's highlight on page 3 and the page notes of pages 3, 4 and 8.
local hl = { pos0 = { x = 30, y = 95, page = 3 }, pos1 = { x = 60, y = 95, page = 3 }, text = "2.0", page = 3,
    pboxes = { { x = 20, y = 90, w = 120, h = 10 } }, drawer = "lighten", color = "yellow",
    datetime = "2026-12-18 09:00:00" }
table.insert(reader.annotation.annotations, hl)
local p1, p3, p4, p8 = page_note(1), page_note(3), page_note(4), page_note(8)
local own = assert(store:create_book(os.time(), book))
own:apply(Ink.change({}, { stroke_el("free1", 20, -300) }))
plugin:add_card(own, Cards.list(own), { quote = "A quoted sentence.",
    ref = { file = book.file, id = book.id, title = book.title, page = 2, chapter = "One" } })
assert(store:save(own))

local function highlight_copy(note)
    for _, el in ipairs(note.elements) do
        if Highlights.is(el) then
            return el
        end
    end
end

T.case("the active page: a stroke from the Mac shows, is saved and is no undo step; the tablet's ink and highlight stay",
    function()
    local c = open(3)
    T.eq(c.note.id, p3.id)
    local copy = highlight_copy(c.note)
    T.truthy(copy, "KOReader's highlight shows on the page")
    local can_undo = c.note:can_undo()
    hub({ t = "update", note = p3.id, el = stroke_el("m3", 300, 300, 50) })
    T.truthy(c.note.by_id.m3)
    T.truthy(shows(c, 3, 340, 305), "drawn")
    T.eq(c.note:can_undo(), can_undo, "not an undo step")
    -- Deleting or moving the highlight's copy does nothing; KOReader decides.
    hub({ t = "delete", note = p3.id, ids = { copy.id } })
    local moved = codec.decode(codec.encode(copy))
    moved.x, moved.updated = 400, copy.updated + 1000
    hub({ t = "update", note = p3.id, el = moved })
    hub({ t = "note", note = { type = "excalidraw", elements = {},
        kobodraw = { id = p3.id, updated = 1, deleted = { [copy.id] = 1e15, p3 = 1 } } } })
    T.eq(c.note.by_id[copy.id], copy, "the copy is as it was")
    T.truthy(c.note.by_id.p3, "the tablet's stroke, deleted on the hub before it was drawn, stays")
    Env.advance(3)
    close(c)
    T.eq(effects, 0, "no KOReader highlight deleted")
    T.eq(#reader.annotation.annotations, 1)
    T.truthy(store:load(p3.id).by_id.m3, "saved")
end)

T.case("a passive page in view: the change shows where it is drawn, with no whole-screen redraw", function()
    local c = open(3)
    T.truthy(c.column.held[4] and c.column.held[4].note, "page 4 is held")
    local n = full_redraws(c, function()
        hub({ t = "update", note = p4.id, el = stroke_el("m4", 450, 20, 50) })
    end)
    T.eq(n, 0, "no whole-screen redraw")
    T.truthy(c.column.held[4].note.by_id.m4)
    T.truthy(shows(c, 4, 490, 25), "drawn on page 4")
    T.eq(c.note.id, p3.id, "page 3 stays the active note")
    close(c)
    T.truthy(store:load(p4.id).by_id.m4, "saved when the canvas closed")
end)

T.case("a page of the column not in view: the change goes into its file, shows once the page comes into view", function()
    local c = open(3)
    T.falsy(c.column.held[8], "page 8 is not held")
    hub({ t = "update", note = p8.id, el = stroke_el("m8", 100, 300, 50) })
    T.truthy(store:load(p8.id).by_id.m8, "written into page 8's file")
    T.truthy(store:load(p8.id).by_id.p8, "with the tablet's ink")
    close(c)
    c = open(8)
    T.truthy(c.note.by_id.m8)
    close(c)
end)

T.case("an element far outside its page's band shows at its own place, only while its page is held", function()
    -- Page 4's note holds an element two page heights below its page.
    local far = 840 * 2 + 60
    hub({ t = "update", note = p4.id, el = stroke_el("far", 450, far, 60) })
    local c = open(4)
    -- Page 4's foot near the top of the screen, pages 5 and 6 below it.
    pan(c, 0, -560, 4)
    local e4 = c.column.held[4]
    T.truthy(e4, "page 4 still held")
    local sx, sy = screen_of(c, e4, 490, far + 5)
    local L = c.column.layout
    local __, top6 = L:screen_rect(6, c:column_view())
    T.truthy(sy > top6 and sy < 800, "the place lies on page 6, on screen: " .. sy .. " " .. top6)
    T.truthy(PageReader.ink_at(c, sx, sy), "drawn over page 6 at its place")
    close(c)
    c = open(6)
    T.falsy(c.column.held[4], "page 4 not held")
    T.eq(c.column.layout:page_at(c.column.layout:top(4) + e4.k * far), 6)
    close(c)
end)

T.case("the sheet as the active note, and on its card screen", function()
    reader.view.state.page = 3
    plugin:onKoboDrawBookNote()
    Env.tick()
    local c = Canvas.current()
    T.eq(c.note.id, own.id)
    hub({ t = "update", note = own.id, el = stroke_el("ms", 20, -200, 50) })
    T.truthy(c.note.by_id.ms)
    local card = Cards.list(c.note)[1]
    T.truthy(c:enter_card(card.id))
    hub({ t = "update", note = own.id, el = stroke_el("mc", 20, card.bottom + 40, 50) })
    T.truthy(c.note.by_id.mc, "taken on the card screen")
    T.truthy(c.card, "the card screen stays")
    c:leave_card(true)
    close(c)
    local back = store:load(own.id)
    T.truthy(back.by_id.ms and back.by_id.mc, "saved")
    T.truthy(back.by_id.free1, "the tablet's ink stays")
end)

T.case("the sheet as a passive note above page 1", function()
    local c = open(1)
    pan(c, 0, 400, 4)
    T.truthy(c.column.held[0] and c.column.held[0].note, "the sheet is held")
    T.truthy(c.column.active ~= 0)
    local n = full_redraws(c, function()
        hub({ t = "update", note = own.id, el = stroke_el("mp", 20, -100, 60) })
    end)
    T.eq(n, 0)
    T.truthy(c.column.held[0].note.by_id.mp)
    close(c)
    T.truthy(store:load(own.id).by_id.mp)
end)

T.case("One page at a time: the open page takes it, another page's note gets it in its file", function()
    settings:set("page_notes", "page")
    local c = open(3)
    T.falsy(c.column)
    hub({ t = "update", note = p3.id, el = stroke_el("o3", 200, 500, 70) })
    hub({ t = "update", note = p4.id, el = stroke_el("o4", 200, 500, 70) })
    T.truthy(c.note.by_id.o3)
    T.truthy(store:load(p4.id).by_id.o4)
    close(c)
    settings:set("page_notes", "column")
end)

T.case("no canvas open: the file takes it and the reader shows it at its next paint", function()
    local o
    for _, mod in pairs(reader.view.view_modules or {}) do
        if getmetatable(mod) and mod.shown then o = mod end
    end
    -- What the reader's overlay holds of page 4 is dropped.
    local dropped
    local real = PageOverlay.changed
    PageOverlay.changed = function(b, n)
        dropped = n
        return real(b, n)
    end
    hub({ t = "update", note = p4.id, el = stroke_el("r4", 200, 600, 80) })
    PageOverlay.changed = real
    T.truthy(store:load(p4.id).by_id.r4)
    T.eq(dropped, 4, "page 4 loads again at the next paint")
    T.falsy(o and o.shown[4])
end)

T.case("a line for a note the tablet does not have makes nothing", function()
    local c = open(3)
    local doc = { type = "excalidraw", elements = { stroke_el("mac6", 100, 100, 90) },
        kobodraw = { id = "20261218-120000-hub6", name = "Mechanics p. 9", created = 3, updated = 3,
            book = { title = book.title, file = book.file, id = book.id },
            page = { n = 9, w = 600, h = 840, of = 10 } } }
    hub({ t = "update", note = doc.kobodraw.id, el = stroke_el("x", 1, 1, 1) })
    hub({ t = "delete", note = doc.kobodraw.id, ids = { "x" } })
    hub({ t = "note", note = doc })
    T.falsy(store:exists(doc.kobodraw.id), "no file")
    T.eq(store:find_page(book, 9), nil, "page 9 has no note")
    T.eq(c.note.id, p3.id, "the canvas as it was")
    close(c)
end)

T.case("the active page new and unwritten: the canvas has no connection, nothing comes in", function()
    local c = open(7)
    T.truthy(store:unwritten(c.note))
    T.falsy(c.sync, "no connection while the page has nothing")
    T.falsy(hub({ t = "update", note = p8.id, el = stroke_el("lost", 1, 1, 99) }))
    -- Sync notes now may run all the same: what comes back for a page the
    -- canvas holds goes into the copy in memory, or the canvas would write
    -- over it. Once closed it goes into the file.
    local held = c.column.held[8].note
    T.eq(sync.live_note(p8.id), held)
    sync:_apply_line(codec.encode({ t = "update", note = p8.id, el = stroke_el("synced", 1, 1, 99) }))
    T.truthy(held.by_id.synced)
    close(c)
    T.truthy(store:load(p8.id).by_id.synced, "saved")
    T.eq(sync.live_note(p8.id), nil)
    T.eq(sync.on_remote, nil)
    T.eq(sync.files.on_file, nil)
end)

-- What the hub says when the book's file was deleted in Obsidian.
local function book_deleted()
    local entries = {}
    for i, s in ipairs(store:list()) do
        entries[i] = { id = s.id, updated = s.updated, at = os.time() * 1000 }
    end
    return entries
end

T.case("the book deleted on the Mac: what the canvas holds stays until it closed, and nothing is written back", function()
    local c = open(3)
    T.truthy(c.column.held[4] and not c.column.held[8] and not c.column.held[1])
    T.truthy(PageNotes.holds(p3.id) and PageNotes.holds(p4.id) and not PageNotes.holds(p8.id), "for any connection")
    sync.mac = { fingerprint = "a Mac" }
    hub({ t = "deleted", notes = codec.array(book_deleted()) })
    T.truthy(store:exists(p3.id) and store:exists(p4.id), "the pages in the canvas")
    T.falsy(store:exists(p8.id) or store:exists(p1.id) or store:exists(own.id))
    pan(c, 0, 1200, 4)
    T.truthy(c.column.held[1], "page 1 in view")
    T.falsy(c.column.held[1].note, "without its note")
    close(c)
    -- The next Sync notes now, with no canvas open.
    store.deleted:take(book_deleted(), "a Mac")
    T.eq(#store:list(), 0)
    Env.advance(30)
    T.eq(#store:list(), 0, "nothing written back")
    T.eq(#store.deleted:lines(), 1)
    c = open(3)
    T.falsy(c.note.by_id.p3, "a new page")
    close(c)
    T.eq(#store:list(), 0)
    -- Back again, with everything.
    T.truthy(store.deleted:restore(store.deleted:lines()[1].ids))
    c = open(3)
    T.eq(c.note.id, p3.id)
    T.truthy(c.note.by_id.p3 and c.column.held[4].note.by_id.p4)
    close(c)
    T.truthy(store:load(own.id).by_id.free1)
end)

T.case("a page beside the active one deleted with changes not saved yet: Recently deleted has them", function()
    local c = open(3)
    hub({ t = "add", note = p4.id, el = stroke_el("late", 200, 300, 9) })
    T.truthy(c.column.held[4].autosaver.dirty and not store:load(p4.id).by_id.late, "waits to be saved")
    NotesBrowser.delete_notes(store, { p4.id })
    T.falsy(c.column.held[4].note, "the page shows without it")
    close(c)
    Env.advance(30)
    T.falsy(store:exists(p4.id), "nothing written back")
    T.truthy(store.deleted.trash:load(p4.id).by_id.late)
end)

Env.check_errors()
Env.done = true
os.exit(T.report() and 0 or 1)
