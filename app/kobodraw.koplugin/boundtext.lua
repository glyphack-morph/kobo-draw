--[[
Text inside a rectangle, diamond or ellipse, stored the way Excalidraw
stores it: the shape lists the text in boundElements as { type = "text",
id = ... } and the text names the shape in containerId. The text sits in
the middle of the shape. originalText holds what was typed and text the
same words with line breaks added so every line fits inside the shape.

A measure function measure(s, font_size) gives the width of one line in
canvas units. Without one, widths are estimated from the character count.
]]

local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local codec = require("kobodraw.jsoncodec")

local ceil, max = math.ceil, math.max
local round = Geometry.round
local SQRT2 = math.sqrt(2)

local BoundText = {}

-- Element types that can hold text.
BoundText.CONTAINERS = { rectangle = true, diamond = true, ellipse = true }
-- Space between the text and the inside of its shape, in canvas units.
BoundText.PADDING = 5

-- True when an element is text that belongs to a shape.
function BoundText.is_bound(el)
    return el.type == "text" and type(el.containerId) == "string"
end

-- The id of the text a shape lists in its boundElements, or nil.
local function listed_text_id(container)
    local list = container.boundElements
    if codec.is_null(list) or type(list) ~= "table" then
        return nil
    end
    for __, entry in ipairs(list) do
        if type(entry) == "table" and entry.type == "text" and type(entry.id) == "string" then
            return entry.id
        end
    end
    return nil
end

-- The text inside a shape, or nil. Both sides must point at each other.
function BoundText.text_of(note, container)
    if not BoundText.CONTAINERS[container.type] then
        return nil
    end
    local text = note.by_id[listed_text_id(container) or ""]
    if text and text.type == "text" and text.containerId == container.id then
        return text
    end
    return nil
end

-- The shape a text belongs to, or nil.
function BoundText.container_of(note, text)
    if not BoundText.is_bound(text) then
        return nil
    end
    local container = note.by_id[text.containerId]
    if container and BoundText.CONTAINERS[container.type] then
        return container
    end
    return nil
end

-- The shape for a text inside one, otherwise the element itself.
function BoundText.owner(note, el)
    return BoundText.container_of(note, el) or el
end

local function add_once(out, seen, el)
    if el and not seen[el.id] then
        seen[el.id] = true
        out[#out + 1] = el
    end
end

-- The elements with the text of each shape and the shape of each text
-- added, each element once, in the order they were found.
function BoundText.with_partners(note, elements)
    local out, seen = {}, {}
    for __, el in ipairs(elements) do
        add_once(out, seen, el)
        add_once(out, seen, BoundText.text_of(note, el) or BoundText.container_of(note, el))
    end
    return out
end

-- A boundElements list for a shape: its own entries without any text,
-- plus the text `text_id` when one is given. codec.null when empty.
function BoundText.links(container, text_id)
    local out = {}
    local list = container.boundElements
    if not codec.is_null(list) and type(list) == "table" then
        for __, entry in ipairs(list) do
            if type(entry) == "table" and entry.type ~= "text" then
                out[#out + 1] = entry
            end
        end
    end
    if text_id then
        out[#out + 1] = codec.object({ type = "text", id = text_id })
    end
    if #out == 0 then
        return codec.null
    end
    return codec.array(out)
end

-- The widest a line of text may be inside a shape.
function BoundText.max_width(container)
    local w = tonumber(container.width) or 0
    local pad = 2 * BoundText.PADDING
    if container.type == "ellipse" then
        return round(w / 2 * SQRT2, 0) - pad
    end
    if container.type == "diamond" then
        return round(w / 2, 0) - pad
    end
    return w - pad
end

-- The tallest the text may be inside a shape.
function BoundText.max_height(container)
    local h = tonumber(container.height) or 0
    local pad = 2 * BoundText.PADDING
    if container.type == "ellipse" then
        return round(h / 2 * SQRT2, 0) - pad
    end
    if container.type == "diamond" then
        return round(h / 2, 0) - pad
    end
    return h - pad
end

-- The height a shape needs to hold text of the given height.
local function needed_height(container_type, text_height)
    local h = ceil(text_height) + 2 * BoundText.PADDING
    if container_type == "ellipse" then
        return round(h / SQRT2 * 2, 0)
    end
    if container_type == "diamond" then
        return 2 * h
    end
    return h
end

local function estimate(s, font_size)
    return Excalidraw.line_width(s, font_size)
end

-- Splits a word that is wider than max_w on its own into pieces that fit,
-- at least one character each. Returns the list of pieces and their widths.
local function split_word(word, font_size, max_w, measure)
    local pieces, widths = {}, {}
    local piece, piece_w = "", 0
    for ch in word:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        local w = measure(ch, font_size)
        if piece ~= "" and piece_w + w > max_w then
            pieces[#pieces + 1], widths[#widths + 1] = piece, piece_w
            piece, piece_w = "", 0
        end
        piece, piece_w = piece .. ch, piece_w + w
    end
    if piece ~= "" then
        pieces[#pieces + 1], widths[#widths + 1] = piece, piece_w
    end
    return pieces, widths
end

-- Breaks text into lines no wider than max_w. Line breaks in the text stay.
-- Lines break between words, and inside a word that is too wide alone.
-- Runs of spaces become one. Returns the wrapped text and the width of its
-- widest line.
function BoundText.wrap(text, font_size, max_w, measure)
    measure = measure or estimate
    local lines, widest = {}, 0
    local space = measure(" ", font_size)
    local function push(line, w)
        lines[#lines + 1] = line
        widest = max(widest, w)
    end
    for para in (text .. "\n"):gmatch("(.-)\n") do
        local line, line_w = nil, 0
        for word in para:gmatch("%S+") do
            local w = measure(word, font_size)
            if line and line_w + space + w <= max_w then
                line, line_w = line .. " " .. word, line_w + space + w
            else
                if line then
                    push(line, line_w)
                end
                line, line_w = word, w
                if w > max_w then
                    local pieces, widths = split_word(word, font_size, max_w, measure)
                    for i = 1, #pieces - 1 do
                        push(pieces[i], widths[i])
                    end
                    line, line_w = pieces[#pieces], widths[#widths]
                end
            end
        end
        push(line or "", line_w)
    end
    return table.concat(lines, "\n"), widest
end

-- Moves a text to the middle of its shape, in place.
function BoundText.center(container, text)
    text.x = round(container.x + container.width / 2 - text.width / 2, 2)
    text.y = round(container.y + container.height / 2 - text.height / 2, 2)
end

-- Wraps a text to fit its shape, makes the shape taller when the text does
-- not fit, and centres the text, all in place on both. Returns true when
-- the shape grew.
function BoundText.fit(container, text, measure)
    local size = text.fontSize
    local wrapped, w = BoundText.wrap(text.originalText or text.text, size,
        BoundText.max_width(container), measure)
    local lines = select(2, wrapped:gsub("\n", "")) + 1
    text.text = wrapped
    text.width = max(round(w, 2), 1)
    text.height = round(lines * size * (text.lineHeight or Excalidraw.LINE_HEIGHT), 2)
    local grew = false
    if text.height > BoundText.max_height(container) then
        container.height = needed_height(container.type, text.height)
        grew = true
    end
    BoundText.center(container, text)
    return grew
end

-- A new text inside a shape. The caller links the shape to it and fits it.
function BoundText.new_text(id, container, value, font_size, color, seed, now_ms)
    local el = Excalidraw.text(id, color, container.x, container.y, value, font_size, seed, now_ms)
    el.containerId = container.id
    el.textAlign = "center"
    el.verticalAlign = "middle"
    return el
end

-- After a change that left the texts in `pairs` with new content or a new
-- size, wraps each one inside its shape again. `pairs` is a list of
-- { old = element, new = element } with fresh copies as `new`. A shape
-- that must grow gets a pair of its own when it has none yet. Returns
-- `pairs`.
function BoundText.refit(note, pairs, measure, now_ms)
    local by_id = {}
    for __, pair in ipairs(pairs) do
        by_id[pair.new.id] = pair
    end
    for i = 1, #pairs do
        local text = pairs[i].new
        if BoundText.is_bound(text) then
            local container_pair = by_id[text.containerId]
            local container = container_pair and container_pair.new or note.by_id[text.containerId]
            if container and BoundText.CONTAINERS[container.type] then
                local target = container
                if not container_pair then
                    target = Excalidraw.revised(container, now_ms)
                end
                if BoundText.fit(target, text, measure) and not container_pair then
                    container_pair = { old = container, new = target }
                    by_id[target.id] = container_pair
                    pairs[#pairs + 1] = container_pair
                end
            end
        end
    end
    return pairs
end

return BoundText
