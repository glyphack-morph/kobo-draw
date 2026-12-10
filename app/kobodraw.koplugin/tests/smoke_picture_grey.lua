--[[
The picture cases of tests/smoke_picture_look.lua on the 8 bit grey screen
(BB8) of a black and white Kobo: stretched pictures in the fast frames of
a pinch and of a pan at a new zoom, the outlines, the fallback and the
refreshes without colour waveforms. Run on its own:

  luajit tests/smoke_picture_grey.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
assert(loadfile(tests_dir .. "/smoke_picture_look.lua"))("BB8")
