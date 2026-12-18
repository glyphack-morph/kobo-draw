local T = require("helper")

-- Stand-ins for the KOReader modules the toolbar draws with.
package.preload["ffi/blitbuffer"] = function()
    return { COLOR_BLACK = 0, COLOR_WHITE = 1, COLOR_GRAY = 2 }
end
package.preload["ui/font"] = function() return { getFace = function() return {} end } end
package.preload["ui/rendertext"] = function() return {} end
package.preload["ui/renderimage"] = function() return {} end

local Toolbar = require("kobodraw.toolbar")

local function new_toolbar()
    return Toolbar.new{ width = 1264, screen_height = 1680 }
end

local function state(fields)
    local s = { tool = "pen", top_open = false, side_open = false }
    for k, v in pairs(fields or {}) do s[k] = v end
    return s
end

T.case("closed bars leave two toggles in the corner", function()
    local tb, s = new_toolbar(), state()
    tb:layout(s)
    T.eq(tb:top_inset(s), 0)
    T.eq(tb:left_inset(s), 0)
    T.same(tb:rects(s), { { 0, 0, 76, 152 } })
    T.eq(tb:hit(10, 10, s), "top")
    T.eq(tb:hit(10, 100, s), "side")
    T.eq(tb:hit(100, 10, s), nil)
    T.eq(tb:hit(10, 200, s), nil)
end)

T.case("write in box mode shows a Done button under the top bar", function()
    local tb, s = new_toolbar(), state()
    tb:layout(s)
    T.eq(tb:done_rect(s), nil)
    s.writing = true
    T.same(tb:done_rect(s), { 1264 - 168 - 8, 8, 168, 68 })
    T.eq(tb:hit(1200, 40, s), "done")
    T.eq(tb:hit(1200, 100, s), nil)
    T.same(tb:rects(s), { { 1088, 8, 168, 68 }, { 0, 0, 76, 152 } })
    s.top_open = true
    tb:layout(s)
    T.same(tb:done_rect(s), { 1088, 84, 168, 68 })
    T.eq(tb:hit(1200, 40, s), "redo")
    T.eq(tb:hit(1200, 100, s), "done")
    T.eq(Toolbar.DONE_STRIP, 84)
end)

T.case("the clearance is the distance to the nearest bar, toggle or Done button", function()
    local tb, s = new_toolbar(), state()
    tb:layout(s)
    T.eq(tb:clearance(10, 10, s), 0, "on a toggle")
    T.eq(tb:clearance(86, 100, s), 10, "right of the toggles")
    T.eq(tb:clearance(40, 162, s), 10, "under them")
    T.eq(tb:clearance(79, 156, s), 5, "off their corner")
    T.eq(tb:clearance(600, 600, s), math.sqrt(524 ^ 2 + 448 ^ 2), "far away, the toggles are nearest")
    s.top_open = true
    tb:layout(s)
    local top = tb:top_inset(s)
    T.eq(tb:clearance(600, top + 7, s), 7, "under the open top bar")
    T.eq(tb:clearance(600, top - 1, s), 0, "on it")
    s.top_open, s.side_open = false, true
    tb:layout(s)
    T.eq(tb:clearance(76 + 9, 900, s), 9, "right of the open side bar")
    s.side_open, s.writing = false, true
    local d = tb:done_rect(s)
    T.eq(tb:clearance(d[1] - 6, d[2] + 20, s), 6, "left of Done")
    T.eq(tb:clearance(d[1] + 6, d[2] + 20, s), 0, "on Done")
end)

T.case("the parts on the canvas that a screen rect meets", function()
    local tb, s = new_toolbar(), state()
    tb:layout(s)
    T.same({ tb:canvas_parts(60, 30, 40, 10, s) }, { true, false, false }, "the top toggle")
    T.same({ tb:canvas_parts(60, 70, 40, 20, s) }, { true, true, false }, "both toggles")
    T.same({ tb:canvas_parts(76, 30, 40, 10, s) }, { false, false, false }, "right of them")
    s.top_open = true
    tb:layout(s)
    T.same({ tb:canvas_parts(0, 0, 76, 152, s) }, { false, true, false }, "the open top bar holds its toggle")
    s.top_open, s.side_open = false, true
    tb:layout(s)
    T.same({ tb:canvas_parts(0, 0, 76, 152, s) }, { false, false, false }, "the open side bar holds both")
    s.side_open, s.writing = false, true
    local d = tb:done_rect(s)
    T.same({ tb:canvas_parts(d[1] - 5, d[2] + 5, 10, 10, s) }, { false, false, true }, "Done")
end)

-- A toolbar like new_toolbar's with the bars in the top right corner.
local function right_toolbar()
    return Toolbar.new{ width = 1264, screen_height = 1680, right = true }
end

-- A screen rect { x, y, w, h } mirrored across the 1264 pixel width.
local function mirrored(r)
    return r and { 1264 - r[1] - r[3], r[2], r[3], r[4] }
end

T.case("with the bars on the right everything lies at the mirrored place", function()
    local left, right = new_toolbar(), right_toolbar()
    for __, f in ipairs({ {}, { top_open = true }, { side_open = true }, { top_open = true, side_open = true },
        { writing = true }, { top_open = true, side_open = true, writing = true, tool = "eraser" } }) do
        local s = state(f)
        left:layout(s)
        right:layout(s)
        local lr, rr = left:rects(s), right:rects(s)
        T.eq(#rr, #lr)
        for i = 1, #lr do
            T.same(rr[i], mirrored(lr[i]))
        end
        T.same(right:done_rect(s), mirrored(left:done_rect(s)))
        T.same(right:side_cell_rect("sync"), mirrored(left:side_cell_rect("sync")))
        T.eq(right:top_inset(s), left:top_inset(s))
        T.eq(right:left_inset(s), 0)
        T.eq(right:right_inset(s), left:left_inset(s))
        for y = 0, 1679, 37 do
            for x = 0, 1263, 29 do
                -- A pixel column x lies at 1263 - x; a point x at 1264 - x.
                T.eq(right:hit(1263 - x, y, s), left:hit(x, y, s), "hit at " .. x .. ", " .. y)
                T.eq(right:clearance(1264 - x, y, s), left:clearance(x, y, s), "clearance at " .. x .. ", " .. y)
                T.same({ right:canvas_parts(1264 - x - 40, y, 40, 30, s) }, { left:canvas_parts(x, y, 40, 30, s) })
            end
        end
    end
end)

T.case("with the bars on the right the toggles, buttons and Done sit there", function()
    local tb, s = right_toolbar(), state()
    tb:layout(s)
    T.same(tb:rects(s), { { 1188, 0, 76, 152 } })
    T.eq(tb:hit(1254, 10, s), "top")
    T.eq(tb:hit(1254, 100, s), "side")
    T.eq(tb:hit(10, 10, s), nil)
    T.eq(tb:hit(1264, 10, s), nil)
    -- The pen draws where the toggles used to be.
    T.truthy(tb:clearance(10, 10, s) > 0)
    T.eq(tb:clearance(1254, 10, s), 0)
    s.top_open, s.side_open = true, true
    tb:layout(s)
    -- From the corner outward: the toggle, the pen, ..., redo at the left.
    T.eq(tb:hit(1180, 10, s), "pen")
    T.eq(tb:hit(2, 10, s), "redo")
    T.eq(tb.buttons[#tb.buttons].x, 0)
    T.eq(tb:hit(1254, 200, s), "sync")
    T.eq(tb:hit(10, 200, s), nil)
    T.eq(tb:clearance(30, 1600, s), 1188 - 30)
    T.eq(tb:clearance(1200, 900, s), 0)
    -- Done is in the top left corner under the top bar, clear of the bars.
    s.writing = true
    T.same(tb:done_rect(s), { 8, 84, 168, 68 })
    T.eq(tb:hit(20, 100, s), "done")
end)

T.case("the top bar's arrow points the way the bar opens or closes", function()
    for __, right in ipairs({ false, true }) do
        local tb = right and right_toolbar() or new_toolbar()
        local drawn = {}
        function tb:draw_toggle(__, y, icon) drawn[y] = icon end
        for __, open in ipairs({ false, true }) do
            tb:paint_toggles(nil, state{ top_open = open })
            -- open-top points right, close-top left.
            T.eq(drawn[0], (open ~= right) and "close-top" or "open-top")
            T.eq(drawn[Toolbar.CELL], "open-side")
        end
    end
end)

T.case("only the sync cell has a long press", function()
    local tb, s = new_toolbar(), state{ side_open = true, top_open = true }
    tb:layout(s)
    T.eq(tb:long_press(10, 160, s), "sync")
    T.eq(tb:long_press(10, 240, s), nil)
    T.eq(tb:long_press(10, 10, s), nil)
    T.eq(tb:long_press(80, 10, s), nil)
    T.eq(tb:long_press(600, 600, s), nil)
    s.side_open = false
    tb:layout(s)
    T.eq(tb:long_press(10, 160, s), nil)
end)

T.case("the open top bar holds the drawing tools", function()
    local tb, s = new_toolbar(), state{ top_open = true }
    tb:layout(s)
    T.eq(tb:top_inset(s), 76)
    T.same(tb:rects(s), { { 0, 0, 1264, 76 }, { 0, 76, 76, 76 } })
    T.eq(tb:hit(10, 10, s), "top")
    T.eq(tb:hit(80, 10, s), "pen")
    T.eq(tb:hit(1260, 10, s), "redo")
    T.eq(tb:hit(10, 100, s), "side")
    T.eq(tb:hit(80, 100, s), nil)
    T.eq(#tb.buttons, 15)
    T.eq(tb.buttons[2].def.id, "select")
    s.tool = "eraser"
    tb:layout(s)
    T.eq(#tb.buttons, 16)
    local last = tb.buttons[#tb.buttons]
    T.eq(last.x + last.w, 1264)
end)

T.case("the open side bar stacks the controls under its toggle", function()
    local tb, s = new_toolbar(), state{ side_open = true }
    tb:layout(s)
    T.eq(tb:left_inset(s), 76)
    T.same(tb:rects(s), { { 0, 0, 76, 1680 } })
    T.eq(tb:hit(10, 10, s), "top")
    T.eq(tb:hit(10, 100, s), "side")
    T.eq(tb:hit(10, 160, s), "sync")
    T.eq(tb:hit(10, 160 + 76, s), "lock")
    T.eq(tb:hit(100, 160, s), nil)
    T.same(tb:side_cell_rect("sync"), { 0, 152, 74, 76 })
    T.eq(tb:side_cell_rect("background_off"), nil)
    T.eq(#tb.side_cells, 14)
    T.eq(tb.side_cells[#tb.side_cells].def.id, "close")
    s.has_background = true
    tb:layout(s)
    T.eq(#tb.side_cells, 15)
end)

-- The ids of the side bar cells, comma separated with a comma at each end.
local function side_ids(tb)
    local ids = {}
    for i, cell in ipairs(tb.side_cells) do ids[i] = cell.def.id end
    return "," .. table.concat(ids, ",") .. ","
end

T.case("Mouse and Mac show only while connected; Mouse also while mouse mode is on", function()
    local tb, s = new_toolbar(), state{ side_open = true }
    tb:layout(s)
    T.falsy(tb:side_cell_rect("mouse") or tb:side_cell_rect("screenshot"), side_ids(tb))
    s.connected, s.mouse_shown = true, true
    tb:layout(s)
    local list = side_ids(tb)
    T.truthy(list:find(",sync,lock,mouse,zoom_in,", 1, true), list)
    T.truthy(list:find(",clean,screenshot,notes,", 1, true), list)
    -- Mouse mode on with the connection lost: only Mouse stays.
    s.connected, s.mouse_shown, s.mouse = false, true, true
    tb:layout(s)
    T.truthy(tb:side_cell_rect("mouse"))
    T.falsy(tb:side_cell_rect("screenshot"))
end)

T.case("Delete shows between Clear and Close when the note can be deleted, with the trash icon", function()
    local tb, s = new_toolbar(), state{ side_open = true }
    tb:layout(s)
    T.falsy(tb:side_cell_rect("delete_note"))
    s.can_delete_note = true
    tb:layout(s)
    local list = side_ids(tb)
    T.truthy(list:find(",notes,clear,delete_note,close,$"), list)
    local r = tb:side_cell_rect("delete_note")
    T.eq(tb:hit(10, r[2] + 5, s), "delete_note")
    T.eq(tb.side_cells[#tb.side_cells - 1].def.icon, "trash")
    T.eq(tb.side_cells[#tb.side_cells - 2].def.icon, "clear")
end)

T.case("the side bar has a Page button between Turn and Clean, pressed while the note has a pattern", function()
    local tb, s = new_toolbar(), state{ side_open = true }
    tb:layout(s)
    local r = tb:side_cell_rect("paper")
    T.truthy(r, "the Page button is on the side bar")
    T.eq(tb:hit(10, r[2] + 5, s), "paper")
    local ids = {}
    for i, cell in ipairs(tb.side_cells) do ids[i] = cell.def.id end
    T.truthy(("," .. table.concat(ids, ",") .. ","):find(",rotate,paper,clean,", 1, true), table.concat(ids, ","))
    local def
    for __, cell in ipairs(tb.side_cells) do
        if cell.def.id == "paper" then def = cell.def end
    end
    T.eq(def.toggle, "paper_on")
    T.eq(def.icon, "paper")
end)

T.case("Menu shows when offered, there is no Light or Wi-Fi button, and the side bar still fits sideways", function()
    local tb, s = new_toolbar(), state{ side_open = true, has_menu = true, has_background = true,
        connected = true, mouse_shown = true, can_delete_note = true, can_share = true, can_rename = true }
    tb:layout(s)
    -- Every side button shows: 21 cells, a little shorter than the full
    -- height upright.
    T.eq(#tb.side_cells, #Toolbar.SIDE_BUTTONS)
    T.eq(#tb.side_cells, 21)
    T.eq(tb.side_cells[1].h, 72)
    local tall = tb.side_cells[#tb.side_cells]
    T.truthy(tall.y + tall.h <= 1680, "ends at " .. tall.y + tall.h)
    local ids = {}
    for i, cell in ipairs(tb.side_cells) do ids[i] = cell.def.id end
    local list = "," .. table.concat(ids, ",") .. ","
    T.truthy(list:find(",clean,menu,screenshot,", 1, true), list)
    T.truthy(list:find(",notes,rename_note,share,clear,", 1, true), list)
    T.falsy(list:find(",light,", 1, true) or list:find(",wifi,", 1, true), list)
    T.falsy(tb:side_cell_rect("light") or tb:side_cell_rect("wifi"))
    local y = tb:side_cell_rect("menu")[2]
    T.eq(tb:hit(10, y + 5, s), "menu")
    local wide = Toolbar.new{ width = 1680, screen_height = 1264 }
    wide:layout(s)
    local last = wide.side_cells[#wide.side_cells]
    -- Sideways the cells get shorter, but the 40 pixel icons still fit
    -- with 6 pixels of room above and below.
    T.truthy(last.h < 76 and last.h >= Toolbar.ICON_SIZE + 12, "cell height " .. last.h)
    T.eq(last.h, 52)
    T.truthy(last.y + last.h <= 1264, "the side bar must fit a screen lying on its side, ends at " .. last.y + last.h)
    T.eq(wide:hit(10, last.y + last.h - 1, s), "close")
    T.eq(wide:hit(10, wide.side_cells[2].y, s), wide.side_cells[2].def.id)
end)

T.case("a popup and both bars share the corner", function()
    local tb, s = new_toolbar(), state{ top_open = true, side_open = true }
    tb:open_popup("color")
    tb:layout(s)
    T.eq(tb:top_inset(s), 152)
    T.same(tb:rects(s), { { 0, 0, 1264, 152 }, { 0, 0, 76, 1680 } })
    T.eq(tb:hit(10, 100, s), "side")
    T.eq(tb:hit(10, 160, s), "sync")
    tb.extra_height = 20
    T.eq(tb:top_inset(s), 172)
end)

T.case("the style panel has a row per attribute and gives the picked value", function()
    local Style = require("kobodraw.style")
    local tb, s = new_toolbar(), state{ top_open = true }
    tb:open_popup("style")
    T.eq(#Toolbar.STYLE_ROWS, #Style.ROWS + 1)
    T.eq(Toolbar.STYLE_ROWS[#Toolbar.STYLE_ROWS].key, "paper", "the page pattern is the last row")
    T.eq(tb:popup_height(), #Toolbar.STYLE_ROWS * Toolbar.STYLE_ROW)
    T.eq(tb:top_inset(s), 76 + #Toolbar.STYLE_ROWS * Toolbar.STYLE_ROW)
    tb:open_popup("style")
    T.eq(tb.popup, nil)
    T.eq(tb:top_inset(s), 76)
    tb:open_popup("width")
    T.eq(tb:top_inset(s), 152)
end)

T.case("a popup cell is hit only inside its own row", function()
    local tb = new_toolbar()
    tb.popup = "style"
    tb.popup_cells = {
        { x = 300, y = 76, w = 100, h = 64, value = { key = "backgroundColor", value = "#ffc9c9" } },
        { x = 300, y = 140, w = 100, h = 64, value = { key = "fillStyle", value = "solid" } },
    }
    T.eq(tb:popup_hit(350, 100).key, "backgroundColor")
    T.eq(tb:popup_hit(350, 150).value, "solid")
    T.eq(tb:popup_hit(350, 300), nil)
    T.eq(tb:popup_hit(100, 100), nil)
end)
