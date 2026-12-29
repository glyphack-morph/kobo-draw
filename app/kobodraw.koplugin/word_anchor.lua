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
    side = "left" or "right" when the element lies in the blank margin
           there or beside the page, or in empty space far from its word
           (aside): it follows its word up and down only and keeps its
           distance from that edge. false when it does not; left out by
           versions up to 0.26.2, which missed most of the blank margin
           (places finds that ink),
    x, y = the element's x and y when this was written }
  { page = true, x, y }  no word was found (a page that is a picture): the
          element keeps its place on the page that holds the note's page
          anchor
  { none = true, x, y }  the page has words but none near the element, and
          it lies on something else, such as a note at the foot of the page
          or a picture: nothing says where that is in another layout, so
          the element shows in its own only and the owner is told
An element without any anchor, added where its own layout does not show (in
the canvas on the picture of its page, or on the Mac), goes with an anchored
one of its note it was drawn onto or continues (places).
The element's x and y are kept to see that it was moved since, here or on
the Mac (stale): it still goes by its old word, with its new distance,
until its own layout shows again and the word nearest to it is asked for.
customData travels with the element through undo, copies, the hub and
Obsidian, so nothing else has to know of it.

Excalidraw elements are never changed in place once they are in a note:
with() gives a changed copy. Finding a word is no change of the drawing, so
that copy keeps the element's updated time and version: it never wins a
merge over an edit or a deletion made elsewhere meanwhile. An edit from
elsewhere that comes without the anchor gets it back (carry); one lost all
the same is found again when the element's layout shows.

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
-- Ink beside its word (aside), in word heights: farther than BESIDE it is in
-- empty space; in the margin, up to HUGGING it goes with the word all the
-- same, as a parenthesis before it, unless it is larger than LARGE, as a bar
-- or a remark.
WordAnchor.BESIDE, WordAnchor.HUGGING, WordAnchor.LARGE = 3, 1 / 3, 1.5
-- Strokes of handwriting (written_on): lifted at most this many
-- milliseconds apart, and at most this many word or stroke heights.
WordAnchor.WRITING_MS, WordAnchor.WRITING_GAP = 2000, 0.75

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
    if a.page == true or a.none == true then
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


-- Where to ask for the word of an element with the bounding box `box`
-- { x1, y1, x2, y2 } on a page { w, h }: the middle of the box, kept on the
-- page.
function WordAnchor.point(box, page)
    return max(0, min(page.w - 1, (box[1] + box[3]) / 2)), max(0, min(page.h - 1, (box[2] + box[4]) / 2))
end

-- The side of the page the middle of the box is on.
function WordAnchor.half(box, page)
    return (box[1] + box[3]) / 2 < page.w / 2 and "left" or "right"
end

-- The side an element with the box `box` keeps to when it lies beside its
-- word { x, y, w, h } and not with it: in the margin, which is what lies
-- outside `column`, the { left, right } edges of the page's text, or far
-- from the word; false when it goes with the word. Without the column what
-- is left of its nearest word counts as the margin: no text is there.
function WordAnchor.aside(box, word, page, column)
    local x, h = (box[1] + box[3]) / 2, word[4]
    local gap = max(word[1] - box[3], box[1] - word[1] - word[3])
    local margin = x < (column and column[1] or word[1]) or column and x > column[2]
    local size = max(box[4] - box[2], margin and box[3] - box[1] or 0)
    if gap > WordAnchor.BESIDE * h or margin and gap > WordAnchor.HUGGING * h
            or gap > -h / 4 and size > WordAnchor.LARGE * h then
        return WordAnchor.half(box, page)
    end
    return false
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

local function in_group(el, prev)
    return el.containerId == prev.id or (group_of(el) and group_of(el) == group_of(prev)) or false
end

-- True for a stroke that marks the word { x, y, w, h } it goes by: a closed
-- loop round the word's middle, or a line under or through it.
local function marks(el, box, word)
    local w, h = box[3] - box[1], box[4] - box[2]
    if w > 3 * h and w >= min(0.8 * word[3], 1.5 * word[4]) then
        return true
    end
    local last = el.points[#el.points]
    local mx, my = word[1] + word[3] / 2, word[2] + word[4] / 2
    return box[1] < mx and box[3] > mx and box[2] < my and box[4] > my
        and w >= 0.6 * word[3] and h >= 0.6 * word[4]
        and abs(last[1]) <= 0.4 * w and abs(last[2]) <= 0.6 * h
end

-- True when `el` goes on with the handwriting `prev` is part of: two pen
-- strokes lifted shortly after one another, side by side on one line (or a
-- dot over or under the other), neither a mark on its word.
local function written_on(el, box, a, prev, prev_box, prev_a)
    if el.type ~= "freedraw" or prev.type ~= "freedraw"
            or not (el.points and el.points[1] and prev.points and prev.points[1])
            or abs((tonumber(el.updated) or 0) - (tonumber(prev.updated) or 0)) > WordAnchor.WRITING_MS then
        return false
    end
    local h = box[4] - box[2]
    local reach = WordAnchor.WRITING_GAP * max(a.box[4], h, prev_box[4] - prev_box[2])
    if gap(box[1], box[3], prev_box[1], prev_box[3]) > reach then
        return false
    end
    local dot = max(h, box[3] - box[1]) <= 0.35 * a.box[4]
    if gap(box[2], box[4], prev_box[2], prev_box[4]) > (dot and reach or 0) then
        return false
    end
    return not marks(el, box, a.box) and not marks(prev, prev_box, prev_a.box)
end

-- True when the element `el` (bounding box `box`, the anchor `a` found for
-- it) goes with the element before it (`prev`, `prev_box`, `prev_a`),
-- by the same word: they are grouped, or `el` is the text of the shape
-- `prev`, or both touch no word and lie close together, or both are strokes
-- of one line of handwriting (written_on). So a remark written in the
-- margin, in empty space or over the text stays in one piece, while marks
-- on words next to each other each follow their own.
function WordAnchor.joins(el, box, a, prev, prev_box, prev_a)
    if not (a.box and prev_a.box) then
        return false
    end
    if in_group(el, prev) or written_on(el, box, a, prev, prev_box, prev_a) then
        return true
    end
    local near = WordAnchor.NEAR * a.box[4]
    return not touches(box, a.box) and not touches(prev_box, prev_a.box)
        and gap(box[1], box[3], prev_box[1], prev_box[3]) <= near
        and gap(box[2], box[4], prev_box[2], prev_box[4]) <= near
end

-- True when an element without an anchor (bounding box `box`) goes with the
-- anchored one `donor`: grouped or its text, drawn onto it, or close to it
-- with both off the donor's word. On a page without words every element
-- keeps its place on the page.
local function borrows(el, box, donor, donor_box, a)
    if a.page or in_group(el, donor) or in_group(donor, el) then
        return true
    end
    local gx = gap(box[1], box[3], donor_box[1], donor_box[3])
    local gy = gap(box[2], box[4], donor_box[2], donor_box[4])
    if gx == 0 and gy == 0 then
        return true
    end
    local near = WordAnchor.NEAR * a.box[4]
    return gx <= near and gy <= near and not touches(box, a.box) and not touches(donor_box, a.box)
end

-- Gives the anchors `at` of a note that do not say whether their element is
-- in the margin (`side` left out) the side it is on, all ink of one word as
-- one, so a remark stays in one piece.
local function old_sides(note, at)
    local boxes, sided = {}, {}
    for el, a in pairs(at) do
        if a.box and a.side == nil then
            local b, all = note:bbox(el), boxes[a.from]
            boxes[a.from] = all and { min(all[1], b[1]), min(all[2], b[2]), max(all[3], b[3]), max(all[4], b[4]) } or b
        end
    end
    for el, a in pairs(at) do
        local side = boxes[a.from] and a.side == nil and WordAnchor.aside(boxes[a.from], a.box, note.page)
        if side then
            sided[a] = sided[a] or setmetatable({ side = side }, { __index = a })
            at[el] = sided[a]
        end
    end
end

-- The anchor each element of a note goes by in another layout: its own, or
-- that of an element it goes with when it has none (borrows; one that goes
-- with such an element too). Returns { [element] = anchor } and how many
-- things of the owner's have no place there: such elements, pictures and
-- the like. Frames only mark a place and are not counted.
function WordAnchor.places(note)
    local at, lost, bare, donors = {}, 0, {}, {}
    for _, el in ipairs(note.elements) do
        if WordAnchor.follows(el) then
            local a = WordAnchor.of(el)
            if not a then
                bare[#bare + 1] = el
            elseif a.none then
                lost = lost + 1
            else
                at[el] = a
                donors[#donors + 1] = el
            end
        elseif el.type ~= "frame" and not Highlights.is(el) then
            lost = lost + 1
        end
    end
    if not donors[1] then
        return at, lost + #bare
    end
    old_sides(note, at)
    for _, el in ipairs(bare) do
        local box = note:bbox(el)
        for i = #donors, 1, -1 do
            local donor = donors[i]
            if borrows(el, box, donor, note:bbox(donor), at[donor]) then
                at[el] = at[donor]
                donors[#donors + 1] = el
                break
            end
        end
        if not at[el] then
            lost = lost + 1
        end
    end
    return at, lost
end

-- How many elements of a note have a place in other layouts (places), how
-- many are loose, and how many have no place.
function WordAnchor.counts(note)
    local at, lost = WordAnchor.places(note)
    local placed, loose = 0, 0
    for _, el in ipairs(note.elements) do
        if at[el] then
            placed = placed + 1
        end
        if WordAnchor.loose(el) then
            loose = loose + 1
        end
    end
    return placed, loose, lost
end

-- The anchor for an element from what was found: word = { from, to, box,
-- split, side }, another element's anchor (joins), false for ink that lies
-- on something else than words, or nil for a page without words.
function WordAnchor.make(el, word)
    local at = { x = Geometry.round(el.x, 2), y = Geometry.round(el.y, 2) }
    if not word then
        at[word == false and "none" or "page"] = true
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

-- A copy of an element of a note with `anchor`, of the same version.
function WordAnchor.with(el, anchor)
    local copy = setmetatable({}, getmetatable(el))
    for k, v in pairs(el) do
        copy[k] = v
    end
    copy.customData = custom_with(el, anchor)
    return copy
end

-- `el`, a copy from elsewhere that takes the place of `old` in a note and
-- is in none yet, keeps the anchor of `old` when it has none, in place.
-- Moved since, it is stale and still goes by its old word.
function WordAnchor.carry(old, el)
    local a = WordAnchor.of(old)
    if a and WordAnchor.follows(el) and not WordAnchor.of(el) then
        el.customData = custom_with(el, a)
    end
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
