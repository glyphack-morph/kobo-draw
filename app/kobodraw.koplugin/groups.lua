--[[
Groups, stored the way Excalidraw stores them: each element lists the
groups it belongs to in groupIds, ordered from the deepest to the
outermost. Elements that share a group act as one in the selection, as in
Excalidraw: picking one member picks every element of its outermost group.

Group ids are random strings, like Excalidraw's. Lists written into an
element are always fresh codec arrays, so two elements never share one.
]]

local Excalidraw = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local Groups = {}

-- Length and characters of a new group id.
Groups.ID_LENGTH = 20
local ID_CHARS = "abcdefghijklmnopqrstuvwxyz0123456789"

-- A new random group id. `random(m, n)` defaults to math.random.
function Groups.new_id(random)
    random = random or math.random
    local out = {}
    for i = 1, Groups.ID_LENGTH do
        local k = random(1, #ID_CHARS)
        out[i] = ID_CHARS:sub(k, k)
    end
    return table.concat(out)
end

-- The group ids of an element, deepest first, as a plain list. Anything
-- that is not a list of strings counts as no group.
function Groups.ids(el)
    local list = el.groupIds
    local out = {}
    if codec.is_null(list) or type(list) ~= "table" then
        return out
    end
    for __, id in ipairs(list) do
        if type(id) == "string" and id ~= "" then
            out[#out + 1] = id
        end
    end
    return out
end

-- The outermost group of an element, or nil.
function Groups.outermost(el)
    local ids = Groups.ids(el)
    return ids[#ids]
end

-- True when an element belongs to the group, at any depth.
function Groups.has(el, group_id)
    for __, id in ipairs(Groups.ids(el)) do
        if id == group_id then
            return true
        end
    end
    return false
end

-- A fresh codec array with the same ids, for an element's groupIds.
function Groups.copy(ids)
    local out = {}
    for i, id in ipairs(ids or {}) do
        out[i] = id
    end
    return codec.array(out)
end

-- The elements of a note in a group, at any depth, in drawing order.
function Groups.members(note, group_id)
    local out = {}
    for __, el in ipairs(note.elements) do
        if Groups.has(el, group_id) then
            out[#out + 1] = el
        end
    end
    return out
end

-- The elements followed by every other member of the outermost group of
-- each one, each element once. Members are added in drawing order.
function Groups.expand(note, elements)
    local out, seen, groups = {}, {}, {}
    local function add(el)
        if not seen[el.id] then
            seen[el.id] = true
            out[#out + 1] = el
        end
    end
    for __, el in ipairs(elements) do
        add(el)
        local outer = Groups.outermost(el)
        if outer then
            groups[outer] = true
        end
    end
    if not next(groups) then
        return out
    end
    for __, el in ipairs(note.elements) do
        local outer = Groups.outermost(el)
        if outer and groups[outer] then
            add(el)
        end
    end
    return out
end

-- A newer copy of an element that belongs to the groups `ids`.
function Groups.with_ids(el, ids, now_ms)
    local copy = Excalidraw.revised(el, now_ms)
    copy.groupIds = Groups.copy(ids)
    return copy
end

return Groups
