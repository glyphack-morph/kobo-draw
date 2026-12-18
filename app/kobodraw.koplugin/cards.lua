--[[
Cards: drawings attached to a part of a book, kept in the book's note.

Card k is a column of its own: it starts at y = 0 and grows downward, at
its own x range, with a gap to the next column, so every card can grow
without meeting another. A new column goes right of everything in the
note, so it never lands on ink drawn before. Its header sits at the top of the column: a small
label (chapter and page) and the quote wrapped to the column width, or a
picture of the page in place of the quote. The header elements are made
locked: the eraser, a resting pen and the lasso pass through them, a
header picture included (Selection.picture), and only a tap with Select
picks one, for Unlock in the selection's menu (Selection.locked). An
unlocked part still belongs to its card (its title, its link, the list
of cards) but no longer to the header: the pinned header and the start
of the drawing area follow the locked parts only, and Lock makes it a
header part again. Each carries
  customData.kobodraw_card = { id, x, w, part, hl, pic }
    id    the card's id
    x, w  the column's left edge and width in canvas units, fixed when
          the card is made
    part  "label", "quote" or "picture"
    hl    the KOReader highlight the card belongs to, or nil:
          { datetime, page, pos0, pos1, boxes } with pos0 and pos1
          xpointers for reflowable books, or { x, y } on page `page` for
          PDFs; there boxes are KOReader's word boxes of the text
          ({ x, y, w, h } in page units), so the same words selected
          again find the card even when their highlight was deleted
    pic   the picture of the book a long press made the card of, or nil:
          { key } for a picture of a reflowable book (the key of
          book_pictures.lua), or { page, rect = { x0, y0, x1, y1 } } for
          a part of a page of a PDF, in page units
  customData.kobodraw_ref = the place in the book (book.lua)
The list of cards is derived from these elements; there is no registry
that could drift. Below the header the drawing area starts at `top`.

The card screen shows the header pinned at the top and the column under it
at a scale where the column fills the screen width; Cards.layout and
Cards.clamp do its arithmetic.

No KOReader requires.
]]

local Book = require("kobodraw.book")
local Excalidraw = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local Cards = {}

-- Header look, in canvas units.
Cards.PAD = 24
Cards.LABEL_SIZE = 20
Cards.LABEL_COLOR = "#868e96"
Cards.QUOTE_SIZE = 28
Cards.QUOTE_COLOR = "#1e1e1e"
Cards.LABEL_GAP = 8
-- Space between the header and the start of the drawing area.
Cards.TOP_GAP = 32
-- Space between two columns.
Cards.COLUMN_GAP = 240

-- The card screen, in screen pixels: the margin of the pinned header on
-- the side of the toolbar (its toggles lie there), the padding around its content, the
-- separator under it and the share of the screen height it may take
-- before it is cut off.
Cards.HEADER_LEFT = 76
Cards.HEADER_PAD = 12
Cards.SEPARATOR = 3
Cards.HEADER_SHARE = 0.4
Cards.PICTURE_SHARE = 0.45

local function str(v)
    return type(v) == "string" and v ~= "" and v or nil
end

-- A new card id.
function Cards.new_id(now, random)
    random = random or math.random
    return string.format("c%d-%04d", now, random(0, 9999))
end

-- Word wrap of `text` to lines no wider than `width` at `size`, with
-- `measure(line, size)` giving a line's width. Existing line breaks stay,
-- blank lines go; a word longer than a line is cut between characters.
-- Returns the text with the lines joined by "\n".
function Cards.wrap(text, width, size, measure)
    local out = {}
    text = tostring(text or ""):gsub("\r\n?", "\n")
    for para in (text .. "\n"):gmatch("(.-)\n") do
        local line = ""
        for word in para:gmatch("%S+") do
            local try = line == "" and word or (line .. " " .. word)
            if measure(try, size) <= width then
                line = try
            else
                if line ~= "" then
                    out[#out + 1] = line
                end
                line = word
                -- Cut a word that is too long on its own.
                while measure(line, size) > width do
                    local cut = 1
                    for i = 2, #line do
                        local b = line:byte(i)
                        if b < 0x80 or b >= 0xC0 then
                            if measure(line:sub(1, i - 1), size) > width then
                                break
                            end
                            cut = i - 1
                        end
                    end
                    -- Never cut inside a character.
                    while cut < #line do
                        local b = line:byte(cut + 1)
                        if b < 0x80 or b >= 0xC0 then
                            break
                        end
                        cut = cut + 1
                    end
                    out[#out + 1] = line:sub(1, cut)
                    line = line:sub(cut + 1)
                end
            end
        end
        if line ~= "" then
            out[#out + 1] = line
        end
    end
    return table.concat(out, "\n")
end

-- The highlight link of a card as plain values, or nil.
function Cards.link(hl)
    if type(hl) ~= "table" then
        return nil
    end
    local function pos(p)
        if type(p) == "string" then
            return p
        end
        if type(p) == "table" and tonumber(p.x) and tonumber(p.y) then
            return { x = tonumber(p.x), y = tonumber(p.y) }
        end
        return nil
    end
    local link = {
        datetime = str(hl.datetime),
        page = tonumber(hl.page) or str(hl.page),
        pos0 = pos(hl.pos0),
        pos1 = pos(hl.pos1),
        boxes = Cards.boxes(hl.boxes),
    }
    if not (link.datetime or link.pos0) then
        return nil
    end
    return link
end

-- A list of word boxes { x, y, w, h } as plain numbers, or nil when it is
-- not one.
function Cards.boxes(list)
    if type(list) ~= "table" or #list == 0 then
        return nil
    end
    local out = {}
    for i, b in ipairs(list) do
        local x, y, w, h = type(b) == "table" and tonumber(b.x), type(b) == "table" and tonumber(b.y),
            type(b) == "table" and tonumber(b.w), type(b) == "table" and tonumber(b.h)
        if not (x and y and w and h) then
            return nil
        end
        out[i] = { x = x, y = y, w = w, h = h }
    end
    return out
end

-- How far apart, in page units, two word boxes may be and still be the
-- same: KOReader writes its settings with 14 digits.
local BOX_SLACK = 0.01

-- True when two lists of word boxes { x, y, w, h } are the same.
function Cards.same_boxes(a, b)
    a, b = Cards.boxes(a), Cards.boxes(b)
    if not (a and b) or #a ~= #b then
        return false
    end
    for i = 1, #a do
        for __, k in ipairs({ "x", "y", "w", "h" }) do
            if math.abs(a[i][k] - b[i][k]) > BOX_SLACK then
                return false
            end
        end
    end
    return true
end

local function encode_link(link)
    if not link then
        return nil
    end
    local function pos(p)
        if type(p) == "table" then
            return codec.object({ x = p.x, y = p.y })
        end
        return p
    end
    local boxes
    if link.boxes then
        boxes = {}
        for i, b in ipairs(link.boxes) do
            boxes[i] = codec.object({ x = b.x, y = b.y, w = b.w, h = b.h })
        end
        boxes = codec.array(boxes)
    end
    return codec.object({ datetime = link.datetime, page = link.page, pos0 = pos(link.pos0), pos1 = pos(link.pos1),
        boxes = boxes })
end

-- The picture a card was made of as plain values, or nil: { key }, or
-- { page, rect = { x0, y0, x1, y1 } }.
function Cards.pic(p)
    if type(p) ~= "table" then
        return nil
    end
    if str(p.key) then
        return { key = p.key }
    end
    local page, r = tonumber(p.page), p.rect
    if not (page and type(r) == "table") then
        return nil
    end
    local x0, y0, x1, y1 = tonumber(r[1]), tonumber(r[2]), tonumber(r[3]), tonumber(r[4])
    if not (x0 and y0 and x1 and y1 and x1 > x0 and y1 > y0) then
        return nil
    end
    return { page = page, rect = { x0, y0, x1, y1 } }
end

local function encode_pic(pic)
    if not pic then
        return nil
    end
    if pic.key then
        return codec.object({ key = pic.key })
    end
    local r = pic.rect
    return codec.object({ page = pic.page, rect = codec.array({ r[1], r[2], r[3], r[4] }) })
end

local function same_pos(a, b)
    if type(a) == "table" and type(b) == "table" then
        return a.x == b.x and a.y == b.y
    end
    return a ~= nil and a == b
end

-- True when a highlight link (from KOReader's annotation or selection)
-- names the same highlight as a card's link: the same datetime, or else
-- the same page and positions, or in a PDF the same page and word boxes.
function Cards.same_link(a, b)
    a, b = Cards.link(a), Cards.link(b)
    if not (a and b) then
        return false
    end
    if a.datetime and b.datetime and a.datetime == b.datetime then
        return true
    end
    if type(a.pos0) == "table" and a.page ~= b.page then
        return false
    end
    return (same_pos(a.pos0, b.pos0) and same_pos(a.pos1, b.pos1)) or Cards.same_boxes(a.boxes, b.boxes)
end

-- The card data of a header element, or nil.
function Cards.data_of(el)
    local data = type(el) == "table" and el.customData
    local c = type(data) == "table" and data.kobodraw_card
    if type(c) ~= "table" or not str(c.id) or not tonumber(c.x) or not (tonumber(c.w) and tonumber(c.w) > 0) then
        return nil
    end
    return c
end

-- Every card of a note, left to right: { id, x, w, ref, hl, pic, label,
-- quote, picture (header elements), elements (all header elements),
-- bottom (the canvas y under the locked header elements), top (where the
-- drawing area starts) }. A card with every part unlocked keeps a header
-- of padding only.
function Cards.list(note)
    local by_id, out = {}, {}
    for _, el in ipairs(note.elements) do
        local c = Cards.data_of(el)
        if c then
            local card = by_id[c.id]
            if not card then
                card = { id = c.id, x = tonumber(c.x), w = tonumber(c.w), elements = {}, bottom = 0 }
                by_id[c.id] = card
                out[#out + 1] = card
            end
            card.elements[#card.elements + 1] = el
            card.ref = card.ref or Book.ref_of(el)
            card.hl = card.hl or Cards.link(c.hl)
            card.pic = card.pic or Cards.pic(c.pic)
            if c.part == "label" or c.part == "quote" or c.part == "picture" then
                card[c.part] = el
            end
            -- An unlocked part keeps the card, its title and its link, but
            -- the pinned header no longer reaches down to it.
            local h = tonumber(el.height) or 0
            if el.locked == true and el.y + h > card.bottom then
                card.bottom = el.y + h
            end
        end
    end
    for _, card in ipairs(out) do
        card.bottom = card.bottom + Cards.PAD / 2
        card.top = card.bottom + Cards.TOP_GAP
    end
    table.sort(out, function(a, b) return a.x < b.x end)
    return out
end

function Cards.get(note, id)
    for _, card in ipairs(Cards.list(note)) do
        if card.id == id then
            return card
        end
    end
    return nil
end

-- The card whose header holds the canvas point, or nil.
function Cards.header_at(cards, cx, cy)
    for _, card in ipairs(cards) do
        if cx >= card.x and cx <= card.x + card.w and cy >= 0 and cy <= card.bottom then
            return card
        end
    end
    return nil
end

-- True when a canvas box starts inside a card's column.
function Cards.in_column(cards, box)
    for _, card in ipairs(cards) do
        if box[1] >= card.x and box[1] <= card.x + card.w and box[2] >= 0 then
            return true
        end
    end
    return false
end

-- The card of a highlight, or nil.
function Cards.find_link(cards, hl)
    for _, card in ipairs(cards) do
        if card.hl and Cards.same_link(card.hl, hl) then
            return card
        end
    end
    return nil
end

-- The newest card made of a picture, or nil. `probe` is { key } for a
-- picture of a reflowable book, or { page, x, y } for a point on a page
-- of a PDF, which finds a card whose rect on that page holds the point.
-- New cards go to the right of the others, so the newest is the last.
function Cards.find_picture(cards, probe)
    for i = #cards, 1, -1 do
        local pic = cards[i].pic
        if pic and probe.key then
            if pic.key == probe.key then
                return cards[i]
            end
        elseif pic and pic.page and pic.page == probe.page and probe.x and probe.y then
            local r = pic.rect
            if probe.x >= r[1] and probe.x <= r[3] and probe.y >= r[2] and probe.y <= r[4] then
                return cards[i]
            end
        end
    end
    return nil
end

-- Left edge of the next card's column: a column gap to the right of the
-- other columns and of `content` (optional), the box around every element
-- of the note (Note:content_box), so a new card never lands on ink drawn
-- before, in the note itself or past a column's edge.
function Cards.next_x(cards, content)
    local x = content and content[3] + Cards.COLUMN_GAP or nil
    for _, card in ipairs(cards) do
        local right = card.x + card.w + Cards.COLUMN_GAP
        if not x or right > x then
            x = right
        end
    end
    return x or 0
end

-- The first words of a card's quote on one line, for lists and dialogs.
function Cards.title(card, n)
    local text = card.quote and card.quote.originalText or card.quote and card.quote.text
    if text and text ~= "" then
        return Book.short(text, n or 60)
    end
    if card.picture or card.pic then
        return "Picture"
    end
    return card.ref and Book.label(card.ref) or card.id
end

-- The header elements of a new card. args:
--   id, x, w     card id, column left edge and width
--   ref          the place in the book (book.lua)
--   hl           the highlight link, or nil
--   pic          the picture of the book the card is made of, or nil
--   quote        the text to quote, or nil
--   picture      { file_id, w, h } (pixel size) for a picture header
--   picture_max  the highest the header picture may be, in canvas units
--   next_id(type), next_seed(), now_ms
--   measure(line, size)  the width of a line of text
-- Returns the list of elements, label first.
function Cards.header(args)
    local x0, w, pad = args.x, args.w, Cards.PAD
    local data = function(part)
        return codec.object({
            kobodraw = true,
            kobodraw_card = codec.object({ id = args.id, x = x0, w = w, part = part, hl = encode_link(Cards.link(args.hl)),
                pic = encode_pic(Cards.pic(args.pic)) }),
            kobodraw_ref = Book.encode_ref(args.ref),
        })
    end
    local function lock(el, part)
        el.locked = true
        el.customData = data(part)
        return el
    end
    local inner = w - 2 * pad
    local label_text = Cards.wrap(Book.label(args.ref), inner, Cards.LABEL_SIZE, args.measure)
    local label = Excalidraw.text(args.next_id("text"), Cards.LABEL_COLOR, x0 + pad, pad, label_text,
        Cards.LABEL_SIZE, args.next_seed(), args.now_ms)
    label.width = Cards.text_width(label_text, Cards.LABEL_SIZE, args.measure)
    local out = { lock(label, "label") }
    local y = label.y + label.height + Cards.LABEL_GAP
    local quote = str(args.quote)
    if args.picture then
        local p = args.picture
        local scale = math.min(inner / p.w, (args.picture_max or math.huge) / p.h)
        local pw, ph = p.w * scale, p.h * scale
        local el = Excalidraw.image(args.next_id("image"), p.file_id, x0 + pad + (inner - pw) / 2, y, pw, ph,
            args.next_seed(), args.now_ms)
        out[#out + 1] = lock(el, "picture")
    elseif quote then
        local text = Cards.wrap(quote, inner, Cards.QUOTE_SIZE, args.measure)
        local el = Excalidraw.text(args.next_id("text"), Cards.QUOTE_COLOR, x0 + pad, y, text, Cards.QUOTE_SIZE,
            args.next_seed(), args.now_ms)
        el.originalText = quote
        el.width = Cards.text_width(text, Cards.QUOTE_SIZE, args.measure)
        out[#out + 1] = lock(el, "quote")
    end
    return out
end

-- The width of the widest line of a text.
function Cards.text_width(text, size, measure)
    local w = 1
    for line in (text .. "\n"):gmatch("(.-)\n") do
        w = math.max(w, measure(line, size))
    end
    return w
end

-- The highest a header picture may be, in canvas units, for a card of
-- width w on a screen of sw by sh pixels: what the card screen gives the
-- header for a picture, less the label above it.
function Cards.picture_max(w, sw, sh)
    local hscale = (sw - Cards.HEADER_LEFT - 2 * Cards.HEADER_PAD) / w
    local label = Cards.PAD + Cards.LABEL_SIZE * 1.25 + Cards.LABEL_GAP + Cards.PAD / 2
    local room = math.floor(Cards.PICTURE_SHARE * sh) - Cards.HEADER_PAD - 1
    return math.max(1, math.floor(room / hscale - label))
end

-- Where a picture of pw by ph pixels goes at the top of a card's drawing
-- area, as wide as the column inside its padding: { x, y, w, h }.
function Cards.picture_box(card, pw, ph)
    local inner = card.w - 2 * Cards.PAD
    local h = inner * ph / pw
    return { x = card.x + Cards.PAD, y = card.top, w = inner, h = h }
end

-- The card screen.

-- Where everything goes on the card screen of `card`, for a screen of sw
-- by sh pixels with the open bars taking `top` pixels at the top and
-- `side` at the left, or at the right with `bars_right`. The header keeps
-- its HEADER_LEFT margin on that side. Returns
--   header  { x, y, w, h } the pinned header pane
--   sep     y of the separator under it
--   pane    { x, y, w, h } the drawing pane
--   hview   { x, y, scale } the view of the header pane
--   scale   the zoom of the drawing pane: the column fills its width
--   x       the view x of the drawing pane
--   min_y   the smallest view y: the start of the drawing area at the
--           top of the pane
--   cut     true when the header is too tall for its share and is cut
-- A picture header is never cut: where it does not fit at the column's
-- width, as on a screen turned since the card was made, it is drawn
-- smaller, centred over the column.
function Cards.layout(card, sw, sh, top, side, bars_right)
    local hpad, margin = Cards.HEADER_PAD, math.max(Cards.HEADER_LEFT, side)
    -- The left edge of the header's content and of the drawing pane.
    local hleft, left = margin, side
    if bars_right then
        hleft, left = 0, 0
    end
    local hscale = (sw - margin - 2 * hpad) / card.w
    local share = card.picture and Cards.PICTURE_SHARE or Cards.HEADER_SHARE
    local room = math.floor(sh * share)
    if card.picture and card.bottom * hscale + hpad > room then
        hscale = math.max(1e-3, (room - hpad - 1) / card.bottom)
    end
    local want = math.ceil(card.bottom * hscale) + hpad
    local hh = math.min(want, room)
    local sep = top + hh
    local pane_y = sep + Cards.SEPARATOR
    local pane_w = sw - side
    local scale = pane_w / card.w
    return {
        header = { 0, top, sw, hh },
        sep = sep,
        pane = { left, pane_y, pane_w, sh - pane_y },
        hview = { x = card.x + card.w / 2 - (2 * hleft + sw - margin) / (2 * hscale), y = -top / hscale,
            scale = hscale },
        scale = scale,
        x = card.x - left / scale,
        min_y = card.top - pane_y / scale,
        cut = want > room,
    }
end

-- Puts a view of the drawing pane back inside what the card screen
-- allows: the column's zoom and position, and never above the start of
-- the drawing area. Returns true when it changed anything.
function Cards.clamp(view, layout)
    local x, y, scale = view.x, view.y, view.scale
    view.scale = layout.scale
    view.x = layout.x
    if view.y < layout.min_y then
        view.y = layout.min_y
    end
    return view.x ~= x or view.y ~= y or view.scale ~= scale
end

return Cards
