local T = require("helper")
local Help = require("kobodraw.help")

local tests_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]+$")

-- Labels of the entries in the settings menu, read from the source of
-- main.lua, which cannot be loaded outside KOReader. Units and hints in
-- brackets are dropped.
local function menu_labels()
    local f = assert(io.open(tests_dir .. "/../main.lua", "rb"))
    local src = f:read("*a")
    f:close()
    local body = assert(src:match("\nfunction KoboDraw:settings_menu%(%)\n(.-)\nend\n"), "settings_menu not found")
    local labels = {}
    for label in body:gmatch('self:%a+_item%(_%("(.-)"%)') do
        labels[#labels + 1] = label:gsub("%s*%(.*%)$", "")
    end
    for label in body:gmatch('text = _%("(.-)"%)') do
        labels[#labels + 1] = label
    end
    for __, name in ipairs({ "hub_address_item", "hub_port_item" }) do
        local item = assert(src:match("\nfunction KoboDraw:" .. name .. "%(%)\n(.-)\nend\n"), name .. " not found")
        labels[#labels + 1] = assert(item:match('_%("(Hub %a+)"%)'), name .. " has no label")
    end
    return labels
end

T.case("every settings menu entry has a help heading", function()
    local headings = {}
    for __, section in ipairs(Help.SECTIONS) do
        headings[#headings + 1] = section[1]
    end
    local all = ", " .. table.concat(headings, ", ") .. ","
    local labels = menu_labels()
    T.truthy(#labels >= 24, "found only " .. #labels .. " menu labels")
    for __, label in ipairs(labels) do
        T.truthy(all:find(", " .. label .. ",", 1, true), "no help heading for the setting: " .. label)
    end
end)

T.case("every help section has a heading and a text", function()
    for __, section in ipairs(Help.SECTIONS) do
        T.truthy(type(section[1]) == "string" and section[1] ~= "")
        T.truthy(type(section[2]) == "string" and #section[2] > 40, "short help for " .. section[1])
    end
end)

T.case("the help text puts each heading in capitals above its text", function()
    local text = Help.text()
    T.truthy(text:find("GETTING AROUND\n", 1, true))
    T.truthy(text:find("\n\nEXPORT FOLDER\n", 1, true))
end)
