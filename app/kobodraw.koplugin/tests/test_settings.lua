local T = require("helper")
local Settings = require("kobodraw.settings")

-- In memory stand-in for the settings file.
local function fake_file()
    local file = { values = {}, flushes = 0 }
    function file:readSetting(key) return self.values[key] end
    function file:saveSetting(key, value) self.values[key] = value end
    function file:flush() self.flushes = self.flushes + 1 end
    return file
end

T.case("a missing setting reads its default, a stored one wins", function()
    local s = Settings.new(fake_file())
    T.eq(s:get("hub_port"), 8788)
    T.eq(s:get("show_toolbar"), false)
    T.eq(s:get("pan_lock"), false)
    T.eq(s:get("landscape"), false)
    T.eq(s:get("cleanup_mode"), "full")
    s:set("hub_port", 9000)
    T.eq(s:get("hub_port"), 9000)
    s:set("live_black", false)
    T.eq(s:get("live_black"), false)
end)

T.case("older drag refresh values read as their replacements", function()
    local file = fake_file()
    local s = Settings.new(file)
    T.eq(s:get("drag_refresh"), "a2_fast")
    file.values.drag_refresh = "a2"
    T.eq(s:get("drag_refresh"), "fast")
    file.values.drag_refresh = "a2_pen"
    T.eq(s:get("drag_refresh"), "a2_fast")
    s:set("drag_refresh", "du")
    T.eq(s:get("drag_refresh"), "du")
end)

T.case("the hub history starts empty", function()
    local s = Settings.new(fake_file())
    T.same(s:hub_history(), {})
    T.eq(s:get("hub_host"), "")
end)

T.case("using a hub puts it first in the history without repeats", function()
    local file = fake_file()
    local s = Settings.new(file)
    s:use_hub("10.0.0.1")
    s:use_hub("10.0.0.2")
    s:use_hub("10.0.0.1")
    T.eq(s:get("hub_host"), "10.0.0.1")
    T.same(s:hub_history(), { "10.0.0.1", "10.0.0.2" })
    T.eq(file.flushes, 3)
end)

T.case("the hub history keeps the newest eight", function()
    local s = Settings.new(fake_file())
    for i = 1, 11 do
        s:use_hub("10.0.0." .. i)
    end
    local history = s:hub_history()
    T.eq(#history, Settings.HUB_HISTORY_SIZE)
    T.eq(history[1], "10.0.0.11")
    T.eq(history[8], "10.0.0.4")
end)

T.case("forgetting old hub addresses keeps only the one in use", function()
    local s = Settings.new(fake_file())
    s:use_hub("10.0.0.1")
    s:use_hub("10.0.0.2")
    s:use_hub("10.0.0.3")
    s:forget_old_hubs()
    T.eq(s:get("hub_host"), "10.0.0.3")
    T.same(s:hub_history(), { "10.0.0.3" })
    s:use_hub("")
    s:forget_old_hubs()
    T.same(s:hub_history(), {})
end)

T.case("an empty hub address clears the address and keeps the history", function()
    local s = Settings.new(fake_file())
    s:use_hub("10.0.0.1")
    s:use_hub("")
    T.eq(s:get("hub_host"), "")
    T.same(s:hub_history(), { "10.0.0.1" })
end)

T.case("paired Macs are saved to the settings file on every change", function()
    local file = fake_file()
    local s = Settings.new(file)
    local macs = s:paired_macs()
    T.truthy(macs:is_empty())
    macs:add({ token = string.rep("a", 64), fingerprint = string.rep("b", 64), hub = "Studio Mac", host = "10.0.0.2" })
    local again = Settings.new(file):paired_macs()
    T.eq(again:count(), 1)
    T.same(again:find(string.rep("b", 64)), {
        token = string.rep("a", 64), fingerprint = string.rep("b", 64), hub = "Studio Mac", host = "10.0.0.2", seen = "10.0.0.2",
    })
    macs:remove(string.rep("b", 64))
    T.truthy(Settings.new(file):paired_macs():is_empty())
end)

T.case("a single pairing from before is moved into the list", function()
    local file = fake_file()
    file.values.hub_host = "10.0.0.7"
    file.values.pairing = { token = string.rep("a", 64), fingerprint = string.rep("B", 64), hub = "Old Mac" }
    local macs = Settings.new(file):paired_macs()
    T.eq(file.values.pairing, nil)
    T.eq(macs:count(), 1)
    local mac = macs:at_host("10.0.0.7")
    T.eq(mac.hub, "Old Mac")
    T.eq(mac.fingerprint, string.rep("b", 64))
    T.eq(#file.values.pairings, 1)
end)

T.case("a broken single pairing from before is dropped", function()
    local file = fake_file()
    file.values.pairing = { token = string.rep("a", 64) }
    local macs = Settings.new(file):paired_macs()
    T.truthy(macs:is_empty())
    T.eq(file.values.pairing, nil)
end)

T.case("email settings start empty and stay private", function()
    local s = Settings.new(fake_file())
    T.eq(s:get("email_server"), "")
    T.eq(s:get("email_port"), 465)
    T.eq(s:get("email_security"), "ssl")
    T.eq(s:get("email_password"), "")
    for k in pairs(Settings.DEFAULTS) do
        if k:find("^email_") then
            T.truthy(Settings.PRIVATE[k], k .. " is not private")
        end
    end
    T.truthy(Settings.PRIVATE.email_password)
    T.truthy(Settings.PRIVATE.hub_host)
end)

T.case("a number setting takes only the numbers its rule allows", function()
    local number = Settings.number
    T.eq(number("hub_port", "8788"), 8788)
    T.eq(number("hub_port", " 9000 "), 9000, "spaces around it")
    T.eq(number("hub_port", 65535), 65535, "a stored number")
    for _, bad in ipairs({ "", "  ", "abc", "0", "-1", "65536", "80.5", "1e999" }) do
        T.eq(number("hub_port", bad), nil, "port " .. bad)
    end
    T.eq(number("email_port", "587"), 587)
    T.eq(number("email_port", "0"), nil)
    T.eq(number("refresh_every", "1"), 1)
    T.eq(number("refresh_every", "0"), nil)
    T.eq(number("refresh_every", "2.5"), nil, "whole")
    T.eq(number("refresh_interval_ms", "0"), 0, "0 = off")
    T.eq(number("cleanup_delay_ms", "-5"), nil)
    T.eq(number("display_pwrdown_delay", "0"), 0)
    T.eq(number("pen_multiplier", "4.25"), 4.25)
    T.eq(number("pen_multiplier", "0"), nil, "above 0")
    T.eq(number("width_multiplier", "-2"), nil)
    T.eq(number("eraser_radius", "0.5"), 0.5)
    T.eq(number("eraser_radius", "0"), nil)
    T.eq(number("eraser_radius", "1e999"), nil, "not endless")
    T.eq(number("hub_host", "12"), nil, "not a number setting")
end)

T.case("every number setting's default is one its rule takes", function()
    for key in pairs(Settings.NUMBERS) do
        T.eq(Settings.number(key, Settings.DEFAULTS[key]), Settings.DEFAULTS[key], key)
    end
end)

T.case("a stored number its rule refuses reads as the default, as if it were not set", function()
    local file = fake_file()
    local s = Settings.new(file)
    -- Saved by a version from before the checks, or edited by hand.
    file.values.hub_port = 0
    T.eq(s:get("hub_port"), Settings.DEFAULTS.hub_port)
    file.values.hub_port = "9000"
    T.eq(s:get("hub_port"), 9000, "a number stored as text reads as the number")
    file.values.email_port = 70000
    T.eq(s:get("email_port"), Settings.DEFAULTS.email_port)
    file.values.refresh_every = 0
    T.eq(s:get("refresh_every"), Settings.DEFAULTS.refresh_every)
    file.values.eraser_radius = "big"
    T.eq(s:get("eraser_radius"), Settings.DEFAULTS.eraser_radius)
    file.values.pen_multiplier = -1
    T.eq(s:get("pen_multiplier"), Settings.DEFAULTS.pen_multiplier)
    file.values.refresh_interval_ms = 0
    T.eq(s:get("refresh_interval_ms"), 0, "a number the rule takes stays")
    -- The stored value is left in the file.
    T.eq(file.values.hub_port, "9000")
    T.eq(file.values.eraser_radius, "big")
end)
