local T = require("helper")
local P = require("kobodraw.protocol")
local codec = require("kobodraw.jsoncodec")
local X = require("kobodraw.excalidraw")

T.case("hello says proto 3 and carries the token", function()
    local token = string.rep("a1", 32)
    T.same(P.hello(token), { t = "hello", proto = 3, device = "kobo-libra-colour", app = "kobo-draw/0.2", token = token })
end)

T.case("get_background names the note, the rev and the token on one line", function()
    local token = string.rep("b2", 32)
    local line = P.get_background_line("n1", 3, token)
    T.eq(line:sub(-1), "\n")
    T.falsy(line:sub(1, -2):find("\n", 1, true))
    T.same(codec.decode(line), { t = "get_background", note = "n1", rev = 3, token = token })
end)

T.case("a rev of Unix milliseconds is written with all its digits", function()
    local line = P.get_background_line("n1", 1794390000123, "t")
    T.truthy(line:find('"rev":1794390000123}', 1, true), line)
    T.eq(codec.decode(line).rev, 1794390000123)
    T.eq(P.whole_number(2 ^ 53 - 1), "9007199254740991")
    T.eq(P.whole_number(0), "0")
end)

T.case("a rev that is not a whole number gives no line", function()
    T.eq(P.get_background_line("n1", 1.5, "t"), nil)
    T.eq(P.get_background_line("n1", 0 / 0, "t"), nil)
    T.eq(P.get_background_line("n1", 2 ^ 53, "t"), nil)
    T.eq(P.get_background_line("n1", "3", "t"), nil)
end)

T.case("encode_line writes one line", function()
    local line = P.encode_line({ t = "rename", note = "n", name = "a\nb" })
    T.eq(line:sub(-1), "\n")
    T.falsy(line:sub(1, -2):find("\n", 1, true))
end)

T.case("a frame name survives the element wire line", function()
    local X = require("kobodraw.excalidraw")
    local frame = X.frame("f1", "Budget 現在", 10, 20, 200, 80, 3, 1762700500123)
    local got = codec.decode(P.encode_line({ t = "update", note = "n", el = frame }))
    T.eq(got.el.type, "frame")
    T.eq(got.el.name, "Budget 現在")
    T.eq(got.el.width, 200)
end)

T.case("line reader joins chunks and splits lines", function()
    local r = P.LineReader.new()
    T.same(r:feed('{"t":"wel'), {})
    T.same(r:feed('come"}\n{"t":"ack"}\r\n\n{"t'), { '{"t":"welcome"}', '{"t":"ack"}' })
    T.same(r:feed('":"x"}\n'), { '{"t":"x"}' })
    T.eq(r.size, 0)
end)

T.case("a line of a megabyte in small pieces is copied once, not at every piece", function()
    local r, piece = P.LineReader.new(), string.rep("x", 4096)
    collectgarbage()
    collectgarbage("stop")
    local before = collectgarbage("count")
    for _ = 1, 256 do r:feed(piece) end
    T.eq(r.size, 256 * 4096)
    local lines = r:feed("\r\n")
    local kb = collectgarbage("count") - before
    collectgarbage("restart")
    T.eq(#lines, 1)
    T.eq(#lines[1], 256 * 4096)
    T.truthy(kb < 5 * 1024, "garbage: " .. math.floor(kb) .. " KB")
end)

T.case("line reader rejects a runaway line", function()
    local r = P.LineReader.new(10)
    local lines, err = r:feed(string.rep("x", 11))
    T.eq(lines, nil); T.eq(err, "line too long")
end)

T.case("point buffer reuses its arrays", function()
    local b = P.PointBuffer.new(8)
    b:push(1, 2, 0.5)
    b:push(3, 4, 0.6)
    local xs = b.xs
    b:clear()
    b:push(9, 9, 0.1)
    T.eq(b.xs, xs); T.eq(b.count, 1); T.eq(b.xs[1], 9)
end)

local function header()
    return X.freedraw("s1", "#1e1e1e", 2, { 0 }, { 0 }, { 0.5 }, 3, 1762700500123)
end

T.case("batcher sends begin at once, then waits for 50 ms or 16 points", function()
    local src = P.PointBuffer.new()
    local b = P.StrokeBatcher.new()
    b:start("n1", header(), 0)
    T.eq(b:poll(0, src), nil)
    src:push(100, 200, 0.5)
    local m = b:poll(0.001, src)
    T.eq(m.t, "begin"); T.eq(m.note, "n1")
    T.eq(m.el.type, "freedraw"); T.eq(m.el.x, 100); T.eq(m.el.y, 200)
    T.same(m.el.points[1], { 0, 0 }); T.same(m.el.pressures, { 0.5 })
    T.eq(m.el.simulatePressure, false); T.eq(m.el.updated, 1762700500123)
    for i = 1, 5 do src:push(100 + i, 200 + i, 0.6) end
    T.eq(b:poll(0.02, src), nil)
    m = b:poll(0.052, src)
    T.eq(m.t, "pts"); T.eq(m.id, "s1"); T.eq(#m.points, 5)
    T.same(m.points[1], { 1, 1 }); T.eq(m.pressures[5], 0.6)
    for i = 1, 16 do src:push(i, i, 0.5) end
    m = b:poll(0.053, src)
    T.eq(#m.points, 16)
    T.same(m.points[1], { -99, -199 })
end)

T.case("batcher finish flushes the rest and ends", function()
    local src = P.PointBuffer.new()
    local b = P.StrokeBatcher.new()
    b:start("n1", header(), 0)
    src:push(1, 1, 0.5)
    b:poll(0, src)
    src:push(2, 2, 0.5)
    local msgs = b:finish(src)
    T.eq(#msgs, 2); T.eq(msgs[1].t, "pts"); T.eq(msgs[2].t, "end"); T.eq(msgs[2].id, "s1")
    T.same(b:finish(src), {})
end)

T.case("batcher finish on a stroke never polled sends begin and end", function()
    local src = P.PointBuffer.new()
    local b = P.StrokeBatcher.new()
    b:start("n1", header(), 0)
    src:push(1, 1, 0.5)
    src:push(5, 1, 0.5)
    local msgs = b:finish(src)
    T.eq(msgs[1].t, "begin"); T.eq(#msgs[1].el.points, 2); T.eq(msgs[1].el.width, 4)
    T.eq(msgs[2].t, "end")
end)

T.case("the comparison sends what the hub lacks, has an older copy of or holds otherwise, active first", function()
    local function locals(live)
        return {
            { id = "same", updated = 10, sum = "1:a", live = live }, { id = "later", updated = 20, sum = "1:a" },
            { id = "lacks", updated = 30, sum = "1:a" }, { id = "differs", updated = 5, sum = "1:a" },
            { id = "earlier", updated = 5, sum = "1:a" },
        }
    end
    local known = { { id = "same", updated = 10, sum = "1:a" }, { id = "later", updated = 15, sum = "1:a" },
        { id = "differs", updated = 5, sum = "1:b" }, { id = "earlier", updated = 9, sum = "1:a" } }
    local ids, same = P.notes_to_resend(locals(true), known, "later")
    T.same(ids, { "later", "lacks", "differs" })
    T.same(same, { same = true, earlier = true })
    T.same((P.notes_to_resend(locals(), known, nil)), { "lacks", "later", "differs" })
    T.eq(#P.notes_to_resend(locals(), {}, nil), 5)
    -- A hub that gives no sums: by the updated time, and every live note.
    for _, k in ipairs(known) do k.sum = nil end
    ids, same = P.notes_to_resend(locals(true), known, "same")
    T.same(ids, { "same", "lacks", "later" })
    T.same(same, {}, "it cannot say that it holds the same")
    T.same((P.notes_to_resend(locals(), known, nil)), { "lacks", "later" })
end)

T.case("the hub's stroke of begin, pts and end is the tablet's finished one", function()
    local t = X.freedraw("s1", "#e03131", 4, { 0 }, { 0 }, { 0.5 }, 3, 100)
    t.opacity = 40
    t.groupIds = codec.array({ "g1" })
    local src, b = P.PointBuffer.new(), P.StrokeBatcher.new()
    b:start("n1", t, 0)
    local el
    local function take(m)
        if not m then return end
        if m.t == "begin" then
            el = codec.decode(codec.encode(m.el))
        elseif m.t == "pts" then
            for i, p in ipairs(m.points) do
                el.points[#el.points + 1], el.pressures[#el.pressures + 1] = p, m.pressures[i]
            end
        else
            el.updated = m.updated
        end
    end
    for i = 1, 40 do
        src:push(10.004 + i * 1.2345, 7.555 - i * 0.7751, (i % 9) / 9 + 0.0004)
        take(b:poll(i * 0.03, src))
    end
    local lx, ly, lp = src:lists()
    for _, m in ipairs(b:finish(src, 250)) do take(m) end
    local want = codec.decode(codec.encode(X.piece(t, "s1", lx, ly, lp, t.seed, 250)))
    -- The hub computes the box of a stroke from its points.
    el.width, el.height = want.width, want.height
    T.same(el, want)
end)

T.case("throttle allows five a second", function()
    local th = P.Throttle.new(P.VIEW_INTERVAL)
    T.truthy(th:allow(0)); T.falsy(th:allow(0.1)); T.truthy(th:allow(0.2))
end)

T.case("backoff is 1, 2, 5, 10 then stays at 10", function()
    T.eq(P.backoff(1), 1); T.eq(P.backoff(2), 2); T.eq(P.backoff(3), 5)
    T.eq(P.backoff(4), 10); T.eq(P.backoff(9), 10)
end)
