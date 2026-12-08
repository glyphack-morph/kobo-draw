--[[
Spatial index of element boxes: a stack of uniform grids. Level 0 has
cells of Spatial.CELL canvas units, every level above has cells
Spatial.FACTOR times wider. An element goes into the lowest level whose
cells are at least as wide and high as its box, so it lands in at most two
cells per axis whatever its size, and a query visits a bounded number of
cells per level. Boxes too large for the top level (or not finite) sit in
one list that every query checks.

Elements are table keys, so the index never looks at ids. It only knows
boxes: Note keeps the drawing order and sorts what a query returns.

No KOReader requires.
]]

local floor, max, min = math.floor, math.max, math.min

local Spatial = {}
Spatial.__index = Spatial

Spatial.CELL = 256
Spatial.FACTOR = 8
Spatial.LEVELS = 10

-- Cell indices are kept within +-LIMIT so a cell key (i * SPAN + j + 0.5)
-- stays exact in a double, even for absurd coordinates. The half keeps
-- keys out of a table's array part, which LuaJIT compiles better.
local LIMIT = 2 ^ 25 - 1
local SPAN = 2 ^ 26

local function cell(v, size)
    local i = floor(v / size)
    if i ~= i then
        return 0
    end
    if i > LIMIT then return LIMIT end
    if i < -LIMIT then return -LIMIT end
    return i
end

function Spatial.new()
    local levels = {}
    local size = Spatial.CELL
    for l = 1, Spatial.LEVELS do
        -- cells: key to list of entries; used: number of cells in use;
        -- count: entries at this level.
        levels[l] = { size = size, cells = {}, used = 0, count = 0 }
        size = size * Spatial.FACTOR
    end
    return setmetatable({
        levels = levels,
        -- Entries that fit no level.
        huge = {},
        -- Element to its entry.
        entries = {},
        count = 0,
        -- Query counter: an entry seen by the current query carries it.
        stamp = 0,
    }, Spatial)
end

local function add_to_cell(level, key, entry)
    local list = level.cells[key]
    if not list then
        list = {}
        level.cells[key] = list
        level.used = level.used + 1
    end
    list[#list + 1] = entry
end

local function remove_from(list, entry)
    local n = #list
    for i = 1, n do
        if list[i] == entry then
            list[i] = list[n]
            list[n] = nil
            return true
        end
    end
    return false
end

-- Adds an element with its box {x1, y1, x2, y2}. The box must not change
-- while the element is indexed; remove and insert it again instead.
function Spatial:insert(el, box)
    if self.entries[el] then
        self:remove(el)
    end
    local x1, y1, x2, y2 = box[1], box[2], box[3], box[4]
    local entry = { el = el, x1 = x1, y1 = y1, x2 = x2, y2 = y2, seen = 0, hit = 0,
        level = nil, i1 = 0, i2 = 0, j1 = 0, j2 = 0 }
    self.entries[el] = entry
    self.count = self.count + 1
    local extent = max(x2 - x1, y2 - y1)
    for l = 1, #self.levels do
        local level = self.levels[l]
        local size = level.size
        if extent <= size then
            local i1, i2 = cell(x1, size), cell(x2, size)
            local j1, j2 = cell(y1, size), cell(y2, size)
            if i2 - i1 <= 1 and j2 - j1 <= 1 then
                entry.level = l
                entry.i1, entry.i2, entry.j1, entry.j2 = i1, i2, j1, j2
                level.count = level.count + 1
                for i = i1, i2 do
                    for j = j1, j2 do
                        add_to_cell(level, i * SPAN + j + 0.5, entry)
                    end
                end
                return
            end
        end
    end
    local huge = self.huge
    huge[#huge + 1] = entry
end

-- Removes an element. Returns true when it was indexed.
function Spatial:remove(el)
    local entry = self.entries[el]
    if not entry then
        return false
    end
    self.entries[el] = nil
    self.count = self.count - 1
    local l = entry.level
    if not l then
        remove_from(self.huge, entry)
        return true
    end
    local level = self.levels[l]
    level.count = level.count - 1
    local cells = level.cells
    for i = entry.i1, entry.i2 do
        for j = entry.j1, entry.j2 do
            local key = i * SPAN + j + 0.5
            local list = cells[key]
            if list then
                remove_from(list, entry)
                if #list == 0 then
                    cells[key] = nil
                    level.used = level.used - 1
                end
            end
        end
    end
    return true
end

function Spatial:contains(el)
    return self.entries[el] ~= nil
end

-- Appends to out[n + 1 ...] the elements of a cell list that meet the box
-- and were not seen yet by this query. Returns the new count.
local function visit(list, stamp, x1, y1, x2, y2, out, n)
    for k = 1, #list do
        local e = list[k]
        if e.seen ~= stamp then
            e.seen = stamp
            if e.x1 <= x2 and x1 <= e.x2 and e.y1 <= y2 and y1 <= e.y2 then
                e.hit = stamp
                n = n + 1
                out[n] = e.el
            end
        end
    end
    return n
end

-- Writes the elements whose box meets the box (x1, y1, x2, y2), edges
-- included, into `out` from index 1 on, in no particular order. Returns
-- the count. Entries past the count are left as they were. Elements found
-- by this query are marked: Spatial:found(el) is true for them until the
-- next query.
function Spatial:query(x1, y1, x2, y2, out)
    local stamp = self.stamp + 1
    self.stamp = stamp
    local n = 0
    for l = 1, #self.levels do
        local level = self.levels[l]
        if level.count > 0 then
            local size = level.size
            local i1, i2 = cell(x1, size), cell(x2, size)
            local j1, j2 = cell(y1, size), cell(y2, size)
            if (i2 - i1 + 1) * (j2 - j1 + 1) > level.used then
                -- A query wider than what the level holds: walk its cells.
                for __, list in pairs(level.cells) do
                    n = visit(list, stamp, x1, y1, x2, y2, out, n)
                end
            else
                local cells = level.cells
                for i = i1, i2 do
                    for j = j1, j2 do
                        local list = cells[i * SPAN + j + 0.5]
                        if list then
                            n = visit(list, stamp, x1, y1, x2, y2, out, n)
                        end
                    end
                end
            end
        end
    end
    return visit(self.huge, stamp, x1, y1, x2, y2, out, n)
end

-- True when the last query returned this element.
function Spatial:found(el)
    local e = self.entries[el]
    return e ~= nil and e.hit == self.stamp
end

return Spatial
