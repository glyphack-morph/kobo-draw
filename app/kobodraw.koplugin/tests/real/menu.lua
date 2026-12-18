--[[
The Draw menu in the real KOReader reader: run inside a real KOReader
build started headless on a book (tests/real/run.sh installs the plugin
and a user patch that loads this file). Opens the real top menu, the tools
tab, Draw and Settings in the real TouchMenu, upright and sideways, notes
how many entries each page shows and takes screenshots.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local T = D.T
local Screen = Device.screen
local note, shot, wait = D.note, D.shot, D.wait

-- Opens the top menu on the tools tab and returns the TouchMenu and the
-- Draw entry.
local function open_tools(ui)
    ui.menu:onShowMenu()
    wait(0.5)
    local menu = ui.menu.menu_container[1]
    for i, tab in ipairs(menu.tab_item_table) do
        for _, item in ipairs(tab) do
            if item.text == "Draw" then
                menu:switchMenuTab(i)
                wait(0.3)
                return menu, item
            end
        end
    end
    error("no Draw entry in the real main menu")
end

local function entry(menu, text)
    for _, item in ipairs(menu.item_table) do
        if item.text == text then return item end
    end
    error("no " .. text .. " in the menu shown")
end

-- Draw, then Settings, in the menu shown; screenshots named after `how`.
local function walk(ui, how)
    local menu, draw = open_tools(ui)
    menu:onMenuSelect(draw)
    wait(0.5)
    note(how, "Draw:", #menu.item_table, "entries,", menu.perpage, "per page,", menu.page_num, "page(s);",
        "the screen fits", menu.max_per_page)
    shot("menu-draw-" .. how)
    local draw_pages, draw_fit = menu.page_num, menu.max_per_page
    menu:onMenuSelect(entry(menu, "Settings"))
    wait(0.5)
    note(how, "Settings:", #menu.item_table, "entries,", menu.perpage, "per page,", menu.page_num, "page(s)")
    shot("menu-settings-" .. how)
    menu:onMenuSelect(menu.item_table[1])
    wait(0.5)
    note(how, menu.item_table[1] and "first group:", #menu.item_table, "entries,", menu.page_num, "page(s)")
    shot("menu-group-" .. how)
    ui.menu:onCloseReaderMenu()
    wait(0.5)
    return draw_pages, draw_fit
end

local function main(ui)
    local plugin = ui and ui.kobodraw
    T.case("the plugin loads in the real reader", function()
        T.truthy(plugin, "ui.kobodraw is missing")
    end)
    if not plugin then return end

    T.case("upright: the whole Draw menu with a book open on one page", function()
        local pages = walk(ui, "upright")
        T.eq(pages, 1)
    end)

    T.case("sideways: the Draw menu, as many entries as fit", function()
        ui:handleEvent(Event:new("SetRotationMode", Screen.DEVICE_ROTATED_CLOCKWISE))
        wait(1)
        local pages, fit = walk(ui, "sideways")
        note("sideways screen", Screen:getWidth(), "x", Screen:getHeight())
        T.eq(pages, fit >= 12 and 1 or 2)
        ui:handleEvent(Event:new("SetRotationMode", Screen.DEVICE_ROTATED_UPRIGHT))
        wait(1)
    end)

    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)
end

D.run("menu.lua", 2, main)
