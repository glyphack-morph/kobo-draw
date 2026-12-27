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

local FlowingPage = require("kobodraw.flowing_page")
local Ink = require("kobodraw.ink")
local WordAnchor = require("kobodraw.word_anchor")

local PlacedInk = {}

-- The notes of other layouts whose ink may lie on `page` of the layout
-- shown, named `layout`: those with ink that knows its word and whose own
-- page's text meets this page, { id, n (its own page), updated } in the
-- order of their ids. `notes` is Store:page_notes of the book. Empty for a
-- book with fixed pages (layout nil).
function PlacedInk.candidates(document, layout, notes, page)
    local out = {}
    if not layout then
        return out
    end
    for other, pages in pairs(notes) do
        if other ~= layout then
            for n, p in pairs(pages) do
                if (p.placed or 0) > 0 and p.anchor then
                    local a = FlowingPage.anchor_page(document, layout, p.anchor)
                    -- Without an end it was the last page of the book.
                    local b = a and a <= page and (p.anchor_to
                        and FlowingPage.anchor_page(document, layout, p.anchor_to) or document:getPageCount())
                    if b and page <= b then
                        out[#out + 1] = { id = p.id, n = n, updated = p.updated }
                    end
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
        parts[i] = c.id .. "@" .. tostring(c.updated)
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
        if not (e and e.updated == c.updated) then
            local note = store:load(c.id, book)
            e = note and note.page and { note = note, updated = c.updated } or nil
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

local function place(cre, todo, to)
    local out, boxes = {}, {}
    for _, t in ipairs(todo) do
        local a = t.a
        if a.page then
            out[#out + 1] = WordAnchor.placed(t.el, a, nil, nil, t.note.page, to, t.note.id)
        else
            local key = a.from .. "\n" .. a.to
            if boxes[key] == nil then
                boxes[key] = FlowingPage.word_boxes(cre, a.from, a.to) or false
            end
            local b = boxes[key]
            if b then
                out[#out + 1] = WordAnchor.placed(t.el, a, b[1], b[2] ~= nil, t.note.page, to, t.note.id)
            end
        end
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
        for _, el in ipairs(note.elements) do
            local a = WordAnchor.follows(el) and WordAnchor.of(el)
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
-- of another layout lies, or nil when none of it has a place.
function PlacedInk.last_page(document, layout, store, book, id)
    local note = store:load(id, book)
    if not (note and note.page) then
        return nil
    end
    for i = #note.elements, 1, -1 do
        local el = note.elements[i]
        local a = WordAnchor.follows(el) and WordAnchor.of(el)
        local page = a and page_of(document, layout, note, a)
        if page then
            return page
        end
    end
    return nil
end

return PlacedInk
