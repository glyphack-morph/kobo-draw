--[[
The toolbar: two bars that open from a top corner of the canvas, the left
one, or the right one when `right` is set (the bars_right setting, for the
left hand). The top bar runs along the top edge and holds the drawing
tools. The side bar runs down that side's edge and holds the controls and
the sync cell. Each bar has a toggle cell with an arrow: the top bar's
toggle sits in the corner and the side bar's toggle right under it. A
closed bar leaves only its toggle on the canvas. In a page canvas (`book`)
a Book button lies under the toggles, the third cell of that corner
column, and the side bar's cells start under it.

Every x that depends on the side goes through edge_x: the layout is worked
out from the bars' edge as for the left corner, and edge_x turns that into
a screen x, mirrored when the bars are on the right. The popups are the
one exception: their cells keep reading order, left to right.

Which bars are open is kept by the caller in `state.top_open` and
`state.side_open`. Everything is drawn straight into the canvas BlitBuffer.
Buttons with an `icon` show the SVG file of that name from the plugin's
icons folder; when the file cannot be rendered they fall back to their
glyph or label. Color and width open a popup row right under the top bar.
Style opens a panel there with one row per style attribute. While write in
box mode is on (`state.writing`), a Done button lies on the canvas in the
other top corner, under the top bar.

The pen menu (open_menu) shows the top bar's buttons in a column beside
the pen, whether the bar is open or not. It lies on top of everything and
takes every press while it is open. The popup of a button pressed there
shows in its place instead of under the bar.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local RenderImage = require("ui/renderimage")
local RenderText = require("ui/rendertext")

local Ink = require("kobodraw.ink")
local Paper = require("kobodraw.paper")
local Style = require("kobodraw.style")

local ceil, floor, max, min, sqrt = math.ceil, math.floor, math.max, math.min, math.sqrt

local Toolbar = {}
Toolbar.__index = Toolbar

Toolbar.HEIGHT = 76
-- Side of a toggle cell and of each side bar cell; also the side bar's width.
Toolbar.CELL = 76
-- Side of the white square drawn behind a toggle that lies on the canvas.
Toolbar.TOGGLE_BACKING = 56

-- Height of one row of the style panel and width of its label column.
Toolbar.STYLE_ROW = 64
Toolbar.STYLE_LABEL = 170

-- The rows of the style panel: one per element style attribute, then the
-- page pattern of the note. A `from_state` row shows the value of that
-- state field (state.paper) instead of a style value.
Toolbar.STYLE_ROWS = {}
for i, row in ipairs(Style.ROWS) do
    Toolbar.STYLE_ROWS[i] = row
end
Toolbar.STYLE_ROWS[#Toolbar.STYLE_ROWS + 1] = { key = "paper", label = "Page", values = Paper.KINDS,
    names = Paper.NAMES, from_state = true }

-- The Done button shown in write in box mode (state.writing): its size, and
-- the gap between it and the top corner of the area under the top bar that
-- the bars are not in. DONE_STRIP is the height of the strip along the top
-- it takes, which the box is not zoomed into.
Toolbar.DONE_WIDTH = 168
Toolbar.DONE_HEIGHT = 68
Toolbar.DONE_GAP = 8
Toolbar.DONE_STRIP = Toolbar.DONE_HEIGHT + 2 * Toolbar.DONE_GAP

-- The cells of the corner column, top to bottom: the top bar's toggle, the
-- side bar's toggle and, in a page canvas only (corner_cells), the Book
-- button, which closes the canvas and goes back to reading.
Toolbar.CORNER = { "top", "side", "book" }

-- Space between the pen and the pen menu that opens beside it: a pen that
-- wobbles as it lifts presses nothing.
Toolbar.MENU_GAP = 40

-- Buttons that do something else when held for half a second: the sync
-- cell asks which paired Mac to use.
Toolbar.LONG_PRESS = { sync = true }

-- Side of the square an icon is rendered into.
Toolbar.ICON_SIZE = 40
-- How much a disabled icon is lightened, from 0 to 1.
Toolbar.DISABLED_LIGHTEN = 0.6

-- Buttons of the top bar beside its toggle, from the corner outward. `tool` buttons select a drawing tool and `only_with` buttons show
-- only while that tool is selected. Delete removes the selection and is
-- shown disabled while nothing is selected or the selection is locked
-- (state.has_selection). The Highlighter shows only beside a page the
-- reader shows (state.can_highlight, canvas_highlight.lua). The pen menu
-- holds the same buttons and closes when one is pressed, except a `stays`
-- button: one with a popup, and Undo and Redo, pressed several times in a
-- row.
Toolbar.TOP_BUTTONS = {
    { id = "pen", label = "Pen", icon = "pen", tool = true },
    { id = "select", label = "Select", icon = "select", tool = true },
    { id = "eraser", label = "Erase", icon = "eraser", tool = true },
    { id = "eraser_mode", label = "", only_with = "eraser" },
    { id = "rectangle", glyph = "rectangle", icon = "rectangle", tool = true },
    { id = "diamond", glyph = "diamond", icon = "diamond", tool = true },
    { id = "ellipse", glyph = "ellipse", icon = "ellipse", tool = true },
    { id = "line", glyph = "line", icon = "line", tool = true },
    { id = "arrow", glyph = "arrow", icon = "arrow", tool = true },
    { id = "text", label = "Text", icon = "text", tool = true },
    { id = "highlighter", label = "Mark", icon = "highlighter", tool = true, only_if = "can_highlight" },
    { id = "color", glyph = "color", stays = true },
    { id = "width", glyph = "width", stays = true },
    { id = "style", label = "Style", icon = "style", stays = true },
    { id = "delete", label = "Delete", icon = "delete" },
    { id = "undo", label = "Undo", icon = "undo", stays = true },
    { id = "redo", label = "Redo", icon = "redo", stays = true },
}

-- Buttons of the side bar under its toggle, top to bottom. `toggle` buttons
-- show as pressed while that state field is true and `only_if` buttons
-- show only while that state field is true: has_background while the
-- note holds a Mac screen picture, has_menu when KOReader's top menu can
-- be opened, connected while the sync client is connected to the Mac
-- (Mac asks it for a picture of its screen), mouse_shown while connected
-- or while mouse mode is on (so it can always be switched off),
-- can_delete_note when the open note can be deleted from the canvas and
-- can_rename when it can be renamed there (neither on the card screen,
-- which shows one card of a book note). Menu opens
-- that menu, which also holds the frontlight and Wi-Fi controls, so the
-- bar has no buttons of its own for those. Page gives the note its next
-- page pattern (Paper.NEXT) and shows as pressed while the note has one
-- (state.paper_on). Zoom reset (1:1) goes back to the zoom the canvas
-- starts with, around the middle of the screen. Sheet (has_sheet, only in
-- a book canvas) jumps to the free sheet with the book's own note above
-- page 1 and back to the page it was pressed on. Places (has_places, not
-- on the card screen nor beside a page alone) lists the note's named
-- frames (canvas_places.lua). Rename asks for a new
-- name for the note, as the notes list does. Clear empties the note;
-- Delete deletes it from the device and shows the notes list.
Toolbar.SIDE_BUTTONS = {
    { id = "sync", label = "" },
    { id = "lock", label = "Lock", icon = "lock", toggle = "pan_lock" },
    { id = "mouse", label = "Mouse", icon = "mouse", toggle = "mouse", only_if = "mouse_shown" },
    { id = "zoom_in", label = "+", icon = "zoom-in" },
    { id = "zoom_out", label = "-", icon = "zoom-out" },
    { id = "zoom_reset", label = "1:1", icon = "zoom-reset" },
    { id = "fit", label = "Fit", icon = "fit" },
    { id = "home", label = "Home", icon = "home" },
    { id = "places", label = "Places", icon = "places", only_if = "has_places" },
    { id = "sheet", label = "Sheet", icon = "sheet", only_if = "has_sheet" },
    { id = "page_up", label = "Up", icon = "up" },
    { id = "page_down", label = "Down", icon = "down" },
    { id = "rotate", label = "Turn", icon = "turn" },
    { id = "paper", label = "Page", icon = "paper", toggle = "paper_on" },
    { id = "clean", label = "Clean", icon = "refresh" },
    { id = "menu", label = "Menu", icon = "menu", only_if = "has_menu" },
    { id = "screenshot", label = "Mac", icon = "screen", only_if = "connected" },
    { id = "background_off", label = "Hide", icon = "screen-off", only_if = "has_background" },
    { id = "notes", label = "Notes", icon = "notes" },
    { id = "rename_note", label = "Rename", icon = "rename", only_if = "can_rename" },
    { id = "share", label = "Share", icon = "mail", only_if = "can_share" },
    { id = "clear", label = "Clear", icon = "clear" },
    { id = "delete_note", label = "Delete", icon = "trash", only_if = "can_delete_note" },
    { id = "close", label = "Close", icon = "close" },
}

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE
local GRAY = Blitbuffer.COLOR_GRAY

-- Rendered icons by file path and size. An icon that could not be rendered
-- is stored as false, so it is tried only once.
local icon_cache = {}

-- opts: width and screen_height (screen size), renderer (for colours and
-- line glyphs), icon_dir (folder holding the icon files), right (the bars
-- open from the top right corner), book (a page canvas: the corner column
-- holds the Book button).
function Toolbar.new(opts)
    return setmetatable({
        width = opts.width,
        right = opts.right or false,
        book = opts.book or false,
        screen_height = opts.screen_height,
        side_cells = {},
        icon_dir = opts.icon_dir,
        height = Toolbar.HEIGHT,
        renderer = opts.renderer,
        buttons = {},
        popup = nil,
        popup_cells = {},
        -- The screen rect { x, y, w, h } of the open pen menu, or nil, and
        -- its buttons (none while it shows a popup).
        menu = nil,
        menu_cells = {},
        -- Height of an extra strip under the toolbar and popup (diagnostics).
        extra_height = 0,
        face = Font:getFace("smallinfofont", 17),
        done_face = Font:getFace("smallinfofont", 26),
    }, Toolbar)
end

-- Pixels a width shows as at zoom 1 with the tool in use: pen strokes are
-- drawn wider than shape outlines of the same width.
function Toolbar:width_pixels(state, width)
    local r = self.renderer
    local shape = state.tool ~= "pen" and state.tool ~= "eraser" and state.tool ~= "text"
    return shape and r:pixel_width(width, 1) or r:pen_width(width, 1)
end

-- The entries of `list` that show for a state.
local function shown(list, state)
    local out = {}
    for __, b in ipairs(list) do
        if (not b.only_with or b.only_with == state.tool)
            and (not b.only_if or state[b.only_if]) then
            out[#out + 1] = b
        end
    end
    return out
end

-- The number of cells in the corner column (CORNER): the two toggles, and
-- the Book button in a page canvas. The one place that decides it.
function Toolbar:corner_cells()
    return self.book and 3 or 2
end

-- Height of the corner column, from the top edge.
function Toolbar:corner_height()
    return self:corner_cells() * Toolbar.CELL
end

-- The corner cells that lie on the canvas, as the indexes first, last of
-- CORNER (none when first > last): the top bar's toggle while both bars
-- are closed, the cells under it while the side bar is closed. An open
-- bar holds the cells it covers.
function Toolbar:canvas_cells(state)
    local first = (state.top_open or state.side_open) and 2 or 1
    return first, state.side_open and 1 or self:corner_cells()
end

-- Height of each of `count` cells under each other: CELL, or less when that
-- many would not fit between `top` and the bottom of the screen, as on a
-- screen lying on its side.
function Toolbar:cell_height(count, top)
    return max(1, min(Toolbar.CELL, floor((self.screen_height - top) / max(1, count))))
end

-- The screen x of a span `w` wide that starts `x` pixels from the edge the
-- bars are on: x itself with the bars on the left, mirrored with them on
-- the right. The one place that decides the side. Turns a screen pixel
-- column (w = 1) back into its distance from that edge as well.
function Toolbar:edge_x(x, w)
    if self.right then
        return self.width - x - w
    end
    return x
end

-- Recomputes the cells of the open bars: the top bar's buttons share the
-- space beside its toggle evenly, the side bar's buttons stack under the
-- corner column.
function Toolbar:layout(state)
    self.buttons = {}
    if state.top_open then
        local list = shown(Toolbar.TOP_BUTTONS, state)
        local left = Toolbar.CELL
        local right = self.width
        local cell = floor((right - left) / #list)
        for i, b in ipairs(list) do
            local x = left + (i - 1) * cell
            local w = (i == #list) and (right - x) or cell
            self.buttons[#self.buttons + 1] = { def = b, x = self:edge_x(x, w), w = w }
        end
    end
    self.side_cells = {}
    if state.side_open then
        local list = shown(Toolbar.SIDE_BUTTONS, state)
        local y0 = self:corner_height()
        local h = self:cell_height(#list, y0)
        for i, b in ipairs(list) do
            self.side_cells[i] = { def = b, y = y0 + (i - 1) * h, h = h }
        end
    end
end

-- Height of the open popup: one row, or every row of the style panel; 0
-- while no popup is open.
function Toolbar:popup_height()
    if not self.popup then
        return 0
    end
    if self.popup == "style" then
        return #Toolbar.STYLE_ROWS * Toolbar.STYLE_ROW
    end
    return self.height
end

-- Height of the strip along the top that the open top bar covers, with its
-- popup (unless that shows in the pen menu) and the extra strip; 0 while the
-- top bar is closed.
function Toolbar:top_inset(state)
    if not state.top_open then
        return 0
    end
    return self.height + self.extra_height + (self.menu and 0 or self:popup_height())
end

-- Width of the strip along the bars' edge that the open side bar covers; 0
-- while it is closed.
function Toolbar:side_inset(state)
    return state.side_open and Toolbar.CELL or 0
end

-- Width of the strip along the left edge, and along the right edge, that
-- the open side bar covers; 0 on the other side.
function Toolbar:left_inset(state)
    return self.right and 0 or self:side_inset(state)
end

function Toolbar:right_inset(state)
    return self.right and self:side_inset(state) or 0
end

-- The screen point x, y of the Done button's top left corner, under the
-- top bar in the corner away from the bars while write in box mode is on,
-- otherwise nil. Its size is DONE_WIDTH by DONE_HEIGHT.
function Toolbar:done_xy(state)
    if not state.writing then
        return nil
    end
    local w = Toolbar.DONE_WIDTH
    return self:edge_x(self.width - w - Toolbar.DONE_GAP, w), self:top_inset(state) + Toolbar.DONE_GAP
end

-- The screen rect { x, y, w, h } of the Done button, or nil (done_xy).
function Toolbar:done_rect(state)
    local x, y = self:done_xy(state)
    if not x then
        return nil
    end
    return { x, y, Toolbar.DONE_WIDTH, Toolbar.DONE_HEIGHT }
end

-- Distance from a point to a rect, 0 on or in it.
local function rect_distance(px, py, x, y, w, h)
    local dx = max(x - px, 0, px - x - w)
    local dy = max(y - py, 0, py - y - h)
    return sqrt(dx * dx + dy * dy)
end

-- True when two rects x, y, w, h overlap.
local function meets(x, y, w, h, rx, ry, rw, rh)
    return x < rx + rw and rx < x + w and y < ry + rh and ry < y + h
end

-- Screen distance from a point to the nearest part of the toolbar the
-- pen never draws under: an open bar, the corner column (as hit finds
-- it) and the Done button; 0 on one. Allocates nothing, so the eraser
-- asks at every step (Canvas:ink_clearance).
function Toolbar:clearance(x, y, state)
    local c = Toolbar.CELL
    local d = rect_distance(x, y, self:edge_x(0, c), 0, c, self:corner_height())
    local top = self:top_inset(state)
    if top > 0 then
        d = min(d, max(y - top, 0))
    end
    local side = self:side_inset(state)
    if side > 0 then
        d = min(d, rect_distance(x, y, self:edge_x(0, side), 0, side, self.screen_height))
    end
    local dx, dy = self:done_xy(state)
    if dx then
        d = min(d, rect_distance(x, y, dx, dy, Toolbar.DONE_WIDTH, Toolbar.DONE_HEIGHT))
    end
    return d
end

-- Which parts of the toolbar that lie on the canvas meet the screen rect
-- x, y, w, h: the corner cells (canvas_cells) it meets, as the indexes
-- first, last of CORNER (nil, nil for none), and whether it meets the Done
-- button. What is drawn on the canvas passes under them, as under the
-- open bars (Canvas:paint_chrome_over). Allocates nothing.
function Toolbar:canvas_parts(x, y, w, h, state)
    local c = Toolbar.CELL
    local first, last = self:canvas_cells(state)
    if meets(x, y, w, h, self:edge_x(0, c), 0, c, self.screen_height) then
        first, last = max(first, floor(y / c) + 1), min(last, ceil((y + h) / c))
    else
        last = 0
    end
    if first > last then
        first, last = nil, nil
    end
    local dx, dy = self:done_xy(state)
    local done = dx ~= nil and meets(x, y, w, h, dx, dy, Toolbar.DONE_WIDTH, Toolbar.DONE_HEIGHT)
    return first, last, done
end

-- The screen rects the toolbar occupies, as a list of { x, y, w, h }: the
-- strips of the open bars, the corner cells that lie on the canvas and the
-- Done button.
function Toolbar:rects(state)
    local c = Toolbar.CELL
    local cx = self:edge_x(0, c)
    local out = {}
    local top = self:top_inset(state)
    if top > 0 then
        out[#out + 1] = { 0, 0, self.width, top }
    end
    local done = self:done_rect(state)
    if done then
        out[#out + 1] = done
    end
    if state.side_open then
        out[#out + 1] = { cx, 0, c, self.screen_height }
        return out
    end
    local first, last = self:canvas_cells(state)
    out[#out + 1] = { cx, (first - 1) * c, c, (last - first + 1) * c }
    return out
end

-- The screen rect { x, y, w, h } of the side bar cell with an id, or nil
-- when the side bar is closed or does not show that cell.
function Toolbar:side_cell_rect(id)
    for __, cell in ipairs(self.side_cells) do
        if cell.def.id == id then
            return { self:edge_x(0, Toolbar.CELL - 2), cell.y, Toolbar.CELL - 2, cell.h }
        end
    end
    return nil
end

-- Id of the button at (x, y), or nil: the CORNER ids for the corner
-- column ("top" and "side" for the toggles, "book" for the Book button),
-- "done" for the Done button. While the pen menu is open only its buttons
-- answer; the second result is true for one that leaves it open.
function Toolbar:hit(x, y, state)
    if self.menu then
        for __, b in ipairs(self:on_menu(x, y) and self.menu_cells or {}) do
            if y >= b.y and y < b.y + b.h then
                return b.def.id, b.def.stays
            end
        end
        return nil
    end
    local c = Toolbar.CELL
    if x < 0 or y < 0 then
        return nil
    end
    local done = self:done_rect(state)
    if done and x >= done[1] and x < done[1] + done[3] and y >= done[2] and y < done[2] + done[4] then
        return "done"
    end
    -- The distance from the bars' edge, for the corner column and the side
    -- bar.
    local lx = self:edge_x(x, 1)
    if lx < 0 then
        return nil
    end
    if lx < c and y < self:corner_height() then
        return Toolbar.CORNER[floor(y / c) + 1]
    end
    if state.top_open and y < self.height then
        for __, b in ipairs(self.buttons) do
            if x >= b.x and x < b.x + b.w then
                return b.def.id
            end
        end
        return nil
    end
    if state.side_open and lx < c then
        for __, cell in ipairs(self.side_cells) do
            if y >= cell.y and y < cell.y + cell.h then
                return cell.def.id
            end
        end
    end
    return nil
end

-- Id of the button at (x, y) when holding it does something of its own,
-- otherwise nil.
function Toolbar:long_press(x, y, state)
    local id = self:hit(x, y, state)
    if id and Toolbar.LONG_PRESS[id] then
        return id
    end
    return nil
end

-- Opens the popup of a button, or closes it when it is open. In the pen
-- menu its values take the place of the buttons, at the height of the one
-- pressed and with the same edge toward the pen.
function Toolbar:open_popup(kind, state)
    if self.popup == kind then
        self.popup = nil
        return
    end
    self.popup = kind
    local m, c = self.menu, Toolbar.CELL
    if not m then
        return
    end
    local y = m[2]
    for __, b in ipairs(self.menu_cells) do
        y = b.def.id == kind and b.y or y
    end
    local w = kind == "style" and self.width - c or #self:popup_values(state) * c
    self:place_menu(self:edge_x(m[1], m[3]) + m[3] - w, y, w, self:popup_height(), state)
end

-- Closes the open popup and the pen menu.
function Toolbar:close_popup()
    self.popup, self.menu = nil, nil
end

-- Opens the pen menu for a pen at the screen point x, y: the buttons of
-- the top bar in a column beside it, on the side the bars are on, away from
-- the hand that writes, or on the other side near that edge.
function Toolbar:open_menu(x, y, state)
    self:close_popup()
    local list, c = shown(Toolbar.TOP_BUTTONS, state), Toolbar.CELL
    local h = self:cell_height(#list, self:top_inset(state))
    local lx = self:edge_x(x, 1)
    local left = lx - Toolbar.MENU_GAP - c
    self:place_menu(left >= c and left or lx + Toolbar.MENU_GAP, floor(y - #list * h / 2), c, #list * h, state)
    for i, b in ipairs(list) do
        self.menu_cells[i] = { def = b, y = self.menu[2] + (i - 1) * h, h = h }
    end
end

-- Puts the pen menu, w by h, `lx` pixels from the bars' edge and at the
-- height y, or as near as it lies whole on the screen, clear of the open
-- bars and the corner column.
function Toolbar:place_menu(lx, y, w, h, state)
    local top = self:top_inset(state)
    self.menu = { self:edge_x(max(Toolbar.CELL, lx), w), max(top, min(y, self.screen_height - h)), w, h }
    self.menu_cells = {}
end

-- True when a screen point lies on the open pen menu.
function Toolbar:on_menu(x, y)
    local m = self.menu
    return m ~= nil and x >= m[1] and x < m[1] + m[3] and y >= m[2] and y < m[2] + m[4]
end

-- Value picked in the popup at (x, y), or nil when outside its cells. The
-- style panel gives { key = attribute, value = its new value }.
function Toolbar:popup_hit(x, y)
    if not self.popup then
        return nil
    end
    for __, c in ipairs(self.popup_cells) do
        if x >= c.x and x < c.x + c.w and y >= c.y and y < c.y + c.h then
            return c.value
        end
    end
    return nil
end

-- Text of the sync cell: Off, On, the number of messages still waiting,
-- "..." while connecting, Pair when the tablet must pair with the Mac
-- first, or Sync while there is no connection.
local function sync_label(status)
    if not status or status.state == "off" then
        return "Off"
    end
    if status.state == "ready" then
        return status.queued > 0 and tostring(status.queued) or "On"
    end
    if status.state == "blocked" then
        return "Pair"
    end
    if status.state == "connecting" or status.state == "waiting" then
        return "..."
    end
    return "Sync"
end

local function label_for(def, state)
    if def.id == "eraser_mode" then
        return state.eraser_mode == "pixel" and "Pixel" or "Stroke"
    end
    if def.id == "sync" then
        return sync_label(state.sync)
    end
    return def.label
end

-- The icon `name` of the folder `dir` rendered at ICON_SIZE, once, as
-- { bb, straight_alpha }, or false when the file cannot be rendered.
local function icon_of(dir, name)
    local size = Toolbar.ICON_SIZE
    local key = dir .. "/" .. name .. ".svg@" .. size
    local cached = icon_cache[key]
    if cached == nil then
        local ok, icon_bb, straight = pcall(RenderImage.renderSVGImageFile, RenderImage,
            dir .. "/" .. name .. ".svg", size, size)
        cached = ok and icon_bb and { bb = icon_bb, straight_alpha = straight == true } or false
        icon_cache[key] = cached
    end
    return cached
end

-- The rendered icon of a name as { bb, straight_alpha }, or nil when there
-- is no icon folder or the file cannot be rendered.
function Toolbar:icon(name)
    if not self.icon_dir then
        return nil
    end
    return icon_of(self.icon_dir, name) or nil
end

-- The folder of the icons that come with the plugin.
function Toolbar.icons_dir()
    return require("kobodraw.plugin_dir") .. "/icons"
end

-- Renders every icon of the plugin's folder into the cache (about 230 KB),
-- so the toolbar keeps showing this version's icons after an update
-- replaced the folder, until KOReader restarts (update_ui.lua).
function Toolbar.keep_icons()
    local dir = Toolbar.icons_dir()
    local ok, iter, dir_obj = pcall(require("libs/libkoreader-lfs").dir, dir)
    if not ok then
        return
    end
    for file in iter, dir_obj do
        local name = file:match("^(.+)%.svg$")
        if name then
            icon_of(dir, name)
        end
    end
end

-- Draws an icon centred in a cell, lightened when disabled.
function Toolbar:draw_icon(bb, icon, x, y, w, h, disabled)
    local src = icon.bb
    local iw, ih = src:getWidth(), src:getHeight()
    local ix, iy = x + floor((w - iw) / 2), y + floor((h - ih) / 2)
    if icon.straight_alpha then
        bb:alphablitFrom(src, ix, iy, 0, 0, iw, ih)
    else
        bb:pmulalphablitFrom(src, ix, iy, 0, 0, iw, ih)
    end
    if disabled then
        bb:lightenRect(ix, iy, iw, ih, Toolbar.DISABLED_LIGHTEN)
    end
end

-- Draws a label centred in a cell, in `face` or the toolbar's own face, in a
-- smaller size when it is too wide.
function Toolbar:draw_label(bb, text, x, w, y, h, fg, face)
    if not text or text == "" then
        return
    end
    face = face or self.face
    local size = RenderText:sizeUtf8Text(0, nil, face, text, true, false)
    if size.x > w - 6 then
        -- Smaller, so it stays whole and inside its cell.
        face = Font:getFace("smallinfofont", floor(face.orig_size * (w - 6) / size.x))
        size = RenderText:sizeUtf8Text(0, nil, face, text, true, false)
    end
    local tx = x + max(0, floor((w - size.x) / 2))
    local baseline = y + floor((h + size.y_top - size.y_bottom) / 2)
    RenderText:renderUtf8Text(bb, tx, baseline, face, text, true, false, fg, w)
end

-- Draws a glyph for shape tools, colour and width inside a cell.
function Toolbar:draw_glyph(bb, glyph, x, y, w, h, active, state)
    local r = self.renderer
    r:set_clip(x, y, w, h)
    local ink = active and r:color("#ffffff") or r:color("#000000")
    local m = floor(min(w, h) * 0.28)
    local x1, y1, x2, y2 = x + m, y + m, x + w - m, y + h - m
    if w > h then
        local side = h - 2 * m
        x1 = x + floor((w - side) / 2)
        x2 = x1 + side
    end
    if glyph == "rectangle" then
        r:fill(bb, x1, y1, x2 - x1, 2, ink)
        r:fill(bb, x1, y2 - 2, x2 - x1, 2, ink)
        r:fill(bb, x1, y1, 2, y2 - y1, ink)
        r:fill(bb, x2 - 2, y1, 2, y2 - y1, ink)
    elseif glyph == "diamond" then
        local cx, cy = floor((x1 + x2) / 2), floor((y1 + y2) / 2)
        r:segment(bb, cx, y1, x2, cy, 2, ink)
        r:segment(bb, x2, cy, cx, y2, 2, ink)
        r:segment(bb, cx, y2, x1, cy, 2, ink)
        r:segment(bb, x1, cy, cx, y1, 2, ink)
    elseif glyph == "ellipse" then
        local cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
        local rx, ry = (x2 - x1) / 2, (y2 - y1) / 2
        local steps = 24
        for i = 0, steps - 1 do
            local a1, a2 = 2 * math.pi * i / steps, 2 * math.pi * (i + 1) / steps
            r:segment(bb, cx + rx * math.cos(a1), cy + ry * math.sin(a1),
                cx + rx * math.cos(a2), cy + ry * math.sin(a2), 2, ink)
        end
    elseif glyph == "line" then
        r:segment(bb, x1, y2, x2, y1, 2, ink)
    elseif glyph == "arrow" then
        r:segment(bb, x1, y2, x2, y1, 2, ink)
        r:segment(bb, x2, y1, x2 - 8, y1, 2, ink)
        r:segment(bb, x2, y1, x2, y1 + 8, 2, ink)
    elseif glyph == "color" then
        r:fill(bb, x1 - 1, y1 - 1, x2 - x1 + 2, y2 - y1 + 2, ink)
        r:fill(bb, x1 + 1, y1 + 1, x2 - x1 - 2, y2 - y1 - 2, r:color(state.color))
    elseif glyph == "width" then
        local label = state.tool == "text" and tostring(state.text_size) or nil
        if label then
            self:draw_label(bb, label, x, w, y, h, active and WHITE or BLACK)
            return
        end
        local t = max(1, self:width_pixels(state, state.width))
        r:fill(bb, x1, floor((y1 + y2 - t) / 2), x2 - x1, t, ink)
    end
end

-- Draws one button into the cell (x, y, w, h).
function Toolbar:draw_button(bb, def, x, y, w, h, state)
    local active = (def.tool and state.tool == def.id) or (self.popup == def.id)
        or (def.toggle and state[def.toggle]) or false
    local disabled = (def.id == "undo" and not state.can_undo) or (def.id == "redo" and not state.can_redo)
        or (def.id == "delete" and not state.has_selection)
    local icon = def.icon and self:icon(def.icon)
    if active and not icon then
        bb:paintRect(x + 2, y + 2, w - 4, h - 4, BLACK)
    end
    if icon then
        -- The icon is black on white; an active cell is inverted as a
        -- whole, which gives a white icon on black.
        self:draw_icon(bb, icon, x, y, w, h, disabled)
        if active then
            bb:invertRect(x + 2, y + 2, w - 4, h - 4)
        end
    elseif def.glyph then
        self:draw_glyph(bb, def.glyph, x, y, w, h, active, state)
    else
        local fg = active and WHITE or (disabled and GRAY or BLACK)
        self:draw_label(bb, label_for(def, state), x, w, y, h, fg)
    end
end

-- Draws an icon into the corner column's cell at y. `on_canvas` puts a
-- white square behind it, for a cell that no bar lies under. `marked`
-- inverts it.
function Toolbar:draw_toggle(bb, y, icon_name, fallback, on_canvas, marked)
    local c = Toolbar.CELL
    local x = self:edge_x(0, c)
    local pad = floor((c - Toolbar.TOGGLE_BACKING) / 2)
    if on_canvas then
        bb:paintRect(x + pad, y + pad, c - 2 * pad, c - 2 * pad, WHITE)
    end
    local icon = self:icon(icon_name)
    if icon then
        self:draw_icon(bb, icon, x, y, c, c, false)
    else
        self:draw_label(bb, fallback, x, c, y, c, BLACK)
    end
    if marked then
        bb:invertRect(x + pad, y + pad, c - 2 * pad, c - 2 * pad)
    end
end

-- Paints the corner cell with index i of CORNER, with the white square
-- behind it while it lies on the canvas (canvas_cells). The top bar's
-- arrow points the way the bar opens or closes: away from the corner or
-- back to it. The closed side bar's toggle is inverted while one of its
-- switches (finger lock, mouse) is on.
function Toolbar:paint_corner(bb, state, i)
    local first, last = self:canvas_cells(state)
    local on_canvas = i >= first and i <= last
    local y, id, side_open = (i - 1) * Toolbar.CELL, Toolbar.CORNER[i], state.side_open
    if id == "top" then
        local back = state.top_open ~= self.right
        self:draw_toggle(bb, y, back and "close-top" or "open-top", back and "<" or ">", on_canvas, false)
    elseif id == "side" then
        self:draw_toggle(bb, y, side_open and "close-side" or "open-side", side_open and "^" or "v",
            on_canvas, not side_open and (state.pan_lock or state.mouse) and true or false)
    else
        self:draw_toggle(bb, y, "book", "Book", on_canvas, false)
    end
end

-- Paints every cell of the corner column.
function Toolbar:paint_toggles(bb, state)
    for i = 1, self:corner_cells() do
        self:paint_corner(bb, state, i)
    end
end

-- Paints the Done button, white on black, while write in box mode is on.
function Toolbar:paint_done(bb, state)
    local r = self:done_rect(state)
    if not r then
        return
    end
    bb:paintRect(r[1], r[2], r[3], r[4], WHITE)
    bb:paintRect(r[1] + 2, r[2] + 2, r[3] - 4, r[4] - 4, BLACK)
    self:draw_label(bb, "Done", r[1], r[3], r[2], r[4], WHITE, self.done_face)
end

-- Paints the open bars, the popup when open, the corner column and the
-- Done button into bb.
function Toolbar:paint(bb, state)
    self:layout(state)
    local c = Toolbar.CELL
    local top = self:top_inset(state)
    if top > 0 then
        bb:paintRect(0, 0, self.width, top, WHITE)
        for __, b in ipairs(self.buttons) do
            self:draw_button(bb, b.def, b.x, 0, b.w, self.height - 2, state)
        end
        -- A thin line sets the buttons apart from the toggle.
        bb:paintRect(self:edge_x(c, 1), 10, 1, self.height - 22, GRAY)
        bb:paintRect(0, self.height - 2, self.width, 2, BLACK)
        if self.popup and not self.menu then
            local w = self.width - c
            self:paint_popup(bb, state, self:edge_x(c, w), self.height, w)
            bb:paintRect(0, self.height + self:popup_height() - 2, self.width, 2, BLACK)
        end
    end
    if state.side_open then
        local y0 = state.top_open and self.height or 0
        bb:paintRect(self:edge_x(0, c), y0, c, self.screen_height - y0, WHITE)
        local x = self:edge_x(0, c - 2)
        for __, cell in ipairs(self.side_cells) do
            self:draw_button(bb, cell.def, x, cell.y, c - 2, cell.h, state)
        end
        bb:paintRect(self:edge_x(8, c - 18), self:corner_height() - 1, c - 18, 1, GRAY)
        bb:paintRect(self:edge_x(c - 2, 2), y0, 2, self.screen_height - y0, BLACK)
    end
    self:paint_toggles(bb, state)
    self:paint_done(bb, state)
    self:paint_menu(bb, state)
end

-- Paints the open pen menu, its buttons or a popup, in a black frame.
function Toolbar:paint_menu(bb, state)
    if not self.menu then
        return
    end
    local x, y, w, h = unpack(self.menu)
    bb:paintRect(x, y, w, h, WHITE)
    if self.popup then
        self:paint_popup(bb, state, x, y, w)
    end
    for __, b in ipairs(self.menu_cells) do
        self:draw_button(bb, b.def, x, b.y, w, b.h, state)
    end
    bb:paintBorder(x, y, w, h, 2, BLACK)
end

-- Draws the frame that marks the picked cell of a popup.
local function draw_picked(bb, x, y, w, h)
    bb:paintRect(x + 4, y + 4, w - 8, h - 10, BLACK)
    bb:paintRect(x + 7, y + 7, w - 14, h - 16, WHITE)
end

-- Paints the style panel, w wide with its top left corner at left, y0: one
-- row per attribute with its name on the left and its values in cells. The
-- picked value of each row is framed; the values come from
-- `state.style_shown` when set, otherwise `state.style`, and for the page
-- pattern from `state.paper`.
function Toolbar:paint_style(bb, state, left, y0, w)
    local rows = Toolbar.STYLE_ROWS
    local row_h = Toolbar.STYLE_ROW
    local right = left + w
    local label_w = Toolbar.STYLE_LABEL
    local picked = state.style_shown or state.style or {}
    local r = self.renderer
    self.popup_cells = {}
    for i, row in ipairs(rows) do
        local y = y0 + (i - 1) * row_h
        self:draw_label(bb, row.label, left, label_w, y, row_h - 2, BLACK)
        local x0 = left + label_w
        local cell = floor((right - x0) / #row.values)
        local current = row.from_state and state[row.key] or picked[row.key]
        for j, v in ipairs(row.values) do
            local x = x0 + (j - 1) * cell
            self.popup_cells[#self.popup_cells + 1] = {
                x = x, y = y, w = cell, h = row_h, value = { key = row.key, value = v },
            }
            r:set_clip(x, y, cell, row_h)
            if current == v then
                draw_picked(bb, x, y, cell, row_h)
            end
            if row.arrowhead then
                r:draw_arrow_sample(bb, v, row.arrowhead, x, y, cell, row_h - 2, r:color("#000000"))
            elseif not row.swatch then
                self:draw_label(bb, row.names and row.names[j] or tostring(v), x, cell, y, row_h - 2, BLACK)
            elseif v == "transparent" then
                self:draw_label(bb, "None", x, cell, y, row_h - 2, BLACK)
            else
                r:fill(bb, x + 14, y + 14, cell - 28, row_h - 30, r:color(v))
            end
        end
        bb:paintRect(left, y + row_h - 1, w, 1, GRAY)
    end
end

-- The values of the open colour or width popup.
function Toolbar:popup_values(state)
    if self.popup == "color" then
        return Ink.PALETTE
    end
    return state.tool == "text" and Ink.TEXT_SIZES or Ink.WIDTHS
end

-- Paints the values of the open popup on the white strip under the top bar
-- or in the pen menu, w wide with its top left corner at left, y.
function Toolbar:paint_popup(bb, state, left, y, w)
    if self.popup == "style" then
        self:paint_style(bb, state, left, y, w)
        return
    end
    local h = self.height
    local values = self:popup_values(state)
    local cell = floor(w / #values)
    self.popup_cells = {}
    local r = self.renderer
    for i, v in ipairs(values) do
        local x = left + (i - 1) * cell
        self.popup_cells[i] = { x = x, y = y, w = cell, h = h, value = v }
        local selected = v == state.color or (self.popup == "width" and
            (v == (state.tool == "text" and state.text_size or state.width)))
        r:set_clip(x, y, cell, h)
        if selected then
            draw_picked(bb, x, y, cell, h)
        end
        if self.popup == "color" then
            r:fill(bb, x + 12, y + 12, cell - 24, h - 26, r:color(v))
        elseif state.tool == "text" then
            self:draw_label(bb, tostring(v), x, cell, y, h - 2, BLACK)
        else
            local t = self:width_pixels(state, v)
            r:fill(bb, x + 16, y + floor((h - t) / 2), cell - 32, t, r:color("#000000"))
        end
    end
end

return Toolbar
