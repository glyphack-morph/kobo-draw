--[[
Element style: the Excalidraw attributes that have a control on the device,
which element types each one applies to, and reading and writing them on an
element.

A style is a table keyed by attribute: backgroundColor, fillStyle,
strokeStyle, roughness, edges, opacity, startArrowhead and endArrowhead.
`edges` is "sharp" or "round" and stands for the element's roundness field.
The arrowheads hold Excalidraw's names, with "none" standing for null. strokeColor, strokeWidth and
fontSize are attributes as well but are not part of a style table.
]]

local Arrowhead = require("kobodraw.arrowhead")
local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")
local codec = require("kobodraw.jsoncodec")

local Style = {}

Style.FILLS = { "transparent", "#ffc9c9", "#b2f2bb", "#a5d8ff", "#ffec99" }

-- The rows of the style panel, top to bottom. `names` are the labels of
-- the values; without it the values label themselves. `swatch` rows show
-- their values as colours and `arrowhead` rows ("start" or "end") as a
-- short arrow with that head.
Style.ROWS = {
    { key = "backgroundColor", label = "Fill", values = Style.FILLS, swatch = true },
    { key = "fillStyle", label = "Fill style", values = { "hachure", "cross-hatch", "solid" },
        names = { "Hachure", "Cross", "Solid" } },
    { key = "strokeStyle", label = "Stroke", values = { "solid", "dashed", "dotted" },
        names = { "Solid", "Dashed", "Dotted" } },
    { key = "roughness", label = "Sloppiness", values = { 0, 1, 2 },
        names = { "Architect", "Artist", "Cartoonist" } },
    { key = "edges", label = "Edges", values = { "sharp", "round" }, names = { "Sharp", "Round" } },
    { key = "opacity", label = "Opacity", values = { 100, 75, 50, 25 } },
    { key = "startArrowhead", label = "Arrow start", values = Arrowhead.KINDS, arrowhead = "start" },
    { key = "endArrowhead", label = "Arrow end", values = Arrowhead.KINDS, arrowhead = "end" },
}

Style.DEFAULT = {
    backgroundColor = "transparent",
    fillStyle = "solid",
    strokeStyle = "solid",
    roughness = 1,
    edges = "round",
    opacity = 100,
    startArrowhead = "none",
    endArrowhead = "arrow",
}

local BOXES = { rectangle = true, diamond = true, ellipse = true }
local OUTLINES = { rectangle = true, diamond = true, ellipse = true, line = true, arrow = true }

-- The element types each attribute applies to; `true` means every type.
local APPLIES = {
    backgroundColor = BOXES,
    fillStyle = BOXES,
    strokeStyle = OUTLINES,
    roughness = OUTLINES,
    edges = { rectangle = true, diamond = true, line = true, arrow = true },
    opacity = true,
    -- A picture keeps its own colours.
    strokeColor = { freedraw = true, rectangle = true, diamond = true, ellipse = true, line = true, arrow = true,
        text = true },
    strokeWidth = { freedraw = true, rectangle = true, diamond = true, ellipse = true, line = true, arrow = true },
    fontSize = { text = true },
    -- Excalidraw only draws and offers arrowheads on arrows.
    startArrowhead = { arrow = true },
    endArrowhead = { arrow = true },
}

local ARROWHEADS = { startArrowhead = true, endArrowhead = true }

-- A copy of the default style with the given fields on top.
function Style.new(fields)
    local s = {}
    for k, v in pairs(Style.DEFAULT) do
        s[k] = v
    end
    for k, v in pairs(fields or {}) do
        if Style.DEFAULT[k] ~= nil then
            s[k] = v
        end
    end
    return s
end

-- True when an attribute means something for an element type.
function Style.applies(el_type, key)
    local types = APPLIES[key]
    if types == true then
        return true
    end
    return types ~= nil and types[el_type] == true
end

-- The value an element has for an attribute.
function Style.get(el, key)
    if key == "edges" then
        return codec.is_null(el.roundness) and "sharp" or "round"
    end
    if ARROWHEADS[key] then
        return Arrowhead.normalize(el[key]) or "none"
    end
    return el[key]
end

-- Writes an attribute into an element, in place.
function Style.set(el, key, value)
    if key == "edges" then
        if value == "round" then
            el.roundness = codec.object({ type = el.type == "rectangle" and 3 or 2 })
        else
            el.roundness = codec.null
        end
        return
    end
    if ARROWHEADS[key] then
        el[key] = Arrowhead.normalize(value) or codec.null
        return
    end
    el[key] = value
    if key == "fontSize" then
        el.width, el.height = Excalidraw.text_size(el.text, value)
    end
end

-- Writes every attribute of a style that applies to the element's type
-- into it, in place. Returns the element.
function Style.apply(el, style)
    for __, row in ipairs(Style.ROWS) do
        local value = style[row.key]
        if value ~= nil and Style.applies(el.type, row.key) then
            Style.set(el, row.key, value)
        end
    end
    return el
end

-- The style an element has: one value per row that applies to its type.
function Style.of(el)
    local s = {}
    for __, row in ipairs(Style.ROWS) do
        if Style.applies(el.type, row.key) then
            s[row.key] = Style.get(el, row.key)
        end
    end
    return s
end

-- A newer copy of an element with one attribute changed, or nil when the
-- attribute does not apply to it or already has that value.
function Style.restyled(el, key, value, now_ms)
    if not Style.applies(el.type, key) or Style.get(el, key) == value then
        return nil
    end
    local copy = Excalidraw.revised(el, now_ms)
    Style.set(copy, key, value)
    return copy
end

-- True when an element is drawn with a colour other than black. A picture
-- always counts as colour here, whatever its strokeColor; the renderer
-- (Renderer:draw) counts one as colour only when it painted the picture
-- itself, not its outline.
function Style.has_color(el)
    if el.type == "image" or el.strokeColor ~= Ink.BLACK then
        return true
    end
    local fill = el.backgroundColor
    return fill ~= nil and fill ~= "transparent" and Style.applies(el.type, "backgroundColor")
end

return Style
