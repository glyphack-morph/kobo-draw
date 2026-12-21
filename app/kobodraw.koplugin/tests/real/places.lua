--[[
The Places list in the real KOReader reader: run inside a real KOReader
build started headless on a book (tests/real/run.sh installs the plugin
and a user patch that loads this file). Opens a new note, then the Places
list from the side bar, and checks in the real UIManager that the list is
the top widget, above the canvas (both are modal), and that closing it
leaves the canvas on top.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local UIManager = require("ui/uimanager")

local T = D.T
local wait = D.wait

local function top()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget
end

local function main(ui)
    local plugin = ui and ui.kobodraw
    T.case("the plugin loads in the real reader", function()
        T.truthy(plugin, "ui.kobodraw is missing")
    end)
    if not plugin then return end
    local Canvas = require("kobodraw.canvas_widget")

    T.case("the Places list opens above the canvas and closing it shows the canvas again", function()
        plugin:new_note()
        wait(1)
        local c = Canvas.current()
        T.truthy(c, "no canvas opened")
        if not c then return end
        T.truthy(top() == c, "the canvas is the top widget")
        if not c.state.side_open then c:on_button("side") end
        wait(0.3)
        c:on_button("places")
        wait(0.5)
        local list = top()
        T.truthy(list ~= c, "the canvas is still on top")
        T.eq(list and list.title, "Places")
        T.eq(list and list.modal, true, "the list is modal")
        D.shot("places-list")
        UIManager:close(list)
        wait(0.5)
        T.truthy(top() == c, "the canvas is on top again")
        c:onClose()
        wait(1)
    end)

    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)
end

D.run("places.lua", 2, main)
