local T = require("helper")
local Book = require("kobodraw.book")
local Cards = require("kobodraw.cards")
local Geometry = require("kobodraw.geometry")
local Ink = require("kobodraw.ink")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

-- Every character is half the font size wide.
local function measure(line, size)
    local n = 0
    for i = 1, #line do
        local b = line:byte(i)
        if b < 0x80 or b >= 0xC0 then n = n + 1 end
    end
    return n * size / 2
end

local REF = Book.ref({ file = "/b.epub", id = "md5", title = "Rose", page = 41, xp = "/body/p[3]", chapter = "Prime" })

local function new_note()
    return Ink.new_note{ id = "n1", created = 1, updated = 1, clock = function() return 1000 end }
end

-- Adds a card to a note the way the plugin does and returns its id.
local function add_card(note, args)
    local cards = Cards.list(note)
    local id = args.id or ("c" .. (#cards + 1))
    local els = Cards.header{
        id = id, x = Cards.next_x(cards), w = args.w or 600, ref = args.ref or REF, hl = args.hl, pic = args.pic,
        quote = args.quote, picture = args.picture, picture_max = args.picture_max,
        next_id = function(t) return note:next_id(t) end,
        next_seed = function() return note:next_seed() end,
        now_ms = 5, measure = measure,
    }
    note:apply(Ink.change({}, els))
    return id
end

T.case("wrapping keeps words whole, cuts long ones and keeps line breaks", function()
    -- Size 2: one unit per character, width 10.
    T.eq(Cards.wrap("the quick brown fox jumps", 10, 2, measure), "the quick\nbrown fox\njumps")
    T.eq(Cards.wrap("abcdefghijklmnopqrstuvwxyz", 10, 2, measure), "abcdefghij\nklmnopqrst\nuvwxyz")
    T.eq(Cards.wrap("one\n\ntwo  three", 10, 2, measure), "one\ntwo three")
    -- A multi-byte character is never cut in half.
    local w = Cards.wrap(string.rep("é", 12), 10, 2, measure)
    T.eq(w, string.rep("é", 10) .. "\n" .. string.rep("é", 2))
    T.eq(Cards.wrap("", 10, 2, measure), "")
end)

T.case("a card's header is a locked label and quote that carry the card", function()
    local note = new_note()
    local hl = { datetime = "2026-12-08 10:00:00", page = "/body/p[3]", pos0 = "/body/p[3]/text().0",
        pos1 = "/body/p[3]/text().50" }
    local id = add_card(note, { quote = "Stat rosa pristina nomine, nomina nuda tenemus.", hl = hl })
    T.eq(#note.elements, 2)
    for _, el in ipairs(note.elements) do
        T.eq(el.locked, true)
        T.truthy(Ink.validate_element(el))
    end
    -- Survives an encode round trip.
    local back = assert(Ink.note_from_table(codec.decode(codec.encode(note:to_table()))))
    local cards = Cards.list(back)
    T.eq(#cards, 1)
    local card = cards[1]
    T.eq(card.id, id)
    T.eq(card.x, 0)
    T.eq(card.w, 600)
    T.same(card.ref, REF)
    T.same(card.hl, hl)
    T.eq(card.label.text, "Ch. Prime, p. 41")
    T.eq(card.quote.originalText, "Stat rosa pristina nomine, nomina nuda tenemus.")
    T.truthy(card.quote.y > card.label.y + card.label.height)
    -- The quote is wrapped to the column less its padding.
    for line in (card.quote.text .. "\n"):gmatch("(.-)\n") do
        T.truthy(measure(line, Cards.QUOTE_SIZE) <= 600 - 2 * Cards.PAD, line)
    end
    T.truthy(card.top > card.bottom)
    T.near(card.bottom, card.quote.y + card.quote.height + Cards.PAD / 2, 1e-9)
    T.eq(Cards.title(card, 12), "Stat rosa...")
end)

T.case("a new column goes clear of every element, cards or not", function()
    local note = new_note()
    T.eq(Cards.next_x({}, note:content_box()), 0, "an empty note")
    note:apply(Ink.change({}, { X.freedraw("s1", "#1e1e1e", 2, { 100, 500 }, { 20, 300 }, {}) }))
    local right = note:content_box()[3]
    T.truthy(right >= 500, "the stroke reaches x 500")
    T.eq(Cards.next_x(Cards.list(note), note:content_box()), right + Cards.COLUMN_GAP, "right of the ink")
    add_card(note, { quote = "first" })
    local cards = Cards.list(note)
    T.eq(cards[1].x, 0, "the helper puts it at 0")
    T.eq(Cards.next_x(cards, note:content_box()), math.max(right, 600) + Cards.COLUMN_GAP,
        "right of the column or the ink, whichever ends later")
end)

T.case("a PDF card keeps the word boxes of its text and is found by them", function()
    local note = new_note()
    local boxes = { { x = 72.25, y = 300.1, w = 400.5, h = 12.7 }, { x = 72.25, y = 316.1, w = 120, h = 12.7 } }
    add_card(note, { quote = "pdf", hl = { datetime = "d9", page = 4, pos0 = { x = 80, y = 305 }, pos1 = { x = 180, y = 320 },
        boxes = boxes } })
    local back = Cards.list(Ink.note_from_table(codec.decode(codec.encode(note:to_table()))))
    T.same(back[1].hl.boxes, boxes, "kept in the file")
    -- The same words selected again: other positions, the same boxes.
    local again = { page = 4, pos0 = { x = 76, y = 303 }, pos1 = { x = 185, y = 322 },
        boxes = { { x = 72.25, y = 300.1, w = 400.5, h = 12.7 }, { x = 72.25, y = 316.1000000001, w = 120, h = 12.7 } } }
    T.eq(Cards.find_link(back, again).id, "c1")
    again.page = 5
    T.eq(Cards.find_link(back, again), nil, "another page")
    again.page, again.boxes = 4, { boxes[1] }
    T.eq(Cards.find_link(back, again), nil, "other words")
    T.truthy(Cards.same_boxes(boxes, { boxes[1], boxes[2] }))
    T.falsy(Cards.same_boxes(boxes, {}))
end)

T.case("columns sit side by side and are found by point, box and highlight", function()
    local note = new_note()
    add_card(note, { quote = "first", hl = { datetime = "d1", pos0 = "a", pos1 = "b" } })
    add_card(note, { quote = "second", hl = { page = 4, pos0 = { x = 1, y = 2 }, pos1 = { x = 3, y = 4 } } })
    -- A free stroke does not make a card.
    note:apply(Ink.change({}, { X.freedraw("s1", "#1e1e1e", 2, { 10, 20 }, { -50, -40 }, {}) }))
    local cards = Cards.list(note)
    T.eq(#cards, 2)
    T.eq(cards[2].x, 600 + Cards.COLUMN_GAP)
    T.eq(Cards.next_x(cards), 2 * (600 + Cards.COLUMN_GAP))
    T.eq(Cards.header_at(cards, 700, 10), nil)
    T.eq(Cards.header_at(cards, 900, 10).id, "c2")
    T.eq(Cards.header_at(cards, 900, cards[2].bottom + 1), nil)
    T.truthy(Cards.in_column(cards, { 100, 5000, 200, 5100 }))
    T.falsy(Cards.in_column(cards, { 100, -50, 200, 0 }))
    T.falsy(Cards.in_column(cards, { 700, 10, 800, 20 }))
    -- Highlights match by datetime, or by page and positions.
    T.eq(Cards.find_link(cards, { datetime = "d1", pos0 = "x", pos1 = "y" }).id, "c1")
    T.eq(Cards.find_link(cards, { pos0 = "a", pos1 = "b" }).id, "c1")
    T.eq(Cards.find_link(cards, { page = 4, pos0 = { x = 1, y = 2, page = 4 }, pos1 = { x = 3, y = 4 } }).id, "c2")
    T.eq(Cards.find_link(cards, { page = 5, pos0 = { x = 1, y = 2 }, pos1 = { x = 3, y = 4 } }), nil)
    T.eq(Cards.find_link(cards, { datetime = "d9", pos0 = "a", pos1 = "c" }), nil)
    T.eq(Cards.get(note, "c2").x, cards[2].x)
end)

T.case("a picture header is scaled to the column and kept low enough", function()
    local note = new_note()
    add_card(note, { picture = { file_id = "f1", w = 1000, h = 3000 }, picture_max = 700 })
    local card = Cards.list(note)[1]
    local pic = card.picture
    T.eq(pic.type, "image")
    T.eq(pic.fileId, "f1")
    T.near(pic.height, 700, 1e-9)
    T.near(pic.width, 700 / 3, 1e-9)
    -- Centred in the column.
    T.near(pic.x + pic.width / 2, 300, 1e-9)
    T.eq(card.quote, nil)
    T.eq(Cards.title(card), "Picture")
    add_card(note, { picture = { file_id = "f2", w = 2000, h = 100 } })
    T.near(Cards.list(note)[2].picture.width, 600 - 2 * Cards.PAD, 1e-9)
end)

T.case("the card screen pins the header and fits the column to the width", function()
    local note = new_note()
    add_card(note, { quote = "short" })
    local card = Cards.list(note)[1]
    local L = Cards.layout(card, 1200, 1600, 0, 0)
    T.eq(L.scale, 2)
    T.eq(L.header[2], 0)
    T.falsy(L.cut)
    T.eq(L.pane[2], L.sep + Cards.SEPARATOR)
    T.eq(L.pane[1], 0)
    T.eq(L.pane[3], 1200)
    -- The column's left edge sits at the pane's left edge; the drawing
    -- area starts at the pane's top.
    local view = Geometry.Viewport.new(-500, -900, 0.3)
    T.truthy(Cards.clamp(view, L))
    local sx, sy = view:to_screen(card.x, card.top)
    T.near(sx, 0, 1e-9)
    T.near(sy, L.pane[2], 1e-9)
    local rx = view:to_screen(card.x + card.w, card.top)
    T.near(rx, 1200, 1e-9)
    -- Scrolling down is kept, sideways and zoom are not.
    view.y, view.x, view.scale = view.y + 300, 7, 1
    Cards.clamp(view, L)
    T.near(select(2, view:to_screen(card.x, card.top)), L.pane[2] - 600, 1e-9)
    T.near(view:to_screen(card.x, 0), 0, 1e-9)
    T.falsy(Cards.clamp(view, L))
    -- The header pane shows the header right of the toggles.
    local hv = Geometry.Viewport.new(L.hview.x, L.hview.y, L.hview.scale)
    T.near(hv:to_screen(card.x, 0), Cards.HEADER_LEFT + Cards.HEADER_PAD, 1e-9)
    T.near(hv:to_screen(card.x + card.w, 0), 1200 - Cards.HEADER_PAD, 1e-9)
    T.near(select(2, hv:to_screen(card.x, 0)), 0, 1e-9)
    -- With the top bar and side bar open everything moves along.
    local L2 = Cards.layout(card, 1200, 1600, 76, 76)
    T.eq(L2.header[2], 76)
    T.eq(L2.pane[1], 76)
    T.near(L2.scale, (1200 - 76) / 600, 1e-9)
    T.near(select(2, Geometry.Viewport.new(L2.hview.x, L2.hview.y, L2.hview.scale):to_screen(card.x, 0)), 76, 1e-9)
end)

T.case("with the bars on the right the header keeps its margin on the right", function()
    local note = new_note()
    add_card(note, { quote = "short" })
    local card = Cards.list(note)[1]
    for _, side in ipairs({ 0, 76 }) do
        local L = Cards.layout(card, 1200, 1600, 76, side, true)
        local hv = Geometry.Viewport.new(L.hview.x, L.hview.y, L.hview.scale)
        T.near(hv:to_screen(card.x, 0), Cards.HEADER_PAD, 1e-9)
        T.near(hv:to_screen(card.x + card.w, 0), 1200 - math.max(Cards.HEADER_LEFT, side) - Cards.HEADER_PAD, 1e-9)
        -- The drawing pane starts at the left edge and ends at the side bar.
        T.eq(L.pane[1], 0)
        T.eq(L.pane[3], 1200 - side)
        T.near(L.scale, (1200 - side) / card.w, 1e-9)
        local view = Geometry.Viewport.new(0, 0, 1)
        Cards.clamp(view, L)
        T.near(view:to_screen(card.x, 0), 0, 1e-9)
        T.near(view:to_screen(card.x + card.w, 0), 1200 - side, 1e-9)
    end
end)

T.case("a long quote is cut at its share of the screen", function()
    local note = new_note()
    add_card(note, { quote = string.rep("word ", 400) })
    local card = Cards.list(note)[1]
    local L = Cards.layout(card, 1200, 1600, 0, 0)
    T.truthy(L.cut)
    T.eq(L.header[4], math.floor(1600 * Cards.HEADER_SHARE))
end)

T.case("picture cards: the header picture fits its share and a drawn on picture fills the column", function()
    local max = Cards.picture_max(600, 1264, 1680)
    -- At the header scale the picture and the label take the picture share.
    local hscale = (1264 - Cards.HEADER_LEFT - 2 * Cards.HEADER_PAD) / 600
    local label = Cards.PAD + Cards.LABEL_SIZE * 1.25 + Cards.LABEL_GAP + Cards.PAD / 2
    T.truthy((max + label) * hscale <= Cards.PICTURE_SHARE * 1680 + hscale)
    T.truthy(Cards.picture_max(600, 1264, 10) >= 1)

    local note = new_note()
    local id = add_card(note, { picture = { file_id = "f1", w = 1000, h = 2000 }, picture_max = max })
    local card = Cards.get(note, id)
    T.truthy(card.picture)
    T.truthy(card.picture.height <= max + 0.001)
    T.eq(Cards.layout(card, 1264, 1680, 0, 0).cut, false)

    local plain = Cards.get(note, add_card(note, {}))
    local box = Cards.picture_box(plain, 800, 400)
    T.eq(box.x, plain.x + Cards.PAD)
    T.eq(box.y, plain.top)
    T.eq(box.w, plain.w - 2 * Cards.PAD)
    T.near(box.h, box.w / 2, 0.001)
end)

T.case("a header picture made upright shows whole on the turned screen, smaller", function()
    local note = new_note()
    local max = Cards.picture_max(1264, 1264, 1680)
    local id = add_card(note, { w = 1264, picture = { file_id = "f1", w = 1000, h = 2000 }, picture_max = max })
    local card = Cards.get(note, id)
    T.falsy(Cards.layout(card, 1264, 1680, 0, 0).cut, "whole when upright")
    for _, bars in ipairs({ { 0, 0 }, { 76, 76 } }) do
        local sw, sh = 1680, 1264
        local L = Cards.layout(card, sw, sh, bars[1], bars[2])
        T.falsy(L.cut, "not cut when turned")
        T.truthy(L.header[4] <= math.floor(sh * Cards.PICTURE_SHARE), "within its share")
        -- The whole picture lies in the header pane, right of the toggles.
        local hv = Geometry.Viewport.new(L.hview.x, L.hview.y, L.hview.scale)
        local pic = card.picture
        local x0, y0 = hv:to_screen(pic.x, pic.y)
        local x1, y1 = hv:to_screen(pic.x + pic.width, pic.y + pic.height)
        T.truthy(x0 >= math.max(Cards.HEADER_LEFT, bars[2]) and x1 <= sw, "inside the width")
        T.truthy(y0 >= L.header[2] and y1 <= L.sep, "above the separator")
        -- Centred over the column.
        local cx0 = hv:to_screen(card.x, 0)
        local cx1 = hv:to_screen(card.x + card.w, 0)
        T.near((cx0 + cx1) / 2, (math.max(Cards.HEADER_LEFT, bars[2]) + sw) / 2, 1e-6)
        -- The drawing pane still fills the width.
        T.near(L.scale, (sw - bars[2]) / card.w, 1e-9)
    end
    -- A long quote is still cut, with the whole quote a tap away.
    local quote = Cards.get(note, add_card(note, { w = 1264, quote = string.rep("word ", 400) }))
    T.truthy(Cards.layout(quote, 1680, 1264, 0, 0).cut)
end)

T.case("cards made of a picture keep it and are found by it, the newest first", function()
    local note = new_note()
    local key = "img:4096:0badf00d"
    add_card(note, { pic = { key = key } })
    add_card(note, { pic = { page = 12, rect = { 100.5, 200, 300, 400.25 } } })
    add_card(note, { quote = "text" })
    add_card(note, { pic = { key = key }, picture = { file_id = "f1", w = 10, h = 10 } })
    add_card(note, { pic = { page = 12, rect = { 90, 190, 310, 410 } } })
    -- Kept through an encode round trip, on every header element.
    local back = assert(Ink.note_from_table(codec.decode(codec.encode(note:to_table()))))
    local cards = Cards.list(back)
    T.eq(#cards, 5)
    T.same(cards[1].pic, { key = key })
    T.same(cards[2].pic, { page = 12, rect = { 100.5, 200, 300, 400.25 } })
    T.eq(cards[3].pic, nil)
    for _, el in ipairs(back.elements) do
        local c = Cards.data_of(el)
        if c and c.id == "c4" then
            T.eq(c.pic.key, key, "the picture is on the " .. c.part)
        end
    end
    -- The newest card of the picture.
    T.eq(Cards.find_picture(cards, { key = key }).id, "c4")
    T.eq(Cards.find_picture(cards, { key = "img:1:e40c292c" }), nil)
    -- A point on the page inside a rect; the newest rect that holds it.
    T.eq(Cards.find_picture(cards, { page = 12, x = 200, y = 300 }).id, "c5")
    T.eq(Cards.find_picture(cards, { page = 12, x = 95, y = 300 }).id, "c5")
    T.eq(Cards.find_picture(cards, { page = 12, x = 50, y = 300 }), nil)
    T.eq(Cards.find_picture(cards, { page = 13, x = 200, y = 300 }), nil)
    -- A key never matches a page, nor a page a key.
    T.eq(Cards.find_picture({ cards[2] }, { key = key }), nil)
    T.eq(Cards.find_picture({ cards[1] }, { page = 12, x = 200, y = 300 }), nil)
    -- Lists and dialogs call them Picture.
    T.eq(Cards.title(cards[1]), "Picture")
    T.eq(Cards.title(cards[2]), "Picture")
    T.eq(Cards.title(cards[3]), "text")
end)

T.case("a stored picture is read back only when it is whole", function()
    T.same(Cards.pic({ key = "img:1:x", page = 3 }), { key = "img:1:x" })
    T.same(Cards.pic({ page = "4", rect = { "1", 2, 3, 4 } }), { page = 4, rect = { 1, 2, 3, 4 } })
    T.eq(Cards.pic({ key = "" }), nil)
    T.eq(Cards.pic({ page = 4 }), nil)
    T.eq(Cards.pic({ page = 4, rect = { 1, 2, 3 } }), nil)
    T.eq(Cards.pic({ page = 4, rect = { 3, 2, 1, 4 } }), nil)
    T.eq(Cards.pic({ rect = { 1, 2, 3, 4 } }), nil)
    T.eq(Cards.pic("img:1:x"), nil)
    T.eq(Cards.pic(nil), nil)
end)

T.case("an unlocked header part keeps the card and its link, the header follows the locked parts only", function()
    local note = new_note()
    local hl = { datetime = "2026-12-08 10:00:00", page = "/body/p[3]", pos0 = "/body/p[3]/text().0",
        pos1 = "/body/p[3]/text().50" }
    local id = add_card(note, { quote = "Stat rosa pristina nomine, nomina nuda tenemus.", hl = hl })
    local before = Cards.get(note, id)
    local function set_locked(el, locked)
        local copy = X.revised(el, 10)
        copy.locked = locked
        note:apply(Ink.change({ el }, { copy }, true))
        return copy
    end
    local quote = set_locked(before.quote, false)
    local card = Cards.get(note, id)
    T.truthy(card, "the card stays")
    T.same(card.hl, hl, "and its link")
    T.eq(Cards.find_link(Cards.list(note), hl).id, id, "the highlight finds it")
    T.eq(Cards.title(card, 12), "Stat rosa...", "and its title")
    T.near(card.bottom, before.label.y + before.label.height + Cards.PAD / 2, 1e-9, "the header is the label only")
    T.truthy(card.bottom < before.bottom)
    -- Every part unlocked: still a card, with a header of padding only.
    set_locked(card.label, false)
    card = Cards.get(note, id)
    T.truthy(card)
    T.truthy(Cards.find_link(Cards.list(note), hl), "the highlight still finds it")
    T.eq(card.bottom, Cards.PAD / 2)
    T.eq(Cards.header_at(Cards.list(note), 10, 100), nil, "no header to tap")
    -- Locked again: the card is as it was.
    set_locked(card.label, true)
    set_locked(quote, true)
    card = Cards.get(note, id)
    T.eq(card.bottom, before.bottom)
    T.eq(card.top, before.top)
    T.same(Cards.layout(card, 1264, 1680, 0, 0), Cards.layout(before, 1264, 1680, 0, 0))
end)
