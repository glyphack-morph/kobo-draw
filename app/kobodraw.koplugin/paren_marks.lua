--[[
Recognizes a pen stroke that is a handwritten "(" or ")", the gesture that
highlights the words between the two (Highlights.parentheses). It is careful
on purpose: a stroke wrongly taken for one costs the owner ink, one missed
costs a second try.

A parenthesis is one stroke, clearly taller than wide, that goes one way
from its top to its bottom (or up) and is bowed to one side of the straight
line between its ends: to the left for "(", to the right for ")". The bow
is a clear but limited share of that line's length, all on one side, with
its deepest point near the middle, and as full as an arc: the points lie on
average at about two thirds of its depth. A bar or slash has no bow, an "S"
bows both ways, a "C" as wide as tall bows too far, a hook ("J") is deepest
at one end, an angle bracket is less full than an arc and a square one
fuller. Whether it is as high as a line of the text is asked once the
words beside it are known (line_high).

No KOReader requires.
]]

local Snap = require("kobodraw.snap")

local abs, max, min, sqrt = math.abs, math.max, math.min, math.sqrt

local ParenMarks = {}

-- Points the stroke is resampled to.
ParenMarks.SAMPLES = 33
-- The height of the stroke is at least this many times its width.
ParenMarks.TALL = 1.4
-- Shares of the straight line between the ends: the way back it may go,
-- the length of the stroke, and the depth of the bow.
ParenMarks.BACK = 0.1
ParenMarks.TRAVEL = 1.4
ParenMarks.BOW_MIN = 0.09
ParenMarks.BOW_MAX = 0.4
-- Shares of the depth of the bow: how far the stroke may go to the other
-- side, and its mean depth.
ParenMarks.OTHER_SIDE = 0.25
ParenMarks.FULL_MIN = 0.55
ParenMarks.FULL_MAX = 0.8
-- The deepest point lies at least this share of the stroke from each end.
ParenMarks.MIDDLE = 0.3
-- The height of the stroke in heights of the text line beside it.
ParenMarks.LINE_MIN = 0.7
ParenMarks.LINE_MAX = 2.5

-- The parenthesis an element of a note is: { el, open (true for "("),
-- x, y (the middle of its box), h (its height) }, or nil. A stroke too wide
-- is told by its size alone, without its points.
function ParenMarks.of(el)
    local w, h = tonumber(el.width) or 0, tonumber(el.height) or 0
    if el.type ~= "freedraw" or el.locked == true or (tonumber(el.angle) or 0) ~= 0
            or h <= 0 or h < ParenMarks.TALL * w then
        return nil
    end
    local xs, ys = {}, {}
    local x1, y1 = math.huge, math.huge
    for i, p in ipairs(el.points) do
        xs[i], ys[i] = p[1], p[2]
        x1, y1 = min(x1, p[1]), min(y1, p[2])
    end
    if #xs < 3 then
        return nil
    end
    local count = ParenMarks.SAMPLES
    local rx, ry, total = Snap.resample(xs, ys, #xs, count)
    local dx, dy = rx[count] - rx[1], ry[count] - ry[1]
    local way = dy < 0 and -1 or 1
    dx, dy = dx * way, dy * way
    local chord = sqrt(dx * dx + dy * dy)
    if chord <= 0 or total > ParenMarks.TRAVEL * chord then
        return nil
    end
    -- How far each point lies right of the line between the ends.
    local back, sum, left, right, left_at, right_at = 0, 0, 0, 0, 1, 1
    for k = 2, count do
        back = back + max(0, (ry[k - 1] - ry[k]) * way)
        local d = ((rx[k] - rx[1]) * dy - (ry[k] - ry[1]) * dx) / chord
        sum = sum + d
        if d > right then
            right, right_at = d, k
        elseif -d > left then
            left, left_at = -d, k
        end
    end
    local open = left > right
    local bow, other, at = right, left, right_at
    if open then
        bow, other, at = left, right, left_at
    end
    local full = abs(sum) / count / bow
    local place = (at - 1) / (count - 1)
    if back > ParenMarks.BACK * chord or bow < ParenMarks.BOW_MIN * chord or bow > ParenMarks.BOW_MAX * chord
            or other > ParenMarks.OTHER_SIDE * bow or full < ParenMarks.FULL_MIN or full > ParenMarks.FULL_MAX
            or place < ParenMarks.MIDDLE or place > 1 - ParenMarks.MIDDLE then
        return nil
    end
    return { el = el, open = open, x = el.x + x1 + w / 2, y = el.y + y1 + h / 2, h = h }
end

-- True when a mark is about as high as a text line of height `line_h`.
function ParenMarks.line_high(mark, line_h)
    return mark.h >= ParenMarks.LINE_MIN * line_h and mark.h <= ParenMarks.LINE_MAX * line_h
end

return ParenMarks
