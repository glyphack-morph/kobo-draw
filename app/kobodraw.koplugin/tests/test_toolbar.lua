local T = require("helper")

-- Stand-ins for the KOReader modules the toolbar draws with.
package.preload["ffi/blitbuffer"] = function()
    return { COLOR_BLACK = 0, COLOR_WHITE = 1, COLOR_GRAY = 2 }
end
package.preload["ui/font"] = function() return { getFace = function() return {} end } end
package.preload["ui/rendertext"] = function() return {} end
package.preload["ui/renderimage"] = function() return {} end

local Toolbar = require("kobodraw.toolbar")

-- A portrait toolbar; `book` for a page canvas, `right` for the bars in
-- the top right corner.
local function new_toolbar(book, right)
    return Toolbar.new{ width = 1264, screen_height = 1680, book = book, right = right }
end

local function state(fields)
    local s = { tool = "pen", top_open = false, side_open = false, has_places = true }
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
    -- The corner cells met, as indexes first, last of Toolbar.CORNER, and Done.
    T.same({ tb:canvas_parts(60, 30, 40, 10, s) }, { 1, 1, false }, "the top toggle")
    T.same({ tb:canvas_parts(60, 70, 40, 20, s) }, { 1, 2, false }, "both toggles")
    T.same({ tb:canvas_parts(60, 100, 40, 200, s) }, { 2, 2, false }, "the side toggle and below")
    T.same({ tb:canvas_parts(60, 152, 40, 20, s) }, { nil, nil, false }, "under them")
    T.same({ tb:canvas_parts(76, 30, 40, 10, s) }, { nil, nil, false }, "right of them")
    s.top_open = true
    tb:layout(s)
    T.same({ tb:canvas_parts(0, 0, 76, 152, s) }, { 2, 2, false }, "the open top bar holds its toggle")
    s.top_open, s.side_open = false, true
    tb:layout(s)
    T.same({ tb:canvas_parts(0, 0, 76, 152, s) }, { nil, nil, false }, "the open side bar holds both")
    s.side_open, s.writing = false, true
    local d = tb:done_rect(s)
    T.same({ tb:canvas_parts(d[1] - 5, d[2] + 5, 10, 10, s) }, { nil, nil, true }, "Done")
end)

-- A toolbar like new_toolbar's with the bars in the top right corner.
local function right_toolbar(book)
    return new_toolbar(book, true)
end

-- A screen rect { x, y, w, h } mirrored across the 1264 pixel width.
local function mirrored(r)
    return r and { 1264 - r[1] - r[3], r[2], r[3], r[4] }
end

T.case("with the bars on the right everything lies at the mirrored place", function()
  for __, book in ipairs({ false, true }) do
    local left, right = new_toolbar(book), right_toolbar(book)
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
  end
end)

-- Every combination of open bars.
local BAR_STATES = { {}, { top_open = true }, { side_open = true }, { top_open = true, side_open = true } }

T.case("without a page canvas the corner column is the two toggles, as it was", function()
    local want = {
        { { 0, 0, 76, 152 } },
        { { 0, 0, 1264, 76 }, { 0, 76, 76, 76 } },
        { { 0, 0, 76, 1680 } },
        { { 0, 0, 1264, 76 }, { 0, 0, 76, 1680 } },
    }
    for i, f in ipairs(BAR_STATES) do
        local tb, s = new_toolbar(), state(f)
        tb:layout(s)
        T.eq(tb:corner_cells(), 2)
        T.same(tb:rects(s), want[i])
        T.eq(tb:hit(10, 160, s), s.side_open and "sync" or nil)
        T.eq(tb:clearance(10, 160, s), s.side_open and 0 or 8)
        T.same({ tb:canvas_parts(0, 152, 76, 76, s) }, { nil, nil, false })
        if s.side_open then
            T.eq(tb.side_cells[1].y, 152)
        end
    end
end)

T.case("in a page canvas the Book button lies under the toggles, at one place whatever bars are open", function()
    for __, right in ipairs({ false, true }) do
        local plain = new_toolbar(false, right)
        local tb = new_toolbar(true, right)
        -- A pixel column x from the bars' edge.
        local function px(x) return right and 1263 - x or x end
        local cx = right and 1188 or 0
        for __, f in ipairs(BAR_STATES) do
            local s = state(f)
            local what = (right and "right " or "left ") .. tostring(s.top_open) .. " " .. tostring(s.side_open)
            tb:layout(s)
            plain:layout(s)
            T.eq(tb:corner_cells(), 3)
            -- Hit: the toggles where they were, the Book button under them.
            T.eq(tb:hit(px(10), 10, s), "top", what)
            T.eq(tb:hit(px(10), 100, s), "side", what)
            T.eq(tb:hit(px(10), 152, s), "book", what)
            T.eq(tb:hit(px(75), 227, s), "book", what)
            T.eq(tb:hit(px(76), 200, s), nil, what)
            T.eq(tb:hit(px(10), 228, s), s.side_open and "sync" or nil, what)
            -- The pen keeps clear of it.
            T.eq(tb:clearance(px(10), 200, s), 0, what)
            T.eq(tb:clearance(px(40), 238, s), s.side_open and 0 or 10, what)
            T.eq(tb:clearance(right and 1264 - 86 or 86, 200, s), 10, what)
            -- The rects: the plain toolbar's, the corner rect one cell longer
            -- while the side bar is closed.
            local want = plain:rects(s)
            local corner = want[#want]
            if not s.side_open then
                corner[4] = corner[4] + 76
            end
            T.same(tb:rects(s), want, what)
            T.same(tb:rects(s)[#want], s.side_open and { cx, 0, 76, 1680 }
                or { cx, s.top_open and 76 or 0, 76, s.top_open and 152 or 228 }, what)
            -- What passes under it on the canvas paints it again.
            local x0 = right and 1264 - 60 - 40 or 60
            T.same({ tb:canvas_parts(x0, 200, 40, 10, s) }, s.side_open and { nil, nil, false } or { 3, 3, false }, what)
            T.same({ tb:canvas_parts(x0, 0, 40, 400, s) },
                s.side_open and { nil, nil, false } or { s.top_open and 2 or 1, 3, false }, what)
            -- The side bar's cells start one cell lower and still fit.
            if s.side_open then
                T.eq(tb.side_cells[1].y, 228, what)
                T.same(tb:side_cell_rect("sync"), { right and 1190 or 0, 228, 74, 76 }, what)
                local last = tb.side_cells[#tb.side_cells]
                T.truthy(last.y + last.h <= 1680, what)
            else
                T.eq(#tb.side_cells, 0, what)
            end
        end
    end
end)

T.case("the Book button is drawn with its icon, on a white square while it lies on the canvas", function()
    local tb = new_toolbar(true)
    for __, f in ipairs(BAR_STATES) do
        local drawn = {}
        function tb:draw_toggle(__, y, icon, fallback, on_canvas) drawn[y] = { icon, fallback, on_canvas } end
        local s = state(f)
        tb:paint_toggles(nil, s)
        T.same(drawn[152], { "book", "Book", not s.side_open })
        T.same(drawn[76], { s.side_open and "close-side" or "open-side", s.side_open and "^" or "v", not s.side_open })
        T.eq(drawn[0][3], not s.side_open and not s.top_open)
    end
    local plain, drawn = new_toolbar(), {}
    function plain:draw_toggle(__, y) drawn[#drawn + 1] = y end
    plain:paint_toggles(nil, state())
    T.same(drawn, { 0, 76 })
end)

T.case("the Book button's icon is a file of the icons folder", function()
    local dir = debug.getinfo(1, "S").source:match("^@(.*)/tests/[^/]+$")
    local f = io.open(dir .. "/icons/book.svg")
    T.truthy(f, "icons/book.svg")
    local svg = f:read("*a")
    f:close()
    T.truthy(svg:find('viewBox="0 0 24 24"', 1, true))
    T.truthy(svg:find('stroke-width="2"', 1, true))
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
    T.eq(#tb.side_cells, 16)
    T.eq(tb.side_cells[#tb.side_cells].def.id, "close")
    s.has_background = true
    tb:layout(s)
    T.eq(#tb.side_cells, 17)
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
    T.truthy(list:find(",sync,lock,mouse,zoom_in,zoom_out,zoom_reset,fit,home,", 1, true), list)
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

T.case("Places follows Home in the side bar and has its icon file", function()
    local tb, s = new_toolbar(), state{ side_open = true }
    tb:layout(s)
    local ids = {}
    for i, cell in ipairs(tb.side_cells) do ids[i] = cell.def.id end
    local list = "," .. table.concat(ids, ",") .. ","
    T.truthy(list:find(",home,places,", 1, true), list)
    local cell = tb:side_cell_rect("places")
    T.truthy(cell, "Places is shown")
    local def
    for _, item in ipairs(tb.side_cells) do
        if item.def.id == "places" then def = item.def end
    end
    T.eq(def.label, "Places")
    T.eq(def.icon, "places")
    local dir = debug.getinfo(1, "S").source:match("^@(.*)/tests/[^/]+$")
    local f = io.open(dir .. "/icons/places.svg")
    T.truthy(f, "icons/places.svg")
    local svg = f:read("*a")
    f:close()
    T.truthy(svg:find('viewBox="0 0 24 24"', 1, true))
    T.truthy(svg:find('stroke-width="2"', 1, true))
end)

T.case("Menu shows when offered, there is no Light or Wi-Fi button, and the side bar still fits sideways", function()
    local tb, s = new_toolbar(), state{ side_open = true, has_menu = true, has_background = true,
        connected = true, mouse_shown = true, can_delete_note = true, can_share = true, can_rename = true }
    tb:layout(s)
    -- Every side button shows but Sheet (only in a book canvas): 23
    -- cells, a little shorter than the full height upright.
    T.eq(#tb.side_cells, #Toolbar.SIDE_BUTTONS - 1)
    T.eq(#tb.side_cells, 23)
    T.eq(tb.side_cells[1].h, 66)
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
    -- with 4 pixels of room above and below.
    T.truthy(last.h < 76 and last.h >= Toolbar.ICON_SIZE + 8, "cell height " .. last.h)
    T.eq(last.h, 48)
    T.truthy(last.y + last.h <= 1264, "the side bar must fit a screen lying on its side, ends at " .. last.y + last.h)
    T.eq(wide:hit(10, last.y + last.h - 1, s), "close")
    T.eq(wide:hit(10, wide.side_cells[2].y, s), wide.side_cells[2].def.id)
    -- In a book canvas (Rename and Sheet, the Book button in the corner):
    -- all 24 cells from 228 pixels down, 60 high upright and 43 sideways,
    -- so the 40 pixel icons still fit; with the Mac not connected (no
    -- Mouse, Mac and Hide) 21 cells, 49 high sideways.
    s.has_sheet = true
    for __, c in ipairs({ { 1264, 1680, 60, true }, { 1680, 1264, 43, true }, { 1680, 1264, 49, false } }) do
        s.connected, s.mouse_shown, s.has_background = c[4], c[4], c[4]
        local bar = Toolbar.new{ width = c[1], screen_height = c[2], book = true }
        bar:layout(s)
        T.eq(#bar.side_cells, c[4] and 24 or 21)
        T.eq(bar.side_cells[1].h, c[3], c[1] .. " wide")
        local final = bar.side_cells[#bar.side_cells]
        T.truthy(final.y + final.h <= c[2] and final.h >= Toolbar.ICON_SIZE + 2, "ends at " .. final.y + final.h)
    end
    -- Beside a page alone (one page at a time, another layout's note: no
    -- Rename, no Sheet, no Places, the Book button in the corner): 21
    -- cells, 69 high upright and 49 sideways, with 4 or 5 pixels of room
    -- around the icons; 52 sideways without the Book button.
    s.can_rename, s.has_sheet, s.has_places = false, false, false
    s.connected, s.mouse_shown, s.has_background = true, true, true
    for __, c in ipairs({ { 1264, 1680, true, 69 }, { 1680, 1264, true, 49 }, { 1680, 1264, false, 52 } }) do
        local bar = Toolbar.new{ width = c[1], screen_height = c[2], book = c[3] }
        bar:layout(s)
        T.eq(#bar.side_cells, 21)
        T.eq(bar.side_cells[1].h, c[4], c[1] .. " wide")
        local final = bar.side_cells[#bar.side_cells]
        T.truthy(final.y + final.h <= c[2] and final.h >= Toolbar.ICON_SIZE + 8, "ends at " .. final.y + final.h)
    end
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

T.case("the pen menu holds the top bar's buttons, whole on the screen beside the pen, away from the hand", function()
    local full = { tool = "eraser", can_highlight = true }
    for __, c in ipairs({ { 1264, 1680, 76, 76 }, { 1680, 1264, 76, 74 } }) do
        for __, right in ipairs({ false, true }) do
            for __, f in ipairs({ {}, full, { top_open = true, side_open = true } }) do
                local tb = Toolbar.new{ width = c[1], screen_height = c[2], right = right }
                local s = state(f)
                local top = tb:top_inset(s)
                for x = 0, c[1] - 1, 97 do
                    for y = top, c[2] - 1, 113 do
                        tb:open_menu(x, y, s)
                        local m = tb.menu
                        local where = table.concat(m, ",") .. " for " .. x .. "," .. y
                        -- The bars' edge column stays free, and a gap to the pen.
                        local edge = tb:edge_x(m[1], m[3])
                        T.truthy(edge >= 76 and edge + m[3] <= c[1] and m[2] >= top and m[2] + m[4] <= c[2], where)
                        T.truthy(x < m[1] and m[1] - x >= Toolbar.MENU_GAP - 1
                            or x >= m[1] + m[3] and x - m[1] - m[3] >= Toolbar.MENU_GAP - 1, where)
                        if x > 200 and x < c[1] - 200 then
                            T.eq(m[1] > x, right, "the side the bars are on, " .. where)
                        end
                    end
                end
                T.eq(#tb.menu_cells, f == full and #Toolbar.TOP_BUTTONS or 15)
                T.eq(tb.menu_cells[1].h, f == full and c[4] or c[3], "cells as large as on the bar")
            end
        end
    end
end)

T.case("while it is open only the pen menu answers; a popup shows in its place", function()
    local tb, s = new_toolbar(), state{ top_open = true, side_open = true }
    tb:layout(s)
    tb:open_menu(600, 800, s)
    T.same(tb.menu, { 484, 230, 76, 1140 })
    T.same({ tb:hit(500, 235, s) }, { "pen" })
    T.same({ tb:hit(500, 230 + 9 * 76 + 5, s) }, { "color", true }, "stays open")
    T.eq(tb:hit(500, 229, s), nil)
    T.eq(tb:hit(400, 235, s), nil)
    T.eq(tb:hit(10, 10, s), nil, "a toggle")
    -- The colours: at the height of the button, the edge toward the pen kept.
    tb:open_popup("color", s)
    T.same(tb.menu, { 560 - 5 * 76, 230 + 9 * 76, 5 * 76, 76 })
    T.eq(tb:hit(500, 230 + 9 * 76 + 5, s), nil)
    T.eq(tb:top_inset(s), 76, "not under the bar")
    tb:close_popup()
    T.truthy(tb.menu == nil and tb.popup == nil)
    tb:open_menu(600, 1600, s)
    tb:open_popup("style", s)
    T.same(tb.menu, { 76, 1680 - tb:popup_height(), 1264 - 76, tb:popup_height() }, "whole on the screen")
    tb:close_popup()
end)
