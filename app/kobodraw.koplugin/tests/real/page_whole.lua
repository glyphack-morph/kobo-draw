--[[
A page written on in the canvas is whole in the Mac's file while the canvas
is still open: run by tests/real/run.sh on test.epub, with a real hub it
built and paired with (as hub.lua; drive.lua has the input).

What the owner does: Draw on this page, write, scroll to the page above (or
below) in the same canvas and write there too, the Mac connected all along.
The page scrolled to has no note before that ink. In the book's file it must
be the page itself (its lines of text, or its picture) with its chapter's
place, not an empty outline: without Sync notes now, and without closing the
canvas. The same with one page at a time, and when the canvas closes right
after the ink, also with the Wi-Fi gone for a moment then.

Environment: as hub.lua.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Device = require("device")
local lfs = require("libs/libkoreader-lfs")

local T = D.T
local SW, SH = Device.screen:getWidth(), Device.screen:getHeight()
local export = os.getenv("KOBODRAW_HUB_EXPORT")
-- The page the canvas opens on, well inside a chapter.
local START = 12
-- How long the page may take to be whole on the Mac, in seconds: the pen
-- is away all that time.
local SOON = 15

local function read(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("*a")
    f:close()
    return s
end

local function main(ui)
    local plugin = ui.kobodraw
    local Canvas = require("kobodraw.canvas_widget")
    local codec = require("kobodraw.jsoncodec")
    local shared = plugin.shared
    local pairing = assert(codec.decode(read(os.getenv("KOBODRAW_HUB_STATE"))))
    shared.macs:add({ fingerprint = pairing.fingerprint, token = pairing.token, hub = pairing.hub, host = "127.0.0.1" })
    shared.settings:set("hub_port", tonumber(pairing.addr:match("%d+$")))
    plugin:use_hub("127.0.0.1")

    -- How page n shows in the book's file: "picture", "text" (an outline
    -- with its lines of text) or "outline", with ", placed" when it says
    -- where the page is in the text; "nothing" when the page is not there.
    local function on_mac(n)
        for name in lfs.dir(export) do
            if name:find("^[^.].*%.excalidraw%.md$") then
                local text = read(export .. "/" .. name)
                local from = select(2, text:find("```json\n", 1, true)) + 1
                local how, lines
                for _, el in ipairs(codec.decode(text:sub(from, text:find("\n```", from, true) - 1)).elements) do
                    local data = type(el.customData) == "table" and el.customData or {}
                    if el.id == "page_" .. n then
                        how = { el.type == "image" and "picture" or "outline", data.kobodraw_page and ", placed" or "" }
                    elseif el.type == "text" and tostring(data.kobodraw_made):find("page_" .. n .. "_line_", 1, true) == 1 then
                        -- An Obsidian file gives a text an id of its own: the
                        -- hub's mark says which line it is.
                        lines = true
                    end
                end
                if how then
                    return (lines and how[1] == "outline" and "text" or how[1]) .. how[2]
                end
            end
        end
        return "nothing"
    end
    -- The page shows as itself: its picture, or its lines of text.
    local WHOLE = { ["picture, placed"] = true, ["text, placed"] = true }
    local function whole_on_mac(n)
        local how
        for _ = 1, SOON * 2 do
            how = on_mac(n)
            if WHOLE[how] then break end
            D.wait_real(0.5)
        end
        T.truthy(WHOLE[how], "page " .. n .. " in the Mac's file " .. SOON .. " s after the ink: " .. how)
    end

    -- Two strokes on page n where the canvas shows it: on the page and
    -- beside it.
    local function write_on(n)
        local c = Canvas.current()
        local _, y, _, h = c.column.layout:screen_rect(n, c:column_view())
        local top = math.max(y, D.below_toolbar(c)) + 60
        T.truthy(math.min(y + h, SH) - top > 200, "page " .. n .. " is not on the screen")
        D.contact(D.TOOL_PEN, 1, SW * 0.08, top, SW * 0.28, top + 25, 12)
        D.contact(D.TOOL_PEN, 1, SW * 0.45, top + 60, SW * 0.8, top + 85, 12)
        T.eq(c.note.page.n, n, "the page written on")
    end
    -- One finger moves the canvas by about a screen, to the page above
    -- (dir 1) or below (-1).
    local function pan(dir)
        for _ = 1, 3 do
            D.contact(D.TOOL_FINGER, 0, SW * 0.6, SH * (0.5 - 0.2 * dir), SW * 0.6, SH * (0.5 + 0.2 * dir), 10)
            D.wait(1)
        end
    end

    T.case("the page the canvas opened on is whole on the Mac while the canvas is open", function()
        plugin:onKoboDrawPageNotes()
        D.wait(2)
        write_on(START)
        whole_on_mac(START)
    end)
    T.case("and the page above it, scrolled to and written on after it", function()
        pan(1)
        write_on(START - 1)
        whole_on_mac(START - 1)
    end)
    T.case("and the page below it", function()
        pan(-1)
        pan(-1)
        write_on(START + 1)
        whole_on_mac(START + 1)
        T.truthy(Canvas.current(), "the canvas is still open")
    end)
    -- Two strokes on the page the canvas shows alone or opened on, which it
    -- returns: on the page and beside it.
    local function write_here()
        D.contact(D.TOOL_PEN, 1, SW * 0.08, SH * 0.4, SW * 0.28, SH * 0.42, 12)
        D.contact(D.TOOL_PEN, 1, SW * 0.45, SH * 0.5, SW * 0.8, SH * 0.52, 12)
        return Canvas.current().note.page.n
    end
    local function open_and_write()
        plugin:onKoboDrawPageNotes()
        D.wait(2)
        return write_here()
    end
    T.case("one page at a time: a page, then the one before it with the page key", function()
        Canvas.current():onClose()
        D.wait(8)
        shared.settings:set("page_notes", "page")
        ui:handleEvent(require("ui/event"):new("GotoPage", START + 6))
        D.wait(1)
        T.eq(open_and_write(), START + 6)
        D.key("RPgBack")
        D.wait(1)
        T.eq(write_here(), START + 5)
        whole_on_mac(START + 5)
        whole_on_mac(START + 6)
        T.truthy(Canvas.current(), "the canvas is still open")
        Canvas.current():onClose()
        D.wait(8)
    end)
    -- Closed a moment after the ink: the Mac answered, and the page is
    -- neither saved nor whole.
    local function write_and_close(n)
        ui:handleEvent(require("ui/event"):new("GotoPage", n))
        D.wait(1)
        T.eq(open_and_write(), n)
        for _ = 1, 10 do
            if shared.sync.state == "ready" then break end
            D.wait_real(0.1)
        end
        T.eq(shared.sync.state, "ready")
        Canvas.current():onClose()
    end
    T.case("closed right after the ink: the page follows by itself", function()
        write_and_close(START + 8)
        whole_on_mac(START + 8)
    end)
    T.case("closed right after the ink and the Wi-Fi gone as it would follow: it goes once that is back", function()
        write_and_close(START + 10)
        local Net = require("ui/network/manager")
        local connected = Net.isConnected
        Net.isConnected = function() return false end
        D.wait(8)
        Net.isConnected = connected
        T.falsy(WHOLE[on_mac(START + 10)], "not there yet")
        whole_on_mac(START + 10)
    end)
    T.case("nothing was logged as an error by the plugin", function()
        T.eq(#D.plugin_errors(), 0, table.concat(D.plugin_errors(), "\n"))
    end)
end

D.run("page_whole.lua", START, main)
