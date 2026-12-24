--[[
Smoke test of the Draw menu's shape: the first level fits the upright screen, the
settings sit in groups of at most 10 entries, every entry of the flat
settings list of before is reachable exactly once and still changes its
setting, and a group that fails to build says so without taking the rest
of the menu with it. The real main.lua over the stand-ins of
tests/smoke_env.lua. Run on its own:

  luajit tests/smoke_menu.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_menu.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Settings = require("kobodraw.settings")

local book_file = Env.data_dir .. "/A Book.pdf"
io.open(book_file, "wb"):close()
local reader = Env.new_reader{ file = book_file, page = 3 }
Env.ReaderUI.instance = reader
local with_book = KoboDraw:new{ ui = reader }
local plugin = KoboDraw:new{}
local settings = plugin.shared.settings

-- The texts of a menu's entries, one string.
local function texts(items)
    local out = {}
    for i, item in ipairs(items) do
        out[i] = Env.item_text(item)
    end
    return table.concat(out, " | ")
end

-- A list of texts the way texts() gives them.
local function list(t)
    return table.concat(t, " | ")
end

-- Every entry of the flat settings list the Draw menu had before the
-- groups (main.lua at ffbe7ab, KoboDraw:settings_menu and the tests after
-- it), with the setting it changes and how: a switch, a list of choices,
-- a value typed (with one the setting takes) or the hub address line.
-- Entries without a key only have to be there.
local FLAT = {
    { "Hub address", "hub_host", "hub" },
    { "Hub port", "hub_port", "input", 9001 },
    { "Pair with Mac" },
    { "Forget this Mac" },
    { "Test connection" },
    { "Live ink refresh", "refresh_mode", "choice" },
    { "Refresh every N samples", "refresh_every", "input", 7 },
    { "Refresh interval", "refresh_interval_ms", "input", 33 },
    { "Clean refresh delay", "cleanup_delay_ms", "input", 250 },
    { "Clean refresh of black ink", "cleanup_mode", "choice" },
    { "Pen width multiplier", "pen_multiplier", "input", 3.5 },
    { "Shape width multiplier", "width_multiplier", "input", 2.5 },
    { "Eraser radius", "eraser_radius", "input", 20 },
    { "Default color", "color", "choice" },
    { "Default width", "width", "choice" },
    { "Text size", "text_size", "choice" },
    { "Page pattern of new notes", "paper", "choice" },
    { "Notes beside a page", "page_notes", "choice" },
    { "Pen key that pans", "pan_button", "choice" },
    { "Draw buttons on pictures in books", "picture_hold", "toggle" },
    { "Snap shapes when the pen rests", "snap_shapes", "toggle" },
    { "Pen reports no pressure", "pen_no_pressure", "toggle" },
    { "Live ink in pure black", "live_black", "toggle" },
    { "Dither live refresh", "live_dither", "toggle" },
    { "Refresh after pan or zoom", "gesture_end_refresh", "choice" },
    { "Refresh while dragging the page", "drag_refresh", "choice" },
    { "Show pen diagnostics", "pen_diagnostics", "toggle" },
    { "Debug logging", "debug_log", "toggle" },
    { "Display power down delay", "display_pwrdown_delay", "input", 1200 },
    { "Boost CPU while drawing", "cpu_boost", "toggle" },
    { "Safe painting", "safe_painting", "toggle" },
    { "Screen updates through KOReader", "koreader_updates", "toggle" },
    { "Open notes with the toolbar shown", "show_toolbar", "toggle" },
    { "Bars on the right", "bars_right", "toggle" },
    { "Send notes before sleep", "send_before_sleep", "toggle" },
    { "Send pen hover to the Mac", "hover_cursor", "toggle" },
    { "Export folder", "export_dir", "input", "/mnt/onboard/exports" },
    { "Email" },
    -- Below the settings in the flat list, now in a group too.
    { "Speed test" },
    { "Picture speed test" },
}

T.case("every entry of the flat settings list is in one group, once, and changes its own setting", function()
    local keys = {}
    for _, e in ipairs(FLAT) do
        local label, key, kind, value = e[1], e[2], e[3], e[4]
        -- Fails when the label is missing or found twice.
        local item = Env.settings_item(plugin, label)
        if key then
            T.truthy(Settings.DEFAULTS[key] ~= nil, label .. ": " .. key .. " is a setting")
            T.falsy(keys[key], key .. " has two entries")
            keys[key] = true
            local before = settings:get(key)
            if kind == "toggle" then
                Env.toggle_setting(plugin, label)
                T.eq(settings:get(key), not before, label)
                Env.toggle_setting(plugin, label)
                T.eq(settings:get(key), before, label .. ", back")
            elseif kind == "choice" then
                local picked
                for _, c in ipairs(item.sub_item_table) do
                    if not picked and not c.checked_func() then
                        picked = c
                        c.callback()
                    end
                end
                T.truthy(picked and picked.checked_func(), label .. ": a choice was picked")
                T.truthy(settings:get(key) ~= before, label .. " changed")
                settings:set(key, before)
            elseif kind == "input" then
                Env.type_setting(plugin, label, value)
                T.eq(settings:get(key), value, label)
                settings:set(key, before)
            else
                settings:set(key, "10.1.2.3")
                T.eq(Env.item_text(item), "Hub address: 10.1.2.3", label)
                settings:set(key, before)
            end
        end
    end
    T.truthy(Env.settings_item(plugin, "Email").sub_item_table_func, "Email opens the email settings")
    Env.check_errors()
end)

T.case("Settings and each of its groups fit one page of 10", function()
    local groups = plugin:settings_menu()
    T.eq(texts(groups), list({ "Pen and tools", "Notes and books", "Screen", "Mac", "Email", "Problems and tests" }))
    for _, group in ipairs(groups) do
        local n = #group.sub_item_table_func()
        T.truthy(n >= 1 and n <= 10, group.text .. " has " .. n .. " entries")
    end
end)

T.case("the first level of the Draw menu: in a book, grouped in the requested order", function()
    local items = with_book:draw_menu()
    T.eq(texts(items), list({
        "Draw on this page", "New note", "Open last note", "Notes in this book",
        "Notes", "Sync notes now", "Pen writes on the page", "Settings", "Help", "Update",
    }))
    T.truthy(items.max_per_page >= #items, "one page where the screen has room")
    T.truthy(items[3].separator and items[5].separator and items[6].separator, "lines under the book entries and the notes")
    local without = plugin:draw_menu()
    T.eq(texts(without), list({ "New note", "Open last note", "Notes", "Sync notes now", "Settings", "Help", "Update" }))
end)

T.case("Notes in this book with nothing in the book: the sheet, a hint, the picture of the page", function()
    local items = with_book:book_entry("notes").sub_item_table_func()
    T.eq(texts(items), list({
        "Free sheet",
        "Nothing here yet. Write beside a page, or select text and tap Draw note.",
        "Picture of this page",
    }))
    T.eq(items[2].enabled, false, "the hint is not a button")
    T.truthy(items[2].separator, "a line above Picture of this page")
end)

T.case("a group that fails to build says so, and the rest of the menu works", function()
    plugin.hub_address_item = function() error("no address today") end
    local groups = plugin:settings_menu()
    local mac
    for _, group in ipairs(groups) do
        local items = group.sub_item_table_func()
        if group.text == "Mac" then
            mac = items
        else
            T.truthy(#items > 1, group.text .. " still builds")
        end
    end
    plugin.hub_address_item = nil
    T.eq(texts(mac), list({ "Settings failed to load (tap for details)" }))
    T.truthy(mac[1].keep_menu_open)
    Env.tick()
    local said = Env.top()
    T.truthy(said and tostring(said.text):find("Draw settings could not be built:\n", 1, true), "said at once")
    T.truthy(tostring(said.text):find("no address today", 1, true), "with the reason")
    Env.dismiss(said.kind)
    mac[1].callback()
    Env.tick()
    T.truthy(tostring(Env.top().text):find("no address today", 1, true), "a tap says it again")
    Env.dismiss(Env.top().kind)
    T.eq(#Env.errors, 1, "logged once")
    T.truthy(Env.errors[1]:find("building the settings menu failed", 1, true), Env.errors[1])
    Env.errors = {}
    local after = plugin:draw_menu()
    T.eq(after[#after - 1].text, "Help")
    T.eq(after[#after].text, "Update")
    T.eq(#Env.settings_item(plugin, "Hub address").sub_item_table_func(), 2, "built again on the next open")
end)

T.case("the whole Settings menu fails: one entry says so, Help and Update stay", function()
    plugin.settings_menu = function() error("broken") end
    local items = plugin:draw_menu()
    local settings_entry = items[#items - 2]
    T.eq(settings_entry.text, "Settings")
    T.eq(texts(settings_entry.sub_item_table_func()), list({ "Settings failed to load (tap for details)" }))
    plugin.settings_menu = nil
    Env.tick()
    Env.dismiss(Env.top().kind)
    T.eq(#Env.errors, 1, "logged once")
    Env.errors = {}
    T.eq(items[#items - 1].text, "Help")
    T.eq(items[#items].text, "Update")
end)

os.exit(T.report() and 0 or 1)
