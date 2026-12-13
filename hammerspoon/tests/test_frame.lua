-- Tests for the pure parts of KoboDraw.spoon/frame.lua that need no
-- Hammerspoon: where a tablet click or scroll may act on the Mac, and the
-- size of the screen picture.
-- Run from the project folder: luajit hammerspoon/tests/test_frame.lua

local here = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local Frame = assert(loadfile(here .. "../KoboDraw.spoon/frame.lua"))()

local passed, failed = 0, 0

local function case(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("  ok   " .. name)
    else
        failed = failed + 1
        print("  FAIL " .. name .. "\n       " .. tostring(err))
    end
end

local function check(cond, text)
    if not cond then error(text or "check failed", 2) end
end

-- A screen of 1600 by 1000 points at the given id.
local function fakeScreen(w, h)
    return {
        id = function() return 1 end,
        fullFrame = function() return { x = 0, y = 0, w = w or 1600, h = h or 1000 } end,
    }
end

-- A frame of 632 by 840 points at 100, 50 on that screen, upright tablet.
local function uprightFrame()
    local frame = Frame.new(fakeScreen())
    frame.rect = { x = 100, y = 50, w = 632, h = 840 }
    return frame
end

local HOME = { x = 0, y = 0, scale = 1 }

-- The mouse point for a scene point with the frame's own mapping.
local function point(frame, view, x, y, canvas)
    local m = canvas and { scale = 1, ox = 0, oy = 0 } or frame:mapping(view)
    return Frame.mousePoint(m, view, frame:reach(view, canvas), x, y)
end

case("a point inside the frame maps onto it", function()
    local p = point(uprightFrame(), HOME, 632, 840)
    check(p and p.x == 100 + 316 and p.y == 50 + 420, "got " .. tostring(p and (p.x .. "," .. p.y)))
    local corner = point(uprightFrame(), HOME, 0, 0)
    check(corner and corner.x == 100 and corner.y == 50, "top left corner")
end)

case("points outside the frame are dropped, not moved to the edge", function()
    local frame = uprightFrame()
    check(point(frame, HOME, -1, 10) == nil, "left of the frame")
    check(point(frame, HOME, 10, -1) == nil, "above the frame")
    check(point(frame, HOME, 1264, 10) == nil, "right edge")
    check(point(frame, HOME, 10, 1680) == nil, "bottom edge")
    check(point(frame, HOME, 100000, -100000) == nil, "far away")
end)

case("the tablet view's pan and zoom move what is reachable", function()
    local frame = uprightFrame()
    local zoomed = { x = 500, y = 500, scale = 2 }
    check(point(frame, zoomed, 500, 500) ~= nil, "view origin")
    check(point(frame, zoomed, 499, 600) == nil, "left of the view")
    check(point(frame, zoomed, 500 + 631, 600) ~= nil, "inside the zoomed view")
    check(point(frame, zoomed, 500 + 632, 600) == nil, "right of the zoomed view")
end)

case("numbers that are not finite never pass", function()
    local frame = uprightFrame()
    check(point(frame, HOME, 0 / 0, 10) == nil, "nan")
    check(point(frame, HOME, math.huge, 10) == nil, "inf")
    check(point(frame, HOME, -math.huge, 10) == nil, "-inf")
end)

case("on its side the part of the tablet below the screen is dropped", function()
    local frame = uprightFrame()
    frame:setTablet(1680, 1264)
    -- The screen is 1600 by 1000, so the target is 1600 wide and the
    -- tablet's 1264 rows map onto 1203.8 points, past the bottom.
    check(point(frame, HOME, 10, 10) ~= nil, "top left")
    local scale = 1600 / 1680
    check(point(frame, HOME, 10, 999 / scale) ~= nil, "just above the bottom of the screen")
    check(point(frame, HOME, 10, 1001 / scale) == nil, "below the screen")
end)

case("the canvas mapping reaches the tablet view's area on the screen", function()
    local frame = uprightFrame()
    check(point(frame, HOME, 1263, 999, true) ~= nil, "inside the view and the screen")
    check(point(frame, HOME, 1264, 10, true) == nil, "right of the view")
    check(point(frame, HOME, 10, 1000, true) == nil, "below the screen")
    check(point(frame, HOME, -1, 10, true) == nil, "left of the screen")
end)

case("the screen picture is the whole screen at the sideways tablet's size, either way", function()
    local frame = uprightFrame()
    local size = frame:captureSize()
    check(size.w == 1680 and size.h == 1050, "upright got " .. size.w .. "x" .. size.h)
    frame:setTablet(1680, 1264)
    size = frame:captureSize()
    check(size.w == 1680 and size.h == 1050, "sideways got " .. size.w .. "x" .. size.h)
    -- A screen taller than the tablet on its side fills its height.
    local square = Frame.new(fakeScreen(1000, 1000))
    size = square:captureSize()
    check(size.w == 1264 and size.h == 1264, "square screen got " .. size.w .. "x" .. size.h)
end)

print(string.format("\n%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
