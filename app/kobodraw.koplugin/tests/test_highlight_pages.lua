-- The pages with highlights (highlight_pages.lua): the signature of a
-- page and the plan of a pass from the book's record.
local T = require("helper")

-- The module's KOReader requires, for its pure parts only; taken away
-- again at the end so no other test sees them.
local stubs = { "ui/uimanager", "logger", "ui/time", "kobodraw.flowing_page" }
local had = {}
for _, name in ipairs(stubs) do
    had[name] = package.loaded[name]
    package.loaded[name] = package.loaded[name] or {}
end
local HighlightPages = require("kobodraw.highlight_pages")
for _, name in ipairs(stubs) do
    package.loaded[name] = had[name]
end
package.loaded["kobodraw.highlight_pages"] = nil

local NONE = HighlightPages.NONE

local function item(pos0, pos1, extra)
    local it = { pos0 = pos0, pos1 = pos1, text = "words", drawer = "lighten", color = "yellow",
        datetime = "2026-12-18 10:00:00", chapter = "One", page = pos0 }
    for k, v in pairs(extra or {}) do
        it[k] = v
    end
    return it
end

T.case("a page's signature follows what KOReader keeps of its highlights, whatever the key order", function()
    local a = item("/a.0", "/a.1")
    local b = item("/b.0", "/b.1", { color = "red", note = "typed" })
    local sigs = HighlightPages.signatures({ { item = a, first = 3, last = 3 }, { item = b, first = 3, last = 4 } })
    T.same(T.keys(sigs), { 3, 4 })
    T.truthy(sigs[3]:match("^2:%x+$"), "two highlights on page 3")
    T.truthy(sigs[4]:match("^1:%x+$"))
    -- The same data built in another order gives the same signature.
    local b2 = {}
    for _, k in ipairs({ "note", "color", "text", "pos1", "pos0", "page", "drawer", "datetime", "chapter" }) do
        b2[k] = b[k]
    end
    local again = HighlightPages.signatures({ { item = a, first = 3, last = 3 }, { item = b2, first = 3, last = 4 } })
    T.same(again, sigs)
    -- A new colour, note or text changes the pages it is on only.
    b2.color = "green"
    local changed = HighlightPages.signatures({ { item = a, first = 3, last = 3 }, { item = b2, first = 3, last = 4 } })
    T.truthy(changed[3] ~= sigs[3] and changed[4] ~= sigs[4])
    local other = HighlightPages.signatures({ { item = item("/a.0", "/a.1", { note = "x" }), first = 3, last = 3 },
        { item = b, first = 3, last = 4 } })
    T.truthy(other[3] ~= sigs[3])
    T.eq(other[4], sigs[4], "page 4 is untouched")
end)

T.case("the first pass works on every page with highlights; a second one on none", function()
    local sigs = { [3] = "1:aa", [9] = "2:bb" }
    local rec, todo = HighlightPages.plan(nil, "L1", sigs, {})
    T.same(todo, { 3, 9 })
    T.eq(rec.layout, "L1")
    T.same(rec.pages, {})
    rec.pages[3], rec.pages[9] = "1:aa", NONE .. "2:bb"
    local listed = { [3] = { id = "n3", empty = true } }
    local rec2, todo2 = HighlightPages.plan(rec, "L1", sigs, listed)
    T.same(todo2, {}, "nothing changed; page 9 wants no note")
    T.same(rec2.pages, rec.pages)
end)

T.case("a changed page, a page that lost its highlights and a page whose note went are worked on", function()
    local rec = { layout = "", pages = { [2] = "1:aa", [5] = "1:cc", [8] = "1:dd" }, strip = {} }
    local listed = { [2] = { id = "n2" }, [5] = { id = "n5" } }
    local __, todo = HighlightPages.plan(rec, "", { [2] = "2:ab", [8] = "1:dd" }, listed)
    T.same(todo, { 2, 5, 8 }, "2 changed, 5 lost its highlights, 8 has no note any more")
end)

T.case("a new layout puts the old one's highlight pages aside to be taken out, and makes the new ones", function()
    local rec = { layout = "L1", pages = { [3] = "1:aa", [4] = NONE .. "1:bb" }, strip = { { layout = "L0", n = 7 } } }
    local rec2, todo = HighlightPages.plan(rec, "L2", { [5] = "1:aa" }, {})
    T.same(todo, { 5 })
    T.eq(rec2.layout, "L2")
    T.same(rec2.pages, {})
    T.same(rec2.strip, { { layout = "L0", n = 7 }, { layout = "L1", n = 3 } }, "the earlier ones first; no note for 4")
    -- The record handed in is not changed.
    T.eq(rec.layout, "L1")
    T.eq(#rec.strip, 1)
end)
