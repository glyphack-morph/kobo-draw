--[[
Notes beside a page with all pages in one column (the setting
page_notes "column", canvas_column.lua) in the real KOReader reader: run
by tests/real/run.sh like reader.lua (drive.lua has the input and the
helpers), on the mixed-size test PDF (make_pdf.lua: A4, landscape, A4
turned by /Rotate 90, small) and on Alice.pdf. Every page render is
logged (PageBackdrop.render_part), every file write counted (Store:save).
Screenshots go to $KOBODRAW_REAL_OUT, named c-<book>-*.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local T = D.T
local Screen = Device.screen
local note, wait = D.note, D.wait
local TOOL_FINGER, TOOL_PEN = D.TOOL_FINGER, D.TOOL_PEN

-- Every page render, by page number (wrapped once the plugin loaded).
local renders = {}

-- The pages rendered since render number `from`, as a string.
local function rendered(from)
    local out = {}
    for i = from + 1, #renders do out[#out + 1] = renders[i] end
    return table.concat(out, " ")
end

local function main(ui)
    local SW, SH = Screen:getWidth(), Screen:getHeight()
    local mixed = ui.document.file:match("test%.pdf$") ~= nil
    local tag = mixed and "mixed" or "alice"
    local function shot(name) return D.shot("c-" .. tag .. "-" .. name) end
    local plugin = ui.kobodraw
    local PageBackdrop = require("kobodraw.page_backdrop")
    local Column = require("kobodraw.page_column")
    local CanvasColumn = require("kobodraw.canvas_column")
    local render_part = PageBackdrop.render_part
    PageBackdrop.render_part = function(document, page, ...)
        renders[#renders + 1] = page
        return render_part(document, page, ...)
    end
    local Canvas = require("kobodraw.canvas_widget")
    local PageNotes = require("kobodraw.page_notes")
    local store = plugin.shared.store
    local book = plugin:open_book()
    local of = ui.document:getPageCount()

    local saves = 0
    local real_save = store.save
    function store:save(...)
        saves = saves + 1
        return real_save(self, ...)
    end

    T.case("the setting is on one canvas", function()
        plugin.shared.settings:set("page_notes", "column")
        T.eq(plugin.shared.settings:get("page_notes"), "column")
    end)

    ui:handleEvent(Event:new("SetScrollMode", false))
    ui:handleEvent(Event:new("SetZoomMode", "pagewidth"))
    wait(1)
    D.clear_popups(ui)
    wait(0.5)

    -- The column as the canvas shows it now: the column view and each
    -- page's screen rect, for the pages whose band meets the screen.
    local function rects(c)
        local cv = c:column_view(c:shown_view())
        local L = c.column.layout
        local out = {}
        -- The book's free sheet (number 0) is no page of the book.
        for _, n in ipairs(L:pages_in(cv.y, cv.y + SH / cv.scale, c.column.active)) do
            if n >= 1 then
                local x, y, w, h = L:screen_rect(n, cv)
                out[#out + 1] = { n = n, x = x, y = y, w = w, h = h }
            end
        end
        return out, cv
    end
    local function describe(list)
        local t = {}
        for _, r in ipairs(list) do t[#t + 1] = string.format("p%d (%d, %d) %dx%d", r.n, r.x, r.y, r.w, r.h) end
        return table.concat(t, "; ")
    end
    local function held_list(c)
        local t = {}
        for n in pairs(c.column.held) do t[#t + 1] = n end
        table.sort(t)
        return table.concat(t, " ")
    end
    -- Bytes held for document pages: the renders and their black and
    -- white copies.
    local function held_bytes(c)
        local sum = 0
        for _, e in pairs(c.column.held) do
            local h = e.backdrop.held
            if h then
                sum = sum + tonumber(h.bb.stride) * h.bb:getHeight()
                if h.rough then sum = sum + tonumber(h.rough.stride) * h.rough:getHeight() end
            end
        end
        return sum
    end
    -- Every page on screen shows the document's page as the reader
    -- renders it, below the toolbar and inside its edge line; returns
    -- the worst share.
    local function pages_right(c, label)
        local worst = 0
        local list, cv = rects(c)
        for _, r in ipairs(list) do
            local x1, y1 = math.max(0, r.x + 1), math.max(D.below_toolbar(c), r.y + 1)
            local x2, y2 = math.min(SW, r.x + r.w - 1), math.min(SH, r.y + r.h - 1)
            local zoom = cv.scale * c.column.layout.w / ui.document:getNativePageDimensions(r.n).w
            local share = D.screen_shows_page(ui, r.n, r.x, r.y, r.w, r.h, x1, y1, x2 - x1, y2 - y1, zoom)
            if share then
                T.truthy(share < 0.01, label .. ": page " .. r.n .. " is not shown as the reader renders it")
                worst = math.max(worst, share)
            end
        end
        return worst
    end
    -- Rough frames sent while fn runs: the grey or coloured pixels in
    -- their drag band (every third pixel), the toolbar left out.
    local function rough_frames(c, fn)
        local frames = {}
        c.send_rough_frame = function(self, ...)
            local top, band = self:drag_band()
            local grey = 0
            for y = top, top + band - 1, 3 do
                for x = 0, SW - 1, 3 do
                    local p = Screen.bb:getPixel(x, y):getColorRGB32()
                    if not ((p.r == 0 and p.g == 0 and p.b == 0) or (p.r == 255 and p.g == 255 and p.b == 255))
                            and not self:on_chrome(x, y) then
                        if grey == 0 then
                            note(string.format("rough frame %d: band %d+%d, first grey pixel at (%d, %d): %d %d %d",
                                #frames + 1, top, band, x, y, p.r, p.g, p.b))
                        end
                        grey = grey + 1
                    end
                end
            end
            frames[#frames + 1] = grey
            return Canvas.send_rough_frame(self, ...)
        end
        local ok, err = pcall(fn)
        c.send_rough_frame = nil
        if not ok then error(err, 0) end
        return frames
    end
    local function close(c)
        if Canvas.current() then
            c:onClose()
            wait(1.5)
        end
        D.clear_popups(ui)
    end

    if mixed then
        T.case("a pen swipe opens the column: the page at the reader's place, outlines first, each page rendered once after",
            D.guarded(function()
                ui:handleEvent(Event:new("GotoPage", 2))
                wait(1)
                local place = require("kobodraw.page_overlay").places(ui.view, 0, 0)[1]
                local r0 = #renders
                D.contact(TOOL_PEN, 1, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
                local c = Canvas.current()
                T.truthy(c and c.column, "no column of pages")
                local list = rects(c)
                note("reader: page", place.page, "zoom", place.zoom, "top", place.oy, "; column:", describe(list))
                shot("01-open-outlines")
                T.eq(rendered(r0), "", "rendered before the queue ran")
                -- Outlines: black at the neighbours' edges on screen.
                local bb = Screen.bb
                for _, r in ipairs(list) do
                    local x = math.floor((math.max(r.x, 0) + math.min(r.x + r.w, SW)) / 2)
                    for _, y in ipairs({ r.y, r.y + r.h - 1 }) do
                        if r.n ~= 2 and y >= D.below_toolbar(c) and y < SH then
                            T.truthy(bb:getPixel(x, y):getColor8().a < 0x40, "no outline at page " .. r.n .. ", y " .. y)
                        end
                    end
                end
                wait(3)
                shot("02-open-rendered")
                note("renders after the queue ran:", rendered(r0), "; held", held_list(c))
                local by = {}
                for _, r in ipairs(list) do by[r.n] = r end
                local p = by[2]
                T.truthy(p, "page 2 not on screen")
                local w = math.floor(place.zoom * ui.document:getNativePageDimensions(2).w + 0.5)
                T.truthy(math.abs(p.w - w) <= 1, "page width differs from the reader's: " .. p.w .. " vs " .. w)
                T.truthy(math.abs(p.y - place.oy) <= 1, "page top differs from the reader's")
                T.truthy(math.abs(p.x + p.w - SW / 3) <= 1, "the page's right edge is not at a third")
                T.truthy(by[1] and by[3], "pages 1 and 3 are not above and below")
                local gap = c.column.layout.gap * c:column_view().scale
                T.truthy(math.abs(by[1].y + by[1].h + gap - p.y) <= 1.5, "page 1 is not right above")
                T.truthy(math.abs(p.y + p.h + gap - by[3].y) <= 1.5, "page 3 is not right below")
                local order = {}
                for n in rendered(r0):gmatch("%d+") do order[#order + 1] = tonumber(n) end
                T.eq(order[1], 2, "the opened page first")
                table.sort(order)
                T.eq(table.concat(order, " "), "1 2 3", "each page on screen once")
                pages_right(c, "opened")
                close(c)
            end, function() close(Canvas.current()) end))

        T.case("the page keys move by exactly one page across pages of different sizes", D.guarded(function()
            ui:handleEvent(Event:new("GotoPage", 1))
            wait(1)
            PageNotes.open(plugin)
            wait(3)
            local c = Canvas.current()
            local L = c.column.layout
            for _, step in ipairs({ 1, 1, 1, 1, -1, -1 }) do
                local m = c:middle_page()
                local __, y0 = L:screen_rect(m, c:column_view())
                D.key(step > 0 and "RPgFwd" or "RPgBack")
                wait(2)
                local target = math.max(1, math.min(of, m + step))
                local __, y1 = L:screen_rect(target, c:column_view())
                note(string.format("key %+d from middle page %d (top %d): page %d's top now %d; middle %d",
                    step, m, y0, target, y1, c:middle_page()))
                if target ~= m then
                    T.truthy(math.abs(y1 - y0) <= 1, "page " .. target .. " is not where page " .. m .. " was")
                end
            end
            shot("03-after-keys")
            local middle = c:middle_page()
            close(c)
            T.eq(ui:getCurrentPage(), middle, "the reader is not on the page in the middle")
        end, function() close(Canvas.current()) end))

        T.case("zoomed out to the column's limit: pages of every size and the turned page stack without overlap, "
                .. "nothing above the first or below the last", D.guarded(function()
            ui:handleEvent(Event:new("GotoPage", 2))
            wait(1)
            PageNotes.open(plugin)
            wait(2)
            local c = Canvas.current()
            for _ = 1, 4 do
                local gs = D.two({ 500, 1000 }, { 900, 1000 }, { 680, 1000 }, { 720, 1000 }, 10)
                wait(2)
                note("pinch:", D.names(gs), "; scale", c:column_view().scale)
            end
            -- Page 1's top to y 200, where the whole column fits.
            local list = rects(c)
            if list[1].n == 1 and math.abs(200 - list[1].y) > 80 then
                D.contact(TOOL_FINGER, 0, 1000, 800, 1000, 800 + 200 - list[1].y, 12)
                wait(2)
            end
            local cv
            list, cv = rects(c)
            note("scale", cv.scale, "; column:", describe(list))
            shot("04-zoomed-out")
            T.truthy(cv.scale >= CanvasColumn.MIN_ZOOM - 1e-9, "zoomed out past the column's limit")
            T.eq(#list, of, "not every page shows")
            local gap = c.column.layout.gap * cv.scale
            for i, r in ipairs(list) do
                local size = ui.document:getNativePageDimensions(r.n)
                T.truthy(math.abs(r.h - r.w * size.h / size.w) <= 1.5, "page " .. r.n .. " has not its own shape")
                local nxt = list[i + 1]
                if nxt then
                    T.truthy(nxt.y >= r.y + r.h, "page " .. nxt.n .. " overlaps page " .. r.n)
                    T.truthy(math.abs(nxt.y - (r.y + r.h) - gap) <= 1.5, "the gap after page " .. r.n)
                end
            end
            pages_right(c, "zoomed out")
            -- Above the first page and below the last: white, no outline.
            local first, last = list[1], list[#list]
            local top = D.below_toolbar(c)
            local above = D.dark(Screen.bb, first.x, top, first.w, math.max(0, first.y - top - 2))
            local below = D.dark(Screen.bb, last.x, last.y + last.h + 2, last.w, SH - last.y - last.h - 2)
            note("dark pixels above page 1:", above, "; below page", last.n .. ":", below)
            T.eq(first.n, 1)
            T.eq(last.n, of)
            T.eq(above, 0, "something above the first page")
            T.eq(below, 0, "something below the last page")
            T.eq(c.column.layout:page_at(-1e9, 2), 0, "the free sheet lies above page 1")
            T.eq(c.column.layout:page_at(1e9, 2), of)
            close(c)
        end, function() close(Canvas.current()) end))
    else
        local p = 10
        local c
        T.case("a finger pan across three pages: each page that comes on screen rendered once, pages that left freed, "
                .. "rough frames black and white", D.guarded(function()
            ui:handleEvent(Event:new("GotoPage", p))
            wait(1)
            PageNotes.open(plugin)
            wait(3)
            c = Canvas.current()
            shot("01-open")
            local first = {}
            for n, e in pairs(c.column.held) do first[n] = e end
            local r0 = #renders
            local frames = rough_frames(c, function()
                for i = 1, 6 do
                    local gs = D.contact(TOOL_FINGER, 0, 1000, 1400, 1000, 560, 12)
                    if i == 1 then note("pan gestures:", D.names(gs)) end
                    wait(2)
                end
            end)
            shot("02-after-pan")
            local list = rects(c)
            note("rough frames:", #frames, "; renders", rendered(r0), "; held", held_list(c), "; on screen", describe(list))
            T.truthy(#frames > 3, "too few rough frames")
            for i, g in ipairs(frames) do T.eq(g, 0, "grey or colour in rough frame " .. i) end
            local seen = {}
            for n in rendered(r0):gmatch("%d+") do
                T.eq(seen[n], nil, "page " .. n .. " rendered twice")
                seen[n] = true
            end
            for _, r in ipairs(list) do
                T.truthy(c.column.held[r.n] and c.column.held[r.n].backdrop.held, "page " .. r.n .. " on screen is not rendered")
            end
            for n, e in pairs(first) do
                if n ~= p and not c.column.held[n] then
                    T.eq(e.backdrop.held, nil, "page " .. n .. " left but its render is held")
                end
            end
            T.eq(first[p].backdrop.held, nil, "the active page's render is held off screen")
            T.truthy(list[1].n >= p + 2, "did not pan across three pages")
            pages_right(c, "after the pan")
        end, function() end))

        T.case("a pinch out to the zoom limit and back: the pages right at each zoom, memory held bounded", D.guarded(function()
            T.truthy(c, "no canvas")
            local worst_bytes, scales = 0, {}
            local limit = 2 * PageBackdrop.HOLD_SCREENS * SW * SH * 4
            local function step(a1, b1, a2, b2)
                D.two(a1, b1, a2, b2, 10)
                wait(2.5)
                local cv = c:column_view()
                scales[#scales + 1] = string.format("%.3f", cv.scale)
                local bytes = held_bytes(c)
                local list = rects(c)
                worst_bytes = math.max(worst_bytes, bytes)
                note(string.format("scale %.3f: %d pages held (%s), %.1f MB held, on screen %s", cv.scale,
                    select(2, held_list(c):gsub("%d+", "")), held_list(c), bytes / 1e6, describe(list)))
                T.truthy(bytes <= #list * limit, "more memory held than the pages on screen need")
                shot(string.format("zoom-%02d-%.2f", #scales, cv.scale))
                pages_right(c, "scale " .. scales[#scales])
                return cv.scale
            end
            local prev = c:column_view().scale
            for i = 1, 8 do
                local s = step({ 150, 900 }, { 250, 900 }, { 0, 900 }, { 400, 900 })
                if math.abs(s - prev) < 1e-6 then break end
                prev = s
            end
            for _ = 1, 12 do
                local s = step({ 0, 900 }, { 400, 900 }, { 150, 900 }, { 250, 900 })
                if math.abs(s - prev) < 1e-6 then break end
                prev = s
            end
            note("scales:", table.concat(scales, " "), "; most held", string.format("%.1f MB", worst_bytes / 1e6))
            T.truthy(D.plugin_errors()[1] == nil, table.concat(D.plugin_errors(), "\n"))
        end, function() close(c) end))

        local strokes = {}
        T.case("pen strokes on the opened page and on the next page: each in its own note in page units, "
                .. "no write and no render at the switch", function()
            ui:handleEvent(Event:new("GotoPage", p))
            wait(1)
            PageNotes.open(plugin)
            wait(3)
            c = Canvas.current()
            T.eq(c.column.active, p)
            -- Half a page up, so page p + 1 shows below page p.
            local gs = D.contact(TOOL_FINGER, 0, 1000, 1300, 1000, 500, 12)
            wait(3)
            note("half a page up:", D.names(gs), "; top widget is the canvas:", tostring(UIManager._window_stack[#UIManager._window_stack].widget == c))
            local switches = {}
            local real = c.column_pen_mode
            c.column_pen_mode = function(self, ...)
                local s0, r0, a0 = saves, #renders, self.column.active
                local mode = real(self, ...)
                if self.column.active ~= a0 then
                    switches[#switches + 1] = { from = a0, to = self.column.active, saves = saves - s0, renders = #renders - r0 }
                end
                return mode
            end
            local L = c.column.layout
            local function stroke(n, fy)
                local list = rects(c)
                local r
                for _, q in ipairs(list) do if q.n == n then r = q end end
                note("before the stroke on page", n, ":", describe(list))
                local y = r.y + r.h * fy
                local x1, x2 = math.max(r.x, 0) + 40, r.x + r.w - 60
                local cv = c:column_view()
                local nx, ny = Column.note_view(cv, L:top(n), 1):to_canvas(x1, y)
                D.contact(TOOL_PEN, 1, x1, y, x2, y + 40, 12)
                wait(1)
                strokes[#strokes + 1] = { n = n, x = nx, y = ny, w = L.w }
            end
            stroke(p, 0.75)
            stroke(p + 1, 0.15)
            note("switches:", #switches, switches[1] and string.format("%d -> %d, %d saves, %d renders",
                switches[1].from, switches[1].to, switches[1].saves, switches[1].renders))
            T.eq(#switches, 1, "the pen did not switch pages once")
            T.eq(switches[1] and switches[1].saves, 0, "the switch wrote a file")
            T.eq(switches[1] and switches[1].renders, 0, "the switch rendered")
            note("after the strokes:", describe(rects(c)))
            shot("06-two-strokes")
            close(c)
            for _, s in ipairs(strokes) do
                local id = store:find_page(book, s.n)
                local nt = id and store:load(id)
                T.truthy(nt and #nt.elements == 1, "page " .. s.n .. "'s note is not on disk with its stroke")
                if nt then
                    local el = nt.elements[1]
                    local k = s.w / nt.page.w
                    local x, y = el.x + el.points[1][1], el.y + el.points[1][2]
                    note(string.format("page %d: first point (%.1f, %.1f), expected (%.1f, %.1f) in a page %dx%.0f",
                        s.n, x, y, s.x / k, s.y / k, nt.page.w, nt.page.h))
                    T.truthy(math.abs(x - s.x / k) < 4 and math.abs(y - s.y / k) < 4, "page " .. s.n .. ": not in its own units")
                    T.truthy(x > 0 and x < nt.page.w and y > 0 and y < nt.page.h, "page " .. s.n .. ": not on its page")
                    s.nt = nt
                end
            end
        end)

        T.case("closing sends the reader to the page in the middle; the reader shows both pages' ink", D.guarded(function()
            T.truthy(strokes[2] and strokes[2].nt, "no notes")
            ui:handleEvent(Event:new("SetScrollMode", true))
            ui:handleEvent(Event:new("GotoPage", p))
            wait(1.5)
            ui:handleEvent(Event:new("ScrollPanRel", 900))
            wait(1.5)
            D.clear_popups(ui)
            D.check_overlay(ui, "column", "c-alice-07-reader-ink", { strokes[1].nt, strokes[2].nt })
        end, function()
            ui:handleEvent(Event:new("SetScrollMode", false))
            wait(1)
        end))

        T.case("closing the column puts the reader on the page in the middle", function()
            ui:handleEvent(Event:new("GotoPage", p))
            wait(1)
            PageNotes.open(plugin)
            wait(2)
            c = Canvas.current()
            D.key("RPgFwd")
            wait(1.5)
            D.key("RPgFwd")
            wait(1.5)
            local middle = c:middle_page()
            close(c)
            note("middle page", middle, "; reader on", ui:getCurrentPage())
            T.eq(middle, p + 2)
            T.eq(ui:getCurrentPage(), middle)
        end)
    end

    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)
end

D.run("column.lua", 1, main)
