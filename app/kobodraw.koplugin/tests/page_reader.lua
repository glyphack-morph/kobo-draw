--[[
The fake reader of the page canvas runs (smoke_page_canvas.lua,
smoke_page_column.lua): the fake reader of smoke_env.lua given what
page_notes.lua reads of KoboDraw's reader:
  - a ReaderView stand-in with state, visible_area and page_scroll
    (vendor/koreader/frontend/apps/reader/modules/readerview.lua, as
    smoke_page_overlay.lua has it), or view_mode and state for a flowing
    book (o.epub),
  - the document of tests/fake_document.lua with getPageCount, a flowing
    one for o.epub,
  - touch zones as InputContainer:registerTouchZones orders them
    (ui/widget/container/inputcontainer.lua: a zone runs before the ids
    in its overrides) and onGesture walks them (line 266: the first
    handler that returns true keeps the gesture), with readerpaging's
    "paging_swipe" zone (readerpaging.lua, line 131), or readerrolling's
    "rolling_swipe", turning the page
    and the gestures plugin's "multiswipe" zone, and unRegisterTouchZones,
  - pan_scroll(dy), a pan that scrolled the page, put back at
    HandledAsSwipe.
And the helpers both runs use.
]]

local tests_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]+$")
local Event = require("ui/event")
local FakeDocument = dofile(tests_dir .. "/fake_document.lua")

local PageReader = {}

function PageReader.new_reader(Env, o)
    PageReader.Env = Env
    local reader = Env.new_reader(o)
    local doc = reader.paging and FakeDocument.new{ pages = 10 } or FakeDocument.flowing{ pages = 30 }
    for k, v in pairs(doc) do
        reader.document[k] = v
    end
    doc._document.owner = reader.document
    if reader.paging then
        function reader.document:getPageCount() return self.pages end
        reader.document.getNativePageDimensions = doc.getNativePageDimensions
        -- The page at zoom 1.5: 450 by 630 pixels, 75 from the left and 20
        -- from the top (ReaderView's state and visible_area).
        reader.view = {
            page_scroll = false, page_gap = { height = 8 }, page_states = {},
            state = { page = o.page or 3, zoom = 1.5, offset = { x = 75, y = 20 }, rotation = 0 },
            visible_area = { x = 0, y = 0, w = 450, h = 630 },
        }
    else
        -- A flowing book in page mode: the page is the screen
        -- (readerview.lua drawPageView); rendering_state as ReaderRolling
        -- has it while it lays the book out again.
        reader.page = o.page or 3
        reader.rolling.rendering_state = nil
        reader.view = { view_mode = "page", state = { page = reader.page, offset = { x = 0, y = 0 } },
            dimen = { w = Env.Screen:getWidth(), h = Env.Screen:getHeight() } }
    end
    reader.view.ui, reader.view.document = reader, reader.document
    -- ReaderBookmark:removeItemByIndex, which ReaderHighlight:deleteHighlight
    -- calls (readerbookmark.lua line 457).
    reader.bookmark = { removed = 0 }
    function reader.bookmark.getBookmarkType(item)
        return item.note and "note" or item.drawer and "highlight" or "bookmark"
    end
    function reader.bookmark:removeItemByIndex(i)
        self.removed = self.removed + 1
        return table.remove(reader.annotation.annotations, i)
    end
    -- registerTouchZones: a zone runs before the zones it overrides, and
    -- one of the same id is replaced; unRegisterTouchZones takes them out
    -- by id.
    reader.zones = {}
    function reader:unRegisterTouchZones(list)
        for _, z in ipairs(list) do
            for i = #self.zones, 1, -1 do
                if self.zones[i].id == z.id then
                    table.remove(self.zones, i)
                end
            end
        end
    end
    function reader:registerTouchZones(list)
        self:unRegisterTouchZones(list)
        for _, z in ipairs(list) do
            local at = #self.zones + 1
            for i, other in ipairs(self.zones) do
                for _, id in ipairs(z.overrides or {}) do
                    if other.id == id and i < at then
                        at = i
                    end
                end
            end
            table.insert(self.zones, at, z)
        end
    end
    -- readerpaging.lua: in continuous mode a pan that starts up or down
    -- scrolls the page (onPan, line 405) before the detector knows the
    -- contact is a swipe; a module that keeps the swipe sends
    -- HandledAsSwipe, which puts the page back (onHandledAsSwipe, line
    -- 525). pan_scroll(dy) is such a pan.
    function reader:pan_scroll(dy)
        self.panned_from = self.panned_from or self.view.state.offset.y
        self.view.state.offset.y = self.view.state.offset.y - dy
    end
    local handle = reader.handleEvent
    function reader:handleEvent(ev)
        if ev.name == "HandledAsSwipe" and self.panned_from then
            self.view.state.offset.y, self.panned_from = self.panned_from, nil
        end
        local r = handle(self, ev)
        if ev.name == "GotoPage" then
            self.view.state.page = ev.args[1]
            if self.view.view_mode == "scroll" then
                self.document._document:gotoPage(ev.args[1])
            end
        end
        return r
    end
    -- readerpaging's swipe zone: a swipe to the left turns forward; the
    -- gestures plugin's multiswipe zone (plugins/gestures.koplugin,
    -- setupGesture) keeps every multiswipe.
    reader:registerTouchZones({ {
        id = reader.paging and "paging_swipe" or "rolling_swipe", ges = "swipe",
        handler = function(ges)
            reader:handleEvent(Event:new("GotoViewRel", ges.direction == "west" and 1 or -1))
            return true
        end,
    }, {
        id = "multiswipe", ges = "multiswipe",
        handler = function() return true end,
    } })
    -- onGesture: the first zone whose handler returns true keeps it.
    function reader:gesture(ges)
        for _, z in ipairs(self.zones) do
            if z.ges == ges.ges and z.handler(ges) then
                return z.id
            end
        end
    end
    return reader
end

-- The flowing book of `reader` in scroll mode, at pixel `pos` of the fake
-- document (page n starts at n * 1000); back in page mode without one.
function PageReader.scroll(reader, pos)
    local doc, rolling = reader.document, reader.rolling
    local cre = doc._document
    reader.view.view_mode = pos and "scroll" or "page"
    doc._view_mode = pos and 0 or 1
    cre:setViewMode(doc._view_mode)
    cre:renderDocument()
    -- readerrolling.lua: _gotoPos.
    function rolling:_gotoPos(to)
        cre:gotoPos(to)
        reader.page = cre:getCurrentPage()
    end
    function doc:getXPointer() return "/at" .. cre:getCurrentPos() end
    if pos then
        rolling:_gotoPos(pos)
    else
        cre:gotoPage(1)
    end
end

function PageReader.close(c)
    c:onClose()
    PageReader.Env.tick()
    PageReader.Env.check_errors()
end

-- A press of a key (or its repeat while held) as KOReader sends it to
-- the topmost widget.
function PageReader.key(name, repeated)
    local Env = PageReader.Env
    Env.press_key(name, repeated)
    Env.check_errors()
end

-- True when an InfoMessage with this text was shown.
function PageReader.has_text(text)
    for _, w in ipairs(PageReader.Env.widgets_of("info")) do
        if w.text == text then
            return true
        end
    end
    return false
end

-- Black pixels in the canvas buffer around a screen point.
function PageReader.ink_at(c, x, y)
    for dy = -2, 2 do
        for dx = -2, 2 do
            local p = c.canvas_bb:getPixel(x + dx, y + dy):getColorRGB32()
            if p.r < 80 and p.g < 80 and p.b < 80 then
                return true
            end
        end
    end
    return false
end

return PageReader
