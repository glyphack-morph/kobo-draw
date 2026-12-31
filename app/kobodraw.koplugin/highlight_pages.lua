--[[
The pages of a book that have KOReader highlights, for the book's file on
the Mac. KOReader's annotation list decides which highlights exist
(highlights.lua); this pass makes every page note of the book follow it,
also for pages never opened in the canvas and highlights made by hand in
the reader.

How a page reaches the Mac. A page with highlights gets a page note like
any other (same id, same file, same lines or picture of its page for a
flowing book), holding the copy of its highlights. Such a note holds nothing of
the owner's, so it counts as empty (Note:is_empty) and every list leaves
it out (Notes in this book, the notes list, Delete's count), and the
reader's overlay paints nothing of it. It is written and synced like any
note, so the hub shows the page in the book's file with the highlight
rectangles on it, as it shows every page note with elements, and needs
nothing new: an old hub and a new tablet, or the reverse, behave as one
version. Ink written later on that page, on the tablet or in the book's
file on the Mac, lands in the same note. When the last highlight of a
page goes, the copy goes from its note (deletions recorded, as for any
erased element) and a note left without elements drops out of the hub's
file; the file stays on the tablet, empty. Nothing here deletes a note
or touches ink, and nothing here deletes a KOReader highlight.

Which books. Only a book that has a file on the Mac: one with its own
note (the free sheet) or a page note holding something of the owner's.
A book that only has highlights gets no file. A book that loses its last
note of the owner's has the copies taken out of its highlight-only notes.

When. The pass runs a moment after the book is ready, after the canvas
closed (Pages:closed), after KOReader reports a change of its highlights
(AnnotationsModified), after a new layout or view mode, and bounded to a
short moment when the book closes and when KOReader saves the book's
settings while it is open (going to sleep, its timer). Never while a canvas is open, never in a
paint, and not while the pages of a flowing book cannot show
(FlowingPage.unready: scroll mode, two pages, being laid out again): it
waits for the next of those moments, and the new layout or view mode is
one. Only when the owner sends the notes does it run with the canvas open
(ready). Notes written while no canvas is open reach the hub at the next
connection by the welcome comparison (sync.lua), as do their pictures.

Cost. A small record per book in KOReader's settings of the book
(KEY): the layout it was made for and one short signature per page with
highlights, a hash of what KOReader keeps of them. Only the pages whose
signature changed, or whose note went, are worked on, one page per step
with STEP seconds between two, so a tap or a key gets in between; a
book's first pass over hundreds of highlights spreads over some seconds.
Finding the pages of a highlight of a flowing book asks crengine once
per highlight and layout (kept in memory).

A flowing book. A highlight's place on a page holds only in one layout,
like page notes. When the layout changes, the highlight-only notes of
the old layout (by the record) lose their copy, so they leave the Mac's
file, and the pages of the new layout are made. Notes with ink keep what
they have. The new notes get the lines or the picture of their page like
any page note that lacks them (page_notes.lua).
]]

local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")

local BookPictures = require("kobodraw.book_pictures")
local FlowingPage = require("kobodraw.flowing_page")
local Highlights = require("kobodraw.highlights")

local HighlightPages = {}
HighlightPages.__index = HighlightPages

-- The key of the record in KOReader's settings of the book.
HighlightPages.KEY = "kobodraw_highlight_pages"
-- Seconds from a moment that asks for the pass to its first step, and
-- between two steps.
HighlightPages.WAIT = 1
HighlightPages.STEP = 0.1
-- Seconds the pass may take at once when KOReader saves the book's
-- settings (closing, sleep); what is left waits for the next moment.
HighlightPages.BUDGET = 0.3
-- A record's mark for a page whose highlights show nowhere on it (no
-- boxes), so that no note is wanted.
HighlightPages.NONE = "-"

-- Pure parts.

-- Plain data as text with its keys sorted, the same for the same data.
local function canon(v, out)
    local t = type(v)
    if t == "table" then
        local keys = {}
        for k in pairs(v) do
            keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        out[#out + 1] = "{"
        for _, k in ipairs(keys) do
            out[#out + 1] = tostring(k)
            out[#out + 1] = "="
            canon(v[k], out)
            out[#out + 1] = ","
        end
        out[#out + 1] = "}"
    elseif t == "number" then
        out[#out + 1] = string.format("%.4f", v)
    elseif t ~= "function" and t ~= "userdata" then
        out[#out + 1] = tostring(v)
    end
end

-- The signature of each page with highlights: { [n] = text } from the
-- highlights `list`, { item, first, last } each in KOReader's order, a
-- highlight reaching pages first to last. It changes when anything
-- KOReader keeps of a highlight of the page changes (Highlights.data_of).
function HighlightPages.signatures(list)
    local parts = {}
    for _, e in ipairs(list) do
        local out = {}
        canon(Highlights.data_of(e.item), out)
        local text = table.concat(out)
        for n = e.first, e.last do
            parts[n] = parts[n] or {}
            table.insert(parts[n], text)
        end
    end
    local sigs = {}
    for n, p in pairs(parts) do
        sigs[n] = #p .. ":" .. BookPictures.hash(table.concat(p, "\n"))
    end
    return sigs
end

local function sorted_keys(t)
    local out = {}
    for k in pairs(t) do
        out[#out + 1] = k
    end
    table.sort(out)
    return out
end

--[[
What a pass does, from the book's `record` (nil or { layout, pages =
{ [n] = signature, or NONE .. signature }, strip = { { layout, n } } }),
the layout shown (`layout`, "" for fixed pages), the signatures now
(`sigs`) and the page notes of the layout (`listed`, Store:book_pages).
Returns the record to go on with and the pages to work on, in order: a
page whose signature changed, that lost its highlights, or whose note
went. A record of another layout is put aside: its pages go into strip,
to have the copy taken out of their highlight-only notes.
]]
function HighlightPages.plan(record, layout, sigs, listed)
    local rec = { layout = layout, pages = {}, strip = {} }
    if record then
        for _, s in ipairs(record.strip or {}) do
            rec.strip[#rec.strip + 1] = s
        end
        if record.layout == layout then
            for n, sig in pairs(record.pages or {}) do
                rec.pages[n] = sig
            end
        else
            for _, n in ipairs(sorted_keys(record.pages or {})) do
                if record.pages[n]:sub(1, 1) ~= HighlightPages.NONE then
                    rec.strip[#rec.strip + 1] = { layout = record.layout, n = n }
                end
            end
        end
    end
    local todo = {}
    for n, sig in pairs(sigs) do
        local had = rec.pages[n]
        if not (had == sig and listed[n]) and had ~= HighlightPages.NONE .. sig then
            todo[#todo + 1] = n
        end
    end
    for n in pairs(rec.pages) do
        if not sigs[n] then
            todo[#todo + 1] = n
        end
    end
    table.sort(todo)
    return rec, todo
end

-- The pass of one reader.

-- plugin: the reader's KoboDraw (ui, shared.store, shared.sync,
-- open_book).
function HighlightPages.new(plugin)
    local self = setmetatable({ plugin = plugin, ui = plugin.ui, store = plugin.shared.store,
        spans = {}, spans_layout = nil, work = nil }, HighlightPages)
    self.task = function() self:tick() end
    return self
end

-- The book when the pass can run now, else nil and why not: a reader
-- that keeps highlights, no canvas open ("canvas"), the pen away
-- (PageNotes.pen_busy: "ink" while it writes on the page), the pages of a
-- flowing book able to show. `asked`: the owner waits for it (notes are
-- sent), so a canvas on the pages the reader shows does not count: it gives
-- the notes it holds (Pages:held).
function HighlightPages:ready(asked)
    local ui = self.ui
    if not (ui and ui.document and Highlights.supported(ui)) then
        return nil
    end
    local PageNotes, Canvas = package.loaded["kobodraw.page_notes"], package.loaded["kobodraw.canvas_widget"]
    local canvas = Canvas and Canvas.current()
    local pages = canvas and canvas.pages
    if canvas and not (asked and pages and pages.ui.document
            and FlowingPage.layout(pages.ui.document) == pages.layout) then
        return nil, "canvas"
    end
    local busy = PageNotes and PageNotes.pen_busy(asked)
    if busy then
        return nil, busy
    end
    if FlowingPage.is(ui.document) and FlowingPage.unready(ui) then
        return nil
    end
    return self.plugin:open_book()
end

-- The pages a highlight reaches, first and last: by its positions in a
-- book with fixed pages, by crengine's pages of its ends in a flowing one,
-- kept per layout.
-- A highlight that reaches no page of the book (a broken position) is
-- left out.
function HighlightPages:span(item, layout)
    local doc = self.ui.document
    local a, b
    if not self.ui.rolling then
        a = type(item.pos0) == "table" and item.pos0.page or item.page
        b = type(item.pos1) == "table" and item.pos1.page or a
    else
        if self.spans_layout ~= layout then
            self.spans, self.spans_layout = {}, layout
        end
        local id = Highlights.id(item)
        local s = self.spans[id]
        if s == nil then
            local ok, p0, p1 = pcall(function()
                return doc:getPageFromXPointer(item.pos0), doc:getPageFromXPointer(item.pos1)
            end)
            s = ok and { p0, p1 } or false
            self.spans[id] = s
        end
        if s then
            a, b = s[1], s[2]
        end
    end
    a, b = tonumber(a), tonumber(b)
    if not (a and b) then
        return nil
    end
    a, b = math.min(a, b), math.max(a, b)
    if a < 1 or b > doc:getPageCount() then
        return nil
    end
    return a, b
end

-- The signatures of the pages with highlights in this layout; none when
-- the book has no note of the owner's, so its copies go.
function HighlightPages:book_signatures(book, layout)
    if not self.store:has_book_notes(book) then
        return {}
    end
    local list = {}
    for _, item in ipairs(self.ui.annotation.annotations) do
        if item.drawer and item.pos0 and item.pos1 then
            local a, b = self:span(item, layout)
            if a then
                list[#list + 1] = { item = item, first = a, last = b }
            end
        end
    end
    return HighlightPages.signatures(list)
end

function HighlightPages:read_record()
    local ds = self.ui.doc_settings
    local r = ds and ds.readSetting and ds:readSetting(HighlightPages.KEY)
    if type(r) ~= "table" or type(r.layout) ~= "string" or type(r.pages) ~= "table" then
        return nil
    end
    return r
end

function HighlightPages:write_record(rec)
    local ds = self.ui.doc_settings
    if ds and ds.saveSetting then
        ds:saveSetting(HighlightPages.KEY, rec)
    end
end

-- The work of a pass over `book`, or nil when there is none.
function HighlightPages:work_for(book)
    local layout = FlowingPage.layout(self.ui.document)
    local key = layout or ""
    local sigs = self:book_signatures(book, key)
    local record = self:read_record()
    local rec, todo = HighlightPages.plan(record, key, sigs, self.store:book_pages(book, layout))
    if not (todo[1] or rec.strip[1]) then
        if not (record and record.layout == key) then
            self:write_record(rec)
        end
        return nil
    end
    -- page_notes.lua needs the canvas; asked for once there is work.
    local Pages = require("kobodraw.page_notes").Pages
    return { book = book, layout = layout, sigs = sigs, rec = rec, todo = todo,
        pages = Pages.new(self.plugin, book) }
end

-- Saves a note the pass changed, as a change like any other: a new
-- updated time, sent to the hub when it is connected and else at the
-- next connection. Returns true when it is on disk.
function HighlightPages:save(note)
    note:touch(os.time())
    local ok, err = self.store:save(note)
    if not ok then
        logger.warn("kobodraw: the highlights of page", note.page.n, "were not saved:", err)
        return false
    end
    self.plugin.shared.sync:send_saved(note.id)
    -- What the reader holds of the page is now older than the file.
    if note.book then
        self.plugin:page_left(note.book, note.page.n)
    end
    return true
end

-- Takes the copy out of the note of page n of another layout when that
-- note holds nothing else; a note with ink keeps what it has.
function HighlightPages:strip(work, s)
    local p = self.store:book_pages(work.book, s.layout ~= "" and s.layout or nil)[s.n]
    if not (p and p.empty) then
        return
    end
    local note = self.store:load(p.id, work.book)
    if not (note and note.page and note:is_empty() and Highlights.ids(note)) then
        return
    end
    Highlights.update(note, {}, note:now_ms())
    self:save(note)
end

-- Makes the copy in the note of page n equal to KOReader's highlights of
-- the page: the stored note, or a new one when the page has highlights and
-- the book still has a note of the owner's (they may have been deleted
-- since the pass began).
-- A note that cannot be read is left as it is. One the open canvas holds
-- has the copy already (Canvas:show_highlights) and is only written when it
-- is not on disk yet; the pass after the canvas closed checks it as any
-- other, so the record does not name it.
function HighlightPages:page(work, n)
    local store, sig = self.store, work.sigs[n]
    local p = store:book_pages(work.book, work.layout)[n]
    local note = work.pages:held(n)
    if note then
        if not p and sig and Highlights.ids(note) and store:has_book_notes(work.book) then
            self:save(note)
        end
        return
    end
    if p then
        note = store:load(p.id, work.book)
        if not (note and note.page) then
            work.rec.pages[n] = sig
            return
        end
    elseif sig and store:has_book_notes(work.book) then
        note = store:new_page(os.time(), work.book, work.pages:page_block(n))
        if not note then
            return
        end
    else
        work.rec.pages[n] = nil
        return
    end
    local wanted = sig and Highlights.on_page(self.ui, note.page) or {}
    if not wanted then
        return
    end
    local removed, added = Highlights.update(note, wanted, note:now_ms())
    if (removed[1] or added[1]) and not self:save(note) then
        return
    end
    if not sig then
        work.rec.pages[n] = nil
    elseif wanted[1] then
        work.rec.pages[n] = sig
    else
        work.rec.pages[n] = HighlightPages.NONE .. sig
    end
end

-- Runs `fn` and logs a failure: the pass never breaks the reader.
local function guarded(fn, ...)
    local ok, out = pcall(fn, ...)
    if not ok then
        logger.warn("kobodraw: the pages with highlights were not brought up to date:", out)
        return nil
    end
    return out
end

-- One step of `work`: one note of another layout, else one page; a page
-- that fails is left for the next pass. Returns true while steps are
-- left.
function HighlightPages:step(work)
    local s = table.remove(work.rec.strip, 1)
    if s then
        guarded(self.strip, self, work, s)
    else
        local n = table.remove(work.todo, 1)
        if n then
            guarded(self.page, self, work, n)
        end
    end
    self:write_record(work.rec)
    return work.rec.strip[1] ~= nil or work.todo[1] ~= nil
end

-- Asks for the pass in `delay` seconds (WAIT by default); a pass under
-- way plans again from what it did.
function HighlightPages:soon(delay)
    self.work = nil
    UIManager:unschedule(self.task)
    UIManager:scheduleIn(delay or HighlightPages.WAIT, self.task)
end

-- The book closes: the pass runs at once for a short moment (now), and
-- no step comes after. KOReader writes the book's settings, the record
-- with them, after this (ReaderUI:onClose).
function HighlightPages:closing()
    self:now()
    self.work = nil
    UIManager:unschedule(self.task)
end

-- One scheduled step: plans when nothing is under way, does one step and
-- comes back for the next. Nothing while it cannot run (ready); while the
-- pen writes on the page it asks again a moment later (a closed canvas
-- asks itself, Pages:closed).
function HighlightPages:tick()
    local book, why = self:ready()
    if not book then
        self.work = nil
        if why == "ink" then
            self:soon()
        end
        return
    end
    if not self.work then
        self.work = guarded(self.work_for, self, book)
    end
    if self.work and guarded(self.step, self, self.work) then
        UIManager:scheduleIn(HighlightPages.STEP, self.task)
    else
        self.work = nil
    end
end

-- Runs the pass at once for at most `budget` seconds (BUDGET by
-- default): the book closes, or KOReader saves the book's settings, which
-- the record goes with, or the notes are sent (`asked`, see ready). What
-- is left waits for the next moment.
function HighlightPages:now(budget, asked)
    local book = self:ready(asked)
    if not book then
        return
    end
    UIManager:unschedule(self.task)
    local t0 = time.now()
    local work = self.work or guarded(self.work_for, self, book)
    self.work = nil
    while work and guarded(self.step, self, work) do
        if time.to_s(time.now() - t0) >= (budget or HighlightPages.BUDGET) then
            self:soon()
            return
        end
    end
end

return HighlightPages
