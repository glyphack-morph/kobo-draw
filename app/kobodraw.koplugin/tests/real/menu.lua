--[[
The Draw menu in the real KOReader reader: run inside a real KOReader
build started headless on a book (tests/real/run.sh installs the plugin
and a user patch that loads this file). Opens the real top menu, the tools
tab, Draw, Notes in this book and Settings in the real TouchMenu, upright
and sideways, notes how many entries each page shows and takes
screenshots. run.sh runs it on Alice.pdf and on the EPUB; on the EPUB it
also puts two pages side by side and takes Draw on this page from the
real menu, which shows the window that offers the free sheet or a
picture of the page.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local T = D.T
local Screen = Device.screen
local note, shot, wait = D.note, D.shot, D.wait
-- pdf or epub, for the screenshot names.
local kind = os.getenv("KOBODRAW_MENU") or "pdf"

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

local function texts(menu)
    local out = {}
    for i, item in ipairs(menu.item_table) do
        out[i] = item.text or (item.text_func and item.text_func())
    end
    return out
end

-- Draw, Notes in this book, then Settings, in the menu shown; screenshots
-- named after the book's kind and `how`. Returns the pages Draw takes,
-- how many entries the screen fits and the texts of Draw and of Notes in
-- this book.
local function walk(ui, how)
    local menu, draw = open_tools(ui)
    menu:onMenuSelect(draw)
    wait(0.5)
    note(how, "Draw:", #menu.item_table, "entries,", menu.perpage, "per page,", menu.page_num, "page(s);",
        "the screen fits", menu.max_per_page)
    shot("menu-draw-" .. kind .. "-" .. how)
    local draw_pages, draw_fit, draw_texts = menu.page_num, menu.max_per_page, texts(menu)
    menu:onMenuSelect(entry(menu, "Notes in this book"))
    wait(0.5)
    local book_texts = texts(menu)
    note(how, "Notes in this book:", table.concat(book_texts, " | "))
    shot("menu-book-" .. kind .. "-" .. how)
    menu:backToUpperMenu()
    wait(0.3)
    menu:onMenuSelect(entry(menu, "Settings"))
    wait(0.5)
    note(how, "Settings:", #menu.item_table, "entries,", menu.perpage, "per page,", menu.page_num, "page(s)")
    shot("menu-settings-" .. kind .. "-" .. how)
    menu:onMenuSelect(menu.item_table[1])
    wait(0.5)
    note(how, menu.item_table[1] and "first group:", #menu.item_table, "entries,", menu.page_num, "page(s)")
    shot("menu-group-" .. kind .. "-" .. how)
    ui.menu:onCloseReaderMenu()
    wait(0.5)
    return draw_pages, draw_fit, draw_texts, book_texts
end

local GENERAL = { "New note", "Open last note", "Notes in this book", "Notes", "Sync notes now", "Pen writes on the page", "Pen highlights on the page", "Settings", "Help", "Update" }

local function main(ui)
    local plugin = ui and ui.kobodraw
    T.case("the plugin loads in the real reader", function()
        T.truthy(plugin, "ui.kobodraw is missing")
    end)
    if not plugin then return end

    T.case("upright: the whole Draw menu with a book open on one page", function()
        local pages, __, draw, book = walk(ui, "upright")
        T.eq(pages, 1)
        local want = { "Draw on this page" }
        for _, t in ipairs(GENERAL) do want[#want + 1] = t end
        T.same(draw, want)
        T.eq(book[1], "Free sheet")
        T.eq(book[#book], "Picture of this page")
    end)

    T.case("sideways: the Draw menu, as many entries as fit", function()
        ui:handleEvent(Event:new("SetRotationMode", Screen.DEVICE_ROTATED_CLOCKWISE))
        wait(1)
        local pages, fit, draw = walk(ui, "sideways")
        note("sideways screen", Screen:getWidth(), "x", Screen:getHeight())
        T.eq(pages, fit >= #draw and 1 or 2)
        ui:handleEvent(Event:new("SetRotationMode", Screen.DEVICE_ROTATED_UPRIGHT))
        wait(1)
    end)

    if kind == "epub" then
        T.case("epub with two pages side by side: Draw on this page from the real menu shows the window, Cancel closes it", function()
            local Messages = require("kobodraw.messages")
            ui:handleEvent(Event:new("SetVisiblePages", 2))
            wait(2)
            D.clear_popups(ui)
            local menu, draw = open_tools(ui)
            menu:onMenuSelect(draw)
            wait(0.5)
            menu:onMenuSelect(entry(menu, "Draw on this page"))
            wait(1)
            local stack = UIManager._window_stack
            local dialog = stack[#stack].widget
            T.eq(dialog.title, Messages.page_notes_mode(), "the window says why")
            shot("menu-two-pages-dialog-epub")
            local cancel
            for _, row in ipairs(dialog.buttons or {}) do
                for _, b in ipairs(row) do
                    note("button:", b.text)
                    if b.text == "Cancel" then cancel = b end
                end
            end
            T.truthy(cancel, "a Cancel button")
            if cancel then cancel.callback() end
            wait(0.5)
            T.truthy(stack[#stack].widget ~= dialog, "Cancel closed it")
            ui:handleEvent(Event:new("SetVisiblePages", 1))
            wait(2)
        end)
    end

    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)
end

D.run("menu.lua", 2, main)
