local T = require("helper")
local Share = require("kobodraw.share")
local X = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")
local codec = require("kobodraw.jsoncodec")

local NOW = 1765370000000

-- A note with a shape holding a text, an arrow from it to a second shape,
-- a pen stroke and a picture.
local function sample_note()
    local r1 = X.box("r1", "rectangle", "#1e1e1e", 2, 100, 100, 300, 200, 1, NOW)
    r1.boundElements = codec.array({ codec.object({ type = "text", id = "t1" }), codec.object({ type = "arrow", id = "a1" }) })
    local t1 = X.text("t1", "#1e1e1e", 150, 140, "Hello", 20, 2, NOW)
    t1.containerId = "r1"
    local a1 = X.linear("a1", "arrow", "#e03131", 2, 300, 150, 500, 150, 3, NOW)
    a1.startBinding = codec.object({ elementId = "r1", focus = 0, gap = 1 })
    a1.endBinding = codec.object({ elementId = "r2", focus = 0, gap = 1 })
    local r2 = X.box("r2", "rectangle", "#1e1e1e", 2, 500, 100, 600, 200, 4, NOW)
    r2.boundElements = codec.array({ codec.object({ type = "arrow", id = "a1" }) })
    local f1 = X.freedraw("f1", "#1971c2", 2, { 700, 720, 740 }, { 300, 310, 305 }, { 0.5, 0.5, 0.5 }, 5, NOW)
    local i1 = X.image("i1", "file1", 50, 400, 200, 100, 6, NOW)
    local i2 = X.image("i2", "file2", 300, 400, 200, 100, 7, NOW)
    return Ink.new_note({
        id = "n1",
        name = "Garden plan",
        elements = { r1, t1, a1, r2, f1, i1, i2 },
        files = { file1 = { mimeType = "image/png", id = "file1", created = 11, lastRetrieved = 12 } },
    })
end

local function ids(list)
    local out = {}
    for i, el in ipairs(list) do
        out[i] = el.id
    end
    return out
end

T.case("a selection keeps its elements and the texts inside them, in drawing order", function()
    local note = sample_note()
    local els = Share.elements(note, { "a1", "r1" })
    T.same(ids(els), { "r1", "t1", "a1" })
    -- The shape keeps its text and the arrow, which are both shared.
    T.eq(#els[1].boundElements, 2)
    T.eq(els[2].containerId, "r1")
    T.eq(els[3].startBinding.elementId, "r1")
    T.truthy(codec.is_null(els[3].endBinding), "the binding to r2 is dropped")
    -- The note's own elements are untouched.
    T.eq(note.by_id.a1.endBinding.elementId, "r2")
    T.truthy(els[3] ~= note.by_id.a1)
end)

T.case("references to elements left out are dropped from the copies", function()
    local note = sample_note()
    local els = Share.elements(note, { "r2" })
    T.same(ids(els), { "r2" })
    T.truthy(codec.is_null(els[1].boundElements))
    els = Share.elements(note, { "r1" })
    T.same(ids(els), { "r1", "t1" })
    T.eq(#els[1].boundElements, 1)
    T.eq(els[1].boundElements[1].id, "t1")
    els = Share.elements(note, { "t1" })
    T.same(ids(els), { "t1" })
    T.truthy(codec.is_null(els[1].containerId))
    T.eq(#note.by_id.r1.boundElements, 2)
end)

T.case("pictures are unlocked in the copies, the note keeps them locked", function()
    local note = sample_note()
    for _, list in ipairs({ Share.elements(note, nil), Share.elements(note, { "i1", "f1" }) }) do
        for _, el in ipairs(list) do
            if el.type == "image" then
                T.eq(el.locked, false, el.id)
                T.truthy(note.by_id[el.id] ~= el)
            else
                T.eq(el.locked, note.by_id[el.id].locked, el.id)
            end
        end
    end
    T.eq(note.by_id.i1.locked, true)
    T.eq(note.by_id.i2.locked, true)
    local doc = codec.decode(Share.document(Share.elements(note, { "i1" }), {}))
    T.eq(doc.elements[1].locked, false)
end)

T.case("the whole note keeps every element and reference", function()
    local note = sample_note()
    local els = Share.elements(note, nil)
    T.same(ids(els), { "r1", "t1", "a1", "r2", "f1", "i1", "i2" })
    T.eq(els[3].endBinding.elementId, "r2")
    T.eq(#els[1].boundElements, 2)
    T.same(Share.file_ids(els), { "file1", "file2" })
    T.same(Share.elements(Ink.new_note({ id = "e" }), nil), {})
end)

T.case("the whole note's document keeps the elements the tablet cannot read, the picture leaves them out", function()
    local note = sample_note()
    local doc = codec.decode(codec.encode(note:to_table()))
    -- A kind of element the tablet does not know after r1, and a picture
    -- still loading (no size yet) on top.
    table.insert(doc.elements, 2, { id = "s1", type = "sticker", x = "left", updated = NOW })
    doc.elements[#doc.elements + 1] = X.image("p1", "file3", 0, 0, 0, 0, 8, NOW)
    local loaded = Ink.note_from_table(doc)
    T.truthy(loaded.unread_by_id.s1 and loaded.unread_by_id.p1, "kept apart")
    local shown, all = Share.elements(loaded, nil)
    T.same(ids(shown), { "r1", "t1", "a1", "r2", "f1", "i1", "i2" })
    T.same(ids(all), { "r1", "s1", "t1", "a1", "r2", "f1", "i1", "i2", "p1" })
    T.eq(all[2].x, "left", "unchanged")
    T.truthy(all[2] ~= loaded.unread_by_id.s1.el, "a copy")
    T.same(Share.file_ids(all), { "file1", "file2", "file3" })
    T.same(Share.file_ids(shown), { "file1", "file2" })
    -- A selection holds only elements the tablet shows.
    shown, all = Share.elements(loaded, { "r1", "s1" })
    T.same(ids(shown), { "r1", "t1" })
    T.same(ids(all), { "r1", "t1" })
end)

T.case("the document is a plain Excalidraw file with the pictures inside", function()
    local note = sample_note()
    local els = Share.elements(note, nil)
    local read = function(file_id)
        if file_id == "file1" then
            return "PNGDATA", "image/png"
        end
        return nil
    end
    local files, missing = Share.files(els, note.files, read, NOW)
    T.eq(missing, 1)
    local doc = codec.decode(Share.document(els, files))
    T.eq(doc.type, "excalidraw")
    T.eq(doc.version, 2)
    T.eq(doc.source, "kobo-draw")
    T.eq(doc.appState.viewBackgroundColor, "#ffffff")
    T.eq(doc.kobodraw, nil)
    T.eq(doc.appState.kobodrawPaper, nil)
    T.eq(#doc.elements, 7)
    T.eq(doc.elements[1].id, "r1")
    T.eq(doc.files.file1.dataURL, "data:image/png;base64,UE5HREFUQQ==")
    T.eq(doc.files.file1.mimeType, "image/png")
    T.eq(doc.files.file1.created, 11)
    T.eq(doc.files.file1.lastRetrieved, 12)
    T.eq(doc.files.file2, nil)
    -- An empty files map is still an object.
    local dot = codec.decode(Share.document({ X.freedraw("p", "#1e1e1e", 2, { 1 }, { 2 }, { 0.5 }, 1, NOW) }, {}))
    T.eq(#dot.elements[1].points, 2, "Excalidraw drops a stroke of one point")
    local empty = Share.document({}, {})
    T.truthy(empty:find('"files":{}', 1, true), empty)
    T.truthy(empty:find('"elements":[]', 1, true), empty)
end)

T.case("the pictures' least size in the email is known before any is read", function()
    local MailMime = require("kobodraw.mail_mime")
    local note = sample_note()
    local els = Share.elements(note, nil)
    -- file1 is shown by one element and stored with 3000 bytes; file2 is
    -- missing.
    local sizes = { file1 = 3000 }
    local least = Share.pictures_mail_size(els, function(file_id) return sizes[file_id] end)
    local chars = math.ceil(3000 / 3) * 4
    local encoded = math.ceil(chars / 3) * 4
    T.eq(least, encoded + 2 * math.ceil(encoded / 76))
    T.truthy(least > 3000 * 1.8 and least < 3000 * 1.9, "about 1.8 times: " .. least)
    -- A lower bound of the attachment the file becomes.
    local data = string.rep("\137PNG", 750)
    local files = Share.files(els, note.files, function(file_id)
        if file_id == "file1" then
            return data, "image/png"
        end
    end, NOW)
    T.truthy(MailMime.encoded_length(#Share.document(els, files)) >= least)
    -- A picture shown twice counts once; no pictures, nothing.
    local twice = { els[6], X.image("again", "file1", 0, 0, 10, 10, 9, NOW) }
    T.eq(Share.pictures_mail_size(twice, function(file_id) return sizes[file_id] end), least)
    T.eq(Share.pictures_mail_size({ els[1] }, function() return 10 end), 0)
end)

T.case("the box covers every shared element", function()
    local note = sample_note()
    local box = Share.box((Share.elements(note, { "r1" })))
    T.near(box[1], 99)
    T.near(box[2], 99)
    T.near(box[3], 301)
    T.near(box[4], 201)
    T.eq(Share.box({}), nil)
end)

T.case("the picture is at zoom 1 with a margin unless it would be too large", function()
    local l = Share.layout({ 100, 50, 300, 150 })
    T.eq(l.scale, 1)
    T.eq(l.x, 80)
    T.eq(l.y, 30)
    T.eq(l.w, 240)
    T.eq(l.h, 140)
    -- A long strip: the long side is capped.
    l = Share.layout({ 0, 0, 10000, 60 })
    T.near(l.scale, 4096 / 10040, 1e-12)
    T.eq(l.w, 4096)
    T.eq(l.h, math.ceil(100 * 4096 / 10040))
    -- A large square: the pixel count is capped.
    l = Share.layout({ 0, 0, 5000, 5000 })
    T.truthy(l.w * l.h <= Share.MAX_PIXELS)
    T.truthy(l.w <= 4096 and l.h <= 4096)
    T.truthy(l.w * l.h > Share.MAX_PIXELS * 0.99)
    T.eq(Share.MAX_PIXELS, 4000000)
    T.near(l.scale, math.sqrt(4000000 / (5040 * 5040)), 1e-12)
    -- A point still makes a picture.
    l = Share.layout({ 10, 10, 10, 10 })
    T.eq(l.w, 40)
    T.eq(l.h, 40)
    for _, box in ipairs({ { 0, 0, 4000, 1999 }, { 0, 0, 3999, 3999 }, { 0, 0, 2800.5, 2800.5 }, { 0, 0, 90000, 90000 } }) do
        l = Share.layout(box)
        T.truthy(l.w * l.h <= Share.MAX_PIXELS, "too many pixels")
        T.truthy(l.w <= Share.MAX_SIDE and l.h <= Share.MAX_SIDE, "too long")
        T.truthy(l.scale <= 1)
    end
end)

T.case("attachment names keep letters of any language and drop only what file systems refuse", function()
    T.eq(Share.mail_name("Garden plan"), "Garden plan")
    T.eq(Share.mail_name("Caf\195\169 plan"), "Caf\195\169 plan")
    -- Persian and Chinese names stay as they are.
    local persian = "\217\133\216\175\216\177\216\179\217\135 \216\168\216\167\216\186"
    local chinese = "\232\138\177\229\155\173\232\174\161\229\136\146"
    T.eq(Share.mail_name(persian), persian)
    T.eq(Share.mail_name(chinese), chinese)
    T.eq(Share.mail_name("Plan (v2) #3, 50% & more!"), "Plan (v2) #3, 50% & more!")
    T.eq(Share.mail_name('a/b\\c:d*e?f"g<h>i|j'), "a_b_c_d_e_f_g_h_i_j")
    T.eq(Share.mail_name("tab\there\nnew\127"), "tab_here_new_")
    -- A C1 control character and bytes that are not UTF-8.
    T.eq(Share.mail_name("a\194\133b"), "a_b")
    T.eq(Share.mail_name("a\255b\195"), "a_b_")
    -- Spaces and dots at the ends go.
    T.eq(Share.mail_name("  ..notes.. "), "notes")
    T.eq(Share.mail_name(" . "), "note")
    T.eq(Share.mail_name(""), "note")
    T.eq(Share.mail_name(nil), "note")
    -- At most 100 bytes, cut between characters.
    T.eq(#Share.mail_name(string.rep("k", 300)), 100)
    T.eq(Share.mail_name(string.rep("x", 99) .. " .y" .. string.rep("z", 50)), string.rep("x", 99))
    local long = Share.mail_name(string.rep(chinese, 20))
    T.eq(#long, 99, "33 characters of 3 bytes")
    T.eq(long, string.rep(chinese, 20):sub(1, 99))
    local mixed = Share.mail_name("a" .. string.rep("\195\169", 60))
    T.eq(#mixed, 99)
    T.truthy(mixed:sub(-2) == "\195\169", "ends on a whole character")
    -- Export's names are unchanged.
    T.eq(require("kobodraw.excalidraw").safe_name("Caf\195\169"), "Caf__")
end)
