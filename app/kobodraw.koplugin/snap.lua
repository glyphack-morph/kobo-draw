--[[
Shape recognition for a pen stroke that ends with the pen resting still:
a nearly straight stroke becomes a line between its ends, and a closed
stroke becomes the rectangle, ellipse or diamond that fits its points best,
but only when the fit is good. Anything else is left as it was drawn.

The stroke is first resampled to evenly spaced points, so a pen that slowed
down in a corner does not weigh that corner more than the sides. Shapes are
upright, like the ones the shape tools draw: each fits the box around the
points.

A closed shape is judged by how far its points lie from the outline along
the ray from the middle of the box: for a point at distance d from the
middle whose "shape radius" s is 1 on the outline, that is d * |1 - 1/s|,
where s is max(|u|, |v|) for a rectangle, sqrt(u^2 + v^2) for an ellipse
and |u| + |v| for a diamond (u and v are the offsets from the middle
divided by the half sides).

No KOReader requires.
]]

local abs, atan2, max, min, pi, sqrt = math.abs, math.atan2, math.max, math.min, math.pi, math.sqrt

local Snap = {}

-- Points the stroke is resampled to.
Snap.SAMPLES = 64
-- A line: no point lies further from the straight line between the ends
-- than this share of its length, and the stroke is at most this much
-- longer than that straight line.
Snap.LINE_DEVIATION = 0.07
Snap.LINE_TRAVEL = 1.2
-- A closed stroke: its ends lie at most this share of its length apart,
-- it turns at least this far around the middle of its box (radians), and
-- its box's short side is at least this share of the long side.
Snap.CLOSE_GAP = 0.2
Snap.MIN_TURN = 1.6 * pi
Snap.MIN_ASPECT = 0.12
-- A fit is good when the points lie on average at most FIT_MEAN of the
-- mean half side from the outline, and at most FAR_SHARE of them further
-- than FIT_FAR of it.
Snap.FIT_MEAN = 0.075
Snap.FIT_FAR = 0.2
Snap.FAR_SHARE = 0.1
-- The kinds a closed stroke can become, in the order a tie is settled.
Snap.KINDS = { "rectangle", "ellipse", "diamond" }

-- The first n points of xs and ys resampled to `count` points evenly
-- spaced along the stroke, as two new lists, and the stroke's length.
function Snap.resample(xs, ys, n, count)
    local total = 0
    for i = 2, n do
        local dx, dy = xs[i] - xs[i - 1], ys[i] - ys[i - 1]
        total = total + sqrt(dx * dx + dy * dy)
    end
    local rx, ry = { xs[1] }, { ys[1] }
    if total <= 0 or n < 2 then
        for k = 2, count do
            rx[k], ry[k] = xs[1], ys[1]
        end
        return rx, ry, 0
    end
    local step = total / (count - 1)
    local i, seg_start = 2, 0
    local seg_len
    do
        local dx, dy = xs[2] - xs[1], ys[2] - ys[1]
        seg_len = sqrt(dx * dx + dy * dy)
    end
    for k = 2, count - 1 do
        local target = step * (k - 1)
        while seg_start + seg_len < target and i < n do
            seg_start = seg_start + seg_len
            i = i + 1
            local dx, dy = xs[i] - xs[i - 1], ys[i] - ys[i - 1]
            seg_len = sqrt(dx * dx + dy * dy)
        end
        local t = seg_len > 0 and (target - seg_start) / seg_len or 0
        t = max(0, min(1, t))
        rx[k] = xs[i - 1] + (xs[i] - xs[i - 1]) * t
        ry[k] = ys[i - 1] + (ys[i] - ys[i - 1]) * t
    end
    rx[count], ry[count] = xs[n], ys[n]
    return rx, ry, total
end

-- The line between the ends of the resampled stroke when it is nearly
-- straight and at least `min_size` long, as { kind = "line", x1, y1, x2,
-- y2 }; otherwise nil.
local function as_line(rx, ry, count, total, min_size)
    local x1, y1, x2, y2 = rx[1], ry[1], rx[count], ry[count]
    local dx, dy = x2 - x1, y2 - y1
    local chord = sqrt(dx * dx + dy * dy)
    if chord < min_size or total > Snap.LINE_TRAVEL * chord then
        return nil
    end
    local limit = Snap.LINE_DEVIATION * chord
    for k = 2, count - 1 do
        -- Distance from the line through the ends.
        local d = abs((rx[k] - x1) * dy - (ry[k] - y1) * dx) / chord
        if d > limit then
            return nil
        end
    end
    return { kind = "line", x1 = x1, y1 = y1, x2 = x2, y2 = y2 }
end

-- How far a closed stroke turns around a point, in radians, signed.
local function turning(rx, ry, count, cx, cy)
    local sum = 0
    local prev = atan2(ry[1] - cy, rx[1] - cx)
    for k = 2, count do
        local a = atan2(ry[k] - cy, rx[k] - cx)
        local d = a - prev
        if d > pi then
            d = d - 2 * pi
        elseif d < -pi then
            d = d + 2 * pi
        end
        sum = sum + d
        prev = a
    end
    return sum
end

-- The "shape radius" of an offset (u, v) in half sides: 1 on the outline.
local RADIUS = {
    rectangle = function(u, v) return max(u, v) end,
    ellipse = function(u, v) return sqrt(u * u + v * v) end,
    diamond = function(u, v) return u + v end,
}

-- How well the points fit an upright shape of a kind in the box with
-- middle (cx, cy) and half sides a and b: the mean distance from the
-- outline and the share of points further than FIT_FAR, both measured in
-- mean half sides.
function Snap.fit(kind, rx, ry, count, cx, cy, a, b)
    local radius = RADIUS[kind]
    local r = (a + b) / 2
    local sum, far = 0, 0
    for k = 1, count do
        local dx, dy = rx[k] - cx, ry[k] - cy
        local d = sqrt(dx * dx + dy * dy)
        local s = radius(abs(dx) / a, abs(dy) / b)
        local off
        if s < 1e-6 then
            off = r
        else
            off = min(d * abs(1 - 1 / s), 2 * r)
        end
        sum = sum + off
        if off > Snap.FIT_FAR * r then
            far = far + 1
        end
    end
    return sum / count / r, far / count
end

-- The upright rectangle, ellipse or diamond a closed stroke stands for,
-- as { kind, x1, y1, x2, y2 (its box), error }, or nil.
local function as_closed(rx, ry, count, total, min_size)
    local gx, gy = rx[count] - rx[1], ry[count] - ry[1]
    if sqrt(gx * gx + gy * gy) > Snap.CLOSE_GAP * total then
        return nil
    end
    local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
    for k = 1, count do
        x1, x2 = min(x1, rx[k]), max(x2, rx[k])
        y1, y2 = min(y1, ry[k]), max(y2, ry[k])
    end
    local w, h = x2 - x1, y2 - y1
    if max(w, h) < min_size or min(w, h) < Snap.MIN_ASPECT * max(w, h) then
        return nil
    end
    local cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
    if abs(turning(rx, ry, count, cx, cy)) < Snap.MIN_TURN then
        return nil
    end
    local best, best_err
    for __, kind in ipairs(Snap.KINDS) do
        local err, far = Snap.fit(kind, rx, ry, count, cx, cy, w / 2, h / 2)
        if err <= Snap.FIT_MEAN and far <= Snap.FAR_SHARE and (not best_err or err < best_err) then
            best, best_err = kind, err
        end
    end
    if not best then
        return nil
    end
    return { kind = best, x1 = x1, y1 = y1, x2 = x2, y2 = y2, error = best_err }
end

-- The points of a stroke without the jitter of a pen resting at either
-- end: samples within `rest` of the first or the last point are dropped,
-- the end points themselves stay. Returns new lists and their count.
function Snap.trim(xs, ys, n, rest)
    local r2 = rest * rest
    local first, last = 2, n - 1
    while first <= last do
        local dx, dy = xs[first] - xs[1], ys[first] - ys[1]
        if dx * dx + dy * dy > r2 then
            break
        end
        first = first + 1
    end
    while last >= first do
        local dx, dy = xs[last] - xs[n], ys[last] - ys[n]
        if dx * dx + dy * dy > r2 then
            break
        end
        last = last - 1
    end
    local tx, ty = { xs[1] }, { ys[1] }
    for i = first, last do
        tx[#tx + 1], ty[#ty + 1] = xs[i], ys[i]
    end
    if n > 1 then
        tx[#tx + 1], ty[#ty + 1] = xs[n], ys[n]
    end
    return tx, ty, #tx
end

-- The shape the first n points of a stroke stand for, or nil: { kind =
-- "line", x1, y1 (start), x2, y2 (end) } or { kind = "rectangle",
-- "ellipse" or "diamond", x1, y1, x2, y2 (its box) }. Strokes and shapes
-- shorter than `min_size` never snap. Samples within `rest` of either end
-- count as a resting pen and are left out. Both are in canvas units.
function Snap.recognize(xs, ys, n, min_size, rest)
    if n < 3 then
        return nil
    end
    if rest and rest > 0 then
        xs, ys, n = Snap.trim(xs, ys, n, rest)
    end
    local count = Snap.SAMPLES
    local rx, ry, total = Snap.resample(xs, ys, n, count)
    min_size = min_size or 0
    if total < min_size or total <= 0 then
        return nil
    end
    return as_line(rx, ry, count, total, min_size) or as_closed(rx, ry, count, total, min_size)
end

return Snap
