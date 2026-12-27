--[[
Where an element of a page note of a flowing book lies in the book's text:
the word it was drawn at. The pure part: what an element carries, which
word is asked for, and where the element goes when that word lies
elsewhere. flowing_page.lua asks crengine for the words, page_overlay.lua
paints the ink of other layouts with it.

The idea of tying ink to the word under it comes from the KOReader plugin
ink-away; no code was copied.

An element carries customData.kobodraw_at, one of
  { from, to = the crengine xpointers of the word's start and end,
    box = { x, y, w, h } the word's box in the note's units as it was
          (of a word split over two lines the part nearest the element),
    split = true for such a word (left out otherwise),
    side = "left" or "right" when the element lies in that margin of the
           page or beside it: it follows its word up and down only and
           keeps its distance from that edge (left out otherwise),
    x, y = the element's x and y when this was written }
  { page = true, x, y }  no word was found (a page that is a picture): the
          element keeps its place on the page that holds the note's page
          anchor
The element's x and y are kept to see that it was moved since, here or on
the Mac (stale): it still goes by its old word, with its new distance,
until its own layout shows again and the word nearest to it is asked for.
customData travels with the element through undo, copies, the hub and
Obsidian, so nothing else has to know of it.

Excalidraw elements are never changed in place once they are in a note:
with() gives a changed copy.

No KOReader requires.
]]

local Book = require("kobodraw.book")
local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local Highlights = require("kobodraw.highlights")
local codec = require("kobodraw.jsoncodec")

local abs, max, min = math.abs, math.max, math.min

local WordAnchor = {}

-- The customData field.
WordAnchor.FIELD = "kobodraw_at"
-- An element that moved by more than this since its anchor was written is
-- stale.
WordAnchor.MOVED = 0.01
-- How much an element shrinks or grows at most with its word.
WordAnchor.SCALE_MIN, WordAnchor.SCALE_MAX = 0.5, 2
-- Ink that touches no word goes with the ink before it when they are at
-- most this many word heights apart (joins).
WordAnchor.NEAR = 1.5

-- The kinds of element that follow a word. A picture's file belongs to
-- the other note and a frame only marks a place, so they stay there.
local KINDS = { freedraw = true, line = true, arrow = true, rectangle = true, ellipse = true, diamond = true,
    text = true }

-- True for an element of the owner's that can follow a word.
function WordAnchor.follows(el)
    return KINDS[el.type] == true and not Highlights.is(el)
end

local function num(v)
    return type(v) == "number" and v == v and abs(v) < math.huge
end

local function is_box(b)
    return type(b) == "table" and num(b[1]) and num(b[2]) and num(b[3]) and num(b[4]) and b[3] > 0 and b[4] > 0
end

-- The anchor an element carries, or nil when it has none or a bad one.
function WordAnchor.of(el)
    local custom = el.customData
    local a = type(custom) == "table" and custom[WordAnchor.FIELD]
    if type(a) ~= "table" or not (num(a.x) and num(a.y)) then
        return nil
    end
    if a.page == true then
        return a
    end
    local range = Book.anchor({ from = a.from, to = a.to })
    if not (range and range.to and is_box(a.box)) then
        return nil
    end
    return a
end

-- True when the element was moved since its anchor `a` was written.
function WordAnchor.stale(el, a)
    return abs(el.x - a.x) > WordAnchor.MOVED or abs(el.y - a.y) > WordAnchor.MOVED
end

-- True for an element that should get an anchor: it can follow a word and
-- has no anchor or a stale one.
function WordAnchor.loose(el)
    if not WordAnchor.follows(el) then
        return false
    end
    local a = WordAnchor.of(el)
    return a == nil or WordAnchor.stale(el, a)
end

-- How many elements of a note have an anchor, stale or not, and how many
-- are loose.
function WordAnchor.counts(note)
    local placed, loose = 0, 0
    for _, el in ipairs(note.elements) do
        if WordAnchor.follows(el) then
            local a = WordAnchor.of(el)
            if a then
                placed = placed + 1
            end
            if not a or WordAnchor.stale(el, a) then
                loose = loose + 1
            end
        end
    end
    return placed, loose
end

-- Where to ask for the word of an element with the bounding box `box`
-- { x1, y1, x2, y2 } on a page { w, h } with the text margins { left,
-- right }: the middle of the box, kept on the page, and the side ("left"
-- or "right") when the box lies in a margin or beside the page.
function WordAnchor.point(box, page, margins)
    local x = max(0, min(page.w - 1, (box[1] + box[3]) / 2))
    local y = max(0, min(page.h - 1, (box[2] + box[4]) / 2))
    local side
    if box[3] <= margins.left then
        side = "left"
    elseif box[1] >= page.w - margins.right then
        side = "right"
    end
    return x, y, side
end

-- True when an element with the box `box` is more likely the underline of
-- the line above than a mark on the word { x, y, w, h } found under it:
-- flat, and in the top quarter of that word.
function WordAnchor.flat(box, word)
    local w, h = box[3] - box[1], box[4] - box[2]
    return h < word[4] / 2 and w > 3 * h and (box[2] + box[4]) / 2 < word[2] + word[4] / 4
end

local function gap(a1, a2, b1, b2)
    return max(0, b1 - a2, a1 - b2)
end

local function touches(box, word)
    return box[1] < word[1] + word[3] and box[3] > word[1] and box[2] < word[2] + word[4] and box[4] > word[2]
end

-- The outermost group an element is in, or nil.
local function group_of(el)
    return type(el.groupIds) == "table" and el.groupIds[#el.groupIds] or nil
end

-- True when the element `el` (bounding box `box`, the anchor `a` found for
-- it) goes with the element before it (`prev`, `prev_box`, `prev_a`),
-- by the same word: they are grouped, or `el` is the text of the shape
-- `prev`, or both touch no word and lie close together. So a remark
-- written in the margin or in empty space stays in one piece, while marks
-- on words next to each other each follow their own.
function WordAnchor.joins(el, box, a, prev, prev_box, prev_a)
    if a.page or prev_a.page then
        return false
    end
    if el.containerId == prev.id or (group_of(el) and group_of(el) == group_of(prev)) then
        return true
    end
    local near = WordAnchor.NEAR * a.box[4]
    return not touches(box, a.box) and not touches(prev_box, prev_a.box)
        and gap(box[1], box[3], prev_box[1], prev_box[3]) <= near
        and gap(box[2], box[4], prev_box[2], prev_box[4]) <= near
end

-- The anchor for an element from what was found: word = { from, to, box,
-- split, side }, another element's anchor (joins), or nil for no word.
function WordAnchor.make(el, word)
    local at = { x = Geometry.round(el.x, 2), y = Geometry.round(el.y, 2) }
    if not word then
        at.page = true
        return codec.object(at)
    end
    local b = word.box
    at.from, at.to, at.split, at.side = word.from, word.to, word.split and true or nil, word.side
    at.box = codec.array({ b[1], b[2], b[3], b[4] })
    return codec.object(at)
end

local function custom_with(el, anchor)
    local custom = {}
    if type(el.customData) == "table" and not codec.is_null(el.customData) then
        for k, v in pairs(el.customData) do
            custom[k] = v
        end
    end
    custom[WordAnchor.FIELD] = anchor
    return codec.object(custom)
end

-- A newer copy of an element of a note with `anchor` (nil for none).
function WordAnchor.with(el, anchor, now_ms)
    local copy = Excalidraw.revised(el, now_ms)
    copy.customData = custom_with(el, anchor)
    return copy
end

-- Gives a new element that is in no note yet its anchor, in place.
function WordAnchor.fresh(el, anchor)
    el.customData = custom_with(el, anchor)
end

local function clamp(k)
    return max(WordAnchor.SCALE_MIN, min(WordAnchor.SCALE_MAX, k))
end

--[[
The copy of an element with the anchor `a` for the layout shown.
now      the word's box { x, y, w, h } there (its first part on the page),
         nil for a page anchor
several  the word is split over two lines there
from, to the page { w, h } it was written on and the one it goes to
prefix   put before its id, with an underscore
A word's height gives the element's scale up and down, its width the one
sideways; a word split then or now has no width to go by.
]]
function WordAnchor.placed(el, a, now, several, from, to, prefix)
    local copy
    if a.page then
        local k = min(to.w / from.w, to.h / from.h)
        copy = Excalidraw.resized(el, { 0, 0, from.w, from.h }, { 0, 0, from.w * k, from.h * k })
    else
        local b = a.box
        local ky = clamp(now[4] / b[4])
        local kx = (a.split or several) and ky or clamp(now[3] / b[3])
        local y1, y2 = now[2], now[2] + b[4] * ky
        if a.side then
            -- Sideways it keeps its size and its distance from the edge.
            local e0, e1 = 0, 0
            if a.side == "right" then
                e0, e1 = from.w, to.w
            end
            copy = Excalidraw.resized(el, { e0, b[2], e0 + 1, b[2] + b[4] }, { e1, y1, e1 + 1, y2 })
        else
            copy = Excalidraw.resized(el, { b[1], b[2], b[1] + b[3], b[2] + b[4] },
                { now[1], y1, now[1] + b[3] * kx, y2 })
        end
    end
    copy.id = prefix .. "_" .. el.id
    if type(el.containerId) == "string" then
        copy.containerId = prefix .. "_" .. el.containerId
    end
    return copy
end

return WordAnchor
