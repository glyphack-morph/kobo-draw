--[[
Ink written in another layout of a flowing book, at the words it was drawn
at, on a page of the layout shown: what the reader paints under a page's
own note (page_overlay.lua) and the book canvas under the ink of its pages
(canvas_column.lua). Where one element goes is word_anchor.lua's; what
crengine is asked is flowing_page.lua's.

note() gives a page note that is only in memory, holding a copy of every
element of the other layouts' notes whose word lies on the page. It is a
picture of that ink: never saved, sent, erased or selected. The ink itself
stays in its own note, unchanged, and shows where it was drawn when its
layout is back.

Cost. candidates() only looks up pages crengine was asked for before
(FlowingPage.anchor_page). note() loads the notes whose text reaches the
page (kept in `cache` from one page to the next, which are mostly of the
same notes) and asks crengine for the box of each word on the page once,
so who paints keeps the result while the page shows.
]]

local logger = require("logger")
local time = require("ui/time")

local Excalidraw = require("kobodraw.excalidraw")
local FlowingPage = require("kobodraw.flowing_page")
local Geometry = require("kobodraw.geometry")
local Highlights = require("kobodraw.highlights")
local Ink = require("kobodraw.ink")
local WordAnchor = require("kobodraw.word_anchor")

local PlacedInk = {}

-- The notes of other layouts whose ink may lie on `page` of the layout
-- shown, named `layout`: those with ink that knows its word and whose own
-- page's text meets this page, { id, n (its own page), stamp (another one
-- when its ink or what is known of it changed), note (see held) } in the
-- order of their ids. `notes` is Store:page_notes of the book. held
-- (optional): notes in memory that could not be saved yet, { id, n, layout,
-- note } each, which count instead of the stored ones. Empty for a book with
-- fixed pages (layout nil).
function PlacedInk.candidates(document, layout, notes, page, held)
    local out = {}
    if not layout then
        return out
    end
    local function add(p, n, note)
        if (p.placed or 0) == 0 or not p.anchor then
            return
        end
        local a = FlowingPage.anchor_page(document, layout, p.anchor)
        -- Without an end it was the last page of the book.
        local b = a and a <= page and (p.anchor_to
            and FlowingPage.anchor_page(document, layout, p.anchor_to) or document:getPageCount())
        if b and page <= b then
            -- A word found is no change of the note (WordAnchor.with).
            local stamp = string.format("%s/%s/%s/%s", tostring(p.updated), tostring(p.placed), tostring(p.loose),
                note and "held" or "")
            out[#out + 1] = { id = p.id, n = n, stamp = stamp, note = note }
        end
    end
    local in_memory = {}
    for _, h in ipairs(held or {}) do
        in_memory[h.id] = true
        if h.layout ~= layout then
            add(h.note:summary(), h.n, h.note)
        end
    end
    for other, pages in pairs(notes) do
        if other ~= layout then
            for n, p in pairs(pages) do
                if not in_memory[p.id] then
                    add(p, n)
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end

-- A name for what candidates gave: the same while none of the notes
-- changed.
function PlacedInk.key(list)
    local parts = {}
    for i, c in ipairs(list) do
        parts[i] = c.id .. "@" .. c.stamp
    end
    return table.concat(parts, " ")
end

-- The page of the layout shown an element of `note` with the anchor `a`
-- lies on, or nil.
local function page_of(document, layout, note, a)
    local from = a.from
    if a.page then
        from = note.page.anchor and note.page.anchor.from
    end
    return from and FlowingPage.anchor_page(document, layout, from)
end

-- The notes of `list` (candidates), from `cache` where it holds them as
-- they are now; then only these stay in it.
local function load(store, book, list, cache)
    local notes, kept = {}, {}
    for _, c in ipairs(list) do
        local e = cache[c.id]
        if not (e and e.stamp == c.stamp and (not c.note or e.note == c.note)) then
            local note = c.note or store:load(c.id, book)
            e = note and note.page and { note = note, stamp = c.stamp } or nil
        end
        if e then
            kept[c.id] = e
            notes[#notes + 1] = e.note
        end
    end
    for id in pairs(cache) do
        cache[id] = nil
    end
    for id, e in pairs(kept) do
        cache[id] = e
    end
    return notes
end

-- Ink that goes with one word (t.a) and would lie off the page, such as a
-- long remark in the space after a chapter whose end is now at the bottom of
-- a page, moves back onto it as one piece. Ink beside the page stays there.
local function keep_on_page(placed, to)
    local groups = {}
    for i, p in ipairs(placed) do
        local a = p.t.a
        if a.box then
            local key = p.t.note.id .. "\n" .. a.from .. "\n" .. a.to
            local g = groups[key] or { side = a.side ~= nil }
            groups[key] = g
            g.box = Geometry.box_union(g.box, Ink.element_bbox(p.el))
            g[#g + 1] = i
        end
    end
    local function shift(a, b, size)
        local mid = (a + b) / 2
        if mid >= 0 and mid < size then
            return 0
        end
        return b - a > size and -a or (mid < 0 and -a or size - b)
    end
    for _, g in pairs(groups) do
        local b = g.box
        local dx = g.side and 0 or shift(b[1], b[3], to.w)
        local dy = shift(b[2], b[4], to.h)
        if dx ~= 0 or dy ~= 0 then
            for _, i in ipairs(g) do
                placed[i].el = Excalidraw.moved(placed[i].el, dx, dy)
            end
        end
    end
end

local function place(cre, todo, to)
    local placed, boxes = {}, {}
    for _, t in ipairs(todo) do
        local a = t.a
        if a.page then
            placed[#placed + 1] = { t = t, el = WordAnchor.placed(t.el, a, nil, nil, t.note.page, to, t.note.id) }
        else
            local key = a.from .. "\n" .. a.to
            if boxes[key] == nil then
                boxes[key] = FlowingPage.word_boxes(cre, a.from, a.to) or false
            end
            local b = boxes[key]
            if b then
                placed[#placed + 1] = { t = t,
                    el = WordAnchor.placed(t.el, a, b[1], b[2] ~= nil, t.note.page, to, t.note.id) }
            end
        end
    end
    keep_on_page(placed, to)
    local out = {}
    for i, p in ipairs(placed) do
        out[i] = p.el
    end
    return out
end

--[[
The ink of the notes `list` (candidates) that lies on `page` of the layout
shown, as a page note in memory whose page is the view, or nil when there
is none.
store, book  where the notes are
cache        a table of the caller's that keeps the notes loaded
debug        true to log how long it took
Fails (error) only when crengine does.
]]
function PlacedInk.note(document, layout, store, book, page, list, cache, debug)
    if not list[1] then
        return nil
    end
    local t0 = time.now()
    local todo = {}
    for _, note in ipairs(load(store, book, list, cache)) do
        local at = WordAnchor.places(note)
        for _, el in ipairs(note.elements) do
            local a = at[el]
            if a and page_of(document, layout, note, a) == page then
                todo[#todo + 1] = { el = el, a = a, note = note }
            end
        end
    end
    if not todo[1] then
        return nil
    end
    local size = FlowingPage.size()
    local ok, elements = FlowingPage.on_page(document, page, place, todo, size)
    if not ok then
        error(elements, 0)
    end
    if debug then
        logger.info("kobodraw: placing", #elements, "elements of other layouts on page", page, "took ms",
            time.to_ms(time.now() - t0))
    end
    if not elements[1] then
        return nil
    end
    local out = Ink.new_note{ id = "placed", page = { n = page, w = size.w, h = size.h, layout = layout } }
    out:apply_quiet(Ink.change({}, elements))
    return out
end

-- The page of the layout shown where the ink written last in the note `id`
-- of another layout lies, or nil when that has no place there.
function PlacedInk.last_page(document, layout, store, book, id)
    local note = store:load(id, book)
    if not (note and note.page) then
        return nil
    end
    local last
    for _, el in ipairs(note.elements) do
        if not Highlights.is(el) and not (last and (tonumber(el.updated) or 0) < (tonumber(last.updated) or 0)) then
            last = el
        end
    end
    local a = last and WordAnchor.places(note)[last]
    return a and page_of(document, layout, note, a) or nil
end

return PlacedInk
