local T = require("helper")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

-- Base fields every Excalidraw element carries (research/mac-route.md,
-- "Base fields for every element", without the master only "created").
local BASE = {
    "angle", "backgroundColor", "boundElements", "customData", "fillStyle", "frameId",
    "groupIds", "height", "id", "index", "isDeleted", "link", "locked", "opacity",
    "roughness", "roundness", "seed", "strokeColor", "strokeStyle", "strokeWidth",
    "type", "updated", "version", "versionNonce", "width", "x", "y",
}

local function with(list, extra)
    local out = {}
    for _, k in ipairs(list) do out[#out + 1] = k end
    for _, k in ipairs(extra) do out[#out + 1] = k end
    table.sort(out)
    return out
end

local EXPECTED = {
    freedraw = with(BASE, { "lastCommittedPoint", "points", "pressures", "simulatePressure" }),
    rectangle = with(BASE, {}),
    ellipse = with(BASE, {}),
    diamond = with(BASE, {}),
    line = with(BASE, { "endArrowhead", "endBinding", "lastCommittedPoint", "points",
        "startArrowhead", "startBinding" }),
    arrow = with(BASE, { "elbowed", "endArrowhead", "endBinding", "lastCommittedPoint", "points",
        "startArrowhead", "startBinding" }),
    text = with(BASE, { "autoResize", "containerId", "fontFamily", "fontSize", "lineHeight",
        "originalText", "text", "textAlign", "verticalAlign" }),
    frame = with(BASE, { "name" }),
}

local function decoded(el)
    return codec.decode(codec.encode(el))
end

T.case("freedraw has every field and relative points", function()
    local el = X.freedraw("s1", "#1e1e1e", 2, { 100, 103, 98 }, { 200, 204, 199 }, { 0.5, 0.6, 0.7 }, 7, 1762700500123)
    T.same(T.keys(el), EXPECTED.freedraw)
    T.eq(el.x, 100); T.eq(el.y, 200)
    T.same(el.points[1], { 0, 0 }); T.same(el.points[2], { 3, 4 }); T.same(el.points[3], { -2, -1 })
    T.eq(el.width, 5); T.eq(el.height, 5)
    T.same(el.pressures, { 0.5, 0.6, 0.7 })
    T.eq(el.simulatePressure, false)
    T.eq(el.roughness, 0)
    T.eq(el.updated, 1762700500123)
    T.eq(el.seed, 7)
    local s = codec.encode(el)
    T.truthy(s:find('"lastCommittedPoint":null', 1, true))
    T.truthy(s:find('"groupIds":[]', 1, true))
    T.truthy(s:find('"roundness":null', 1, true))
    T.truthy(s:find('"customData":{"kobodraw":true}', 1, true))
    T.falsy(s:find("strokeOptions", 1, true))
end)

T.case("rectangle and ellipse defaults", function()
    local r = X.box("r1", "rectangle", "#e03131", 4, 50, 80, 10, 20, 2, 5)
    T.same(T.keys(r), EXPECTED.rectangle)
    T.eq(r.x, 10); T.eq(r.y, 20); T.eq(r.width, 40); T.eq(r.height, 60)
    T.eq(r.roughness, 1)
    T.same(decoded(r).roundness, { type = 3 })
    local e = X.box("e1", "ellipse", "#1971c2", 1, 0, 0, 10, 10, 3, 5)
    T.same(T.keys(e), EXPECTED.ellipse)
    T.eq(e.roughness, 1)
    T.truthy(codec.is_null(decoded(e).roundness))
    T.truthy(codec.encode(e):find('"roundness":null', 1, true))
end)

T.case("diamond defaults", function()
    local d = X.box("d1", "diamond", "#1e1e1e", 2, 30, 40, 10, 20, 2, 5)
    T.same(T.keys(d), EXPECTED.diamond)
    T.eq(d.x, 10); T.eq(d.y, 20); T.eq(d.width, 20); T.eq(d.height, 20)
    T.eq(d.roughness, 1)
    T.same(decoded(d).roundness, { type = 2 })
end)

T.case("line and arrow defaults", function()
    local l = X.linear("l1", "line", "#1e1e1e", 2, 10, 10, 40, -20, 1, 5)
    T.same(T.keys(l), EXPECTED.line)
    T.same(l.points[2], { 30, -30 })
    T.eq(l.width, 30); T.eq(l.height, 30)
    local ls = codec.encode(l)
    T.truthy(ls:find('"endArrowhead":null', 1, true))
    T.truthy(ls:find('"startBinding":null', 1, true))
    T.same(decoded(l).roundness, { type = 2 })
    local a = X.linear("a1", "arrow", "#1e1e1e", 2, 0, 0, 5, 5, 1, 5)
    T.same(T.keys(a), EXPECTED.arrow)
    T.eq(a.endArrowhead, "arrow")
    T.eq(a.elbowed, false)
end)

T.case("text defaults and size estimate", function()
    local t = X.text("t1", "#1e1e1e", 5, 6, "hello\nhi", 20, 1, 5)
    T.same(T.keys(t), EXPECTED.text)
    T.eq(t.fontFamily, 5); T.eq(t.textAlign, "left"); T.eq(t.verticalAlign, "top")
    T.eq(t.lineHeight, 1.25); T.eq(t.autoResize, true); T.eq(t.originalText, "hello\nhi")
    T.near(t.width, 5 * 20 * 0.6); T.near(t.height, 2 * 20 * 1.25)
    T.truthy(codec.encode(t):find('"containerId":null', 1, true))
    local w, h = X.text_size("", 28)
    T.truthy(w > 0 and h > 0)
    local w2 = X.text_size("\226\130\172\226\130\172", 10)
    T.near(w2, 12)
end)

T.case("frame keeps its name and Excalidraw base fields", function()
    local f = X.frame("f1", "Budget", 10, 20, 200, 80, 4, 5)
    T.same(T.keys(f), EXPECTED.frame)
    T.eq(f.type, "frame"); T.eq(f.name, "Budget")
    T.eq(f.width, 200); T.eq(f.height, 80)
    T.eq(codec.decode(codec.encode(f)).name, "Budget")
    local unnamed = X.complete({ id = "f2", type = "frame", x = 0, y = 0, width = 0, height = 0 })
    T.truthy(codec.is_null(unnamed.name))
end)

T.case("complete keeps fields that are already set", function()
    local el = X.complete({ id = "x", type = "rectangle", x = 0, y = 0, width = 1, height = 1,
        roughness = 2, extra = "kept" })
    T.eq(el.roughness, 2)
    T.eq(el.extra, "kept")
    T.eq(el.opacity, 100)
end)

T.case("safe file names", function()
    T.eq(X.safe_name("Meeting/notes: 1"), "Meeting_notes_ 1")
    T.eq(X.safe_name("..."), "note")
end)

T.case("safe file names stay short enough for the file system", function()
    -- 300 characters plus .excalidraw and .tmp would pass the 255 bytes a
    -- file name may have, and Export failed with "name too long".
    T.eq(X.safe_name(string.rep("a", 300)), string.rep("a", X.MAX_NAME))
    T.truthy(X.MAX_NAME + #".excalidraw.tmp" <= 255)
    -- No space left at the end of the cut.
    T.eq(X.safe_name(string.rep("a", X.MAX_NAME - 1) .. " b"), string.rep("a", X.MAX_NAME - 1))
end)
