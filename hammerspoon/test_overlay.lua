-- Loads KoboDraw.spoon from the folder of this file, starts the overlay
-- without the hub or the hotkey, and prints its status a few times.
-- Run from the Hammerspoon console:
--   dofile("/path/to/hammerspoon/test_overlay.lua")
-- Optional overrides before running: KOBODRAW_TEST_OPTS = { url = "ws://127.0.0.1:8787/ws" }
-- Stop it afterwards with: kobodrawTest.stop()

local here = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local kobodraw = dofile(here .. "KoboDraw.spoon/init.lua")._debug.api

local opts = rawget(_G, "KOBODRAW_TEST_OPTS") or {}
opts.onStatus = function(status) print("kobodraw test: connection " .. status) end
kobodraw.start(opts)
kobodraw.setVisible(true)

local checks = 0
local timer
timer = hs.timer.doEvery(2, function()
    checks = checks + 1
    print("kobodraw test: " .. hs.inspect(kobodraw.status(), { newline = " ", indent = "" }))
    if checks >= 5 then timer:stop() end
end)

print("kobodraw test: started. Stop with kobodrawTest.stop()")
_G.kobodrawTest = kobodraw
return kobodraw
