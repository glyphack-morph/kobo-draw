--[[
Writes a small EPUB for the real runs of a book that flows its text
(tests/real/flowing.lua, started by run.sh). No library: the zip, the PNG
picture and the XHTML are written by hand, stored without compression.

  MakeEpub.write(path, identifiers, css)   writes the file; identifiers:
                         the dc:identifier elements after its own, css:
                         rules after its own, if any
  MakeEpub.CHAPTERS      the chapters: { title, paragraphs, linear, font }

Six chapters in the spine, a heading each and enough plain text for some
50 screen pages on the Libra Colour at KOReader's default font size; the
third holds one picture and a footnote link, the fifth is a long chapter
(about a third of the book), the last is out of the reading order
(linear="no", a hidden flow when KOReader hides those) and in a font of its
own, one KOReader has but the reader does not use. Every paragraph
starts with its own words ("Chapter 2, paragraph 5.") so a test can tell
where a word comes from. Deterministic: the same bytes every time.

Run alone: luajit make_epub.lua <out.epub> [identifiers] [css]
]]

local bit = require("bit")
local band, bxor, rshift, bnot = bit.band, bit.bxor, bit.rshift, bit.bnot

local MakeEpub = {}

local WORDS = {
    "the", "river", "ran", "quietly", "under", "a", "grey", "sky", "while", "old", "boats",
    "waited", "by", "stone", "quay", "and", "children", "counted", "gulls", "over", "harbour",
    "of", "small", "town", "where", "nobody", "hurried", "bread", "was", "warm", "in", "morning",
    "bells", "rang", "twice", "before", "market", "opened", "its", "doors", "to", "fishermen",
    "with", "nets", "full", "silver", "herring", "tea", "kettle", "sang", "on", "stove",
    "letters", "arrived", "late", "from", "cities", "far", "away", "lamps", "glowed", "evening",
}

-- Chapter n: title, number of paragraphs, sentences per paragraph.
MakeEpub.CHAPTERS = {
    { title = "The Harbour", paragraphs = 22 },
    { title = "Market Day", paragraphs = 22 },
    { title = "A Picture of the Quay", paragraphs = 22, picture = true, footnote = true },
    { title = "Letters", paragraphs = 22 },
    { title = "The Long Winter", paragraphs = 70 },
    { title = "Notes Outside the Reading Order", paragraphs = 6, linear = false, font = "Noto Sans" },
}

-- A fixed pseudo random sequence (LCG), so the text is the same each run.
local seed = 12345
local function rnd(n)
    seed = (seed * 1103515245 + 12345) % 2147483648
    return seed % n + 1
end

local NUMBERS = { "one", "two", "three", "four", "five", "six" }

local function paragraph(c, p)
    local s = { string.format("Chapter %d, paragraph %d.", c, p) }
    for _ = 1, 6 do
        local words = {}
        for i = 1, 8 + rnd(10) do
            words[i] = WORDS[rnd(#WORDS)]
        end
        words[1] = words[1]:sub(1, 1):upper() .. words[1]:sub(2)
        s[#s + 1] = table.concat(words, " ") .. "."
    end
    return "<p>" .. table.concat(s, " ") .. "</p>"
end

local function chapter(c, ch)
    local body = { string.format('<h1 id="c%d">Chapter %s: %s</h1>', c, NUMBERS[c], ch.title) }
    for p = 1, ch.paragraphs do
        body[#body + 1] = paragraph(c, p)
        if ch.picture and p == 4 then
            body[#body + 1] = '<div class="pic"><img src="quay.png" alt="The quay" style="width: 60%"/></div>'
        end
        if ch.footnote and p == 6 then
            body[#body + 1] = '<p>A sentence with a footnote<a epub:type="noteref" href="#fn1" id="r1">1</a> in the middle of it.</p>'
        end
    end
    if ch.footnote then
        body[#body + 1] = '<aside epub:type="footnote" id="fn1"><p>1. The footnote: the quay was built of stone from the hills.</p></aside>'
    end
    return '<?xml version="1.0" encoding="utf-8"?>\n'
        .. '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">\n'
        .. '<head><title>' .. ch.title .. '</title><link rel="stylesheet" type="text/css" href="style.css"/></head>\n'
        .. (ch.font and '<body style="font-family: \'' .. ch.font .. '\'">\n' or '<body>\n') .. table.concat(body, "\n") .. '\n</body></html>\n'
end

-- CRC-32 (zip, PNG) and Adler-32 (zlib).
local crc_table = {}
for i = 0, 255 do
    local c = i
    for _ = 1, 8 do
        if band(c, 1) == 1 then c = bxor(rshift(c, 1), 0xEDB88320) else c = rshift(c, 1) end
    end
    crc_table[i] = c
end
local function crc32(s)
    local c = 0xFFFFFFFF
    for i = 1, #s do
        c = bxor(crc_table[band(bxor(c, s:byte(i)), 0xFF)], rshift(c, 8))
    end
    return band(bnot(c), 0xFFFFFFFF) % 4294967296
end
local function adler32(s)
    local a, b = 1, 0
    for i = 1, #s do
        a = (a + s:byte(i)) % 65521
        b = (b + a) % 65521
    end
    return b * 65536 + a
end

local function u16(n) return string.char(n % 256, math.floor(n / 256) % 256) end
local function u32(n) return u16(n % 65536) .. u16(math.floor(n / 65536)) end
local function be32(n)
    return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256)
end

-- A zlib stream of stored (uncompressed) deflate blocks.
local function zlib_stored(data)
    local out = { "\120\1" }
    local i = 1
    repeat
        local chunk = data:sub(i, i + 65534)
        i = i + #chunk
        local last = i > #data and 1 or 0
        out[#out + 1] = string.char(last) .. u16(#chunk) .. u16(65535 - #chunk) .. chunk
    until i > #data
    out[#out + 1] = be32(adler32(data))
    return table.concat(out)
end

-- A 400 x 240 grey PNG: a gradient sky, a dark quay and a black frame.
local function png()
    local W, H = 400, 240
    local rows = {}
    for y = 0, H - 1 do
        local px = { "\0" }
        for x = 0, W - 1 do
            local v
            if x < 4 or y < 4 or x >= W - 4 or y >= H - 4 then
                v = 0
            elseif y > 170 then
                v = 70 + (x % 40 < 20 and 20 or 0)
            else
                v = 120 + math.floor(y * 120 / 170)
            end
            px[#px + 1] = string.char(v)
        end
        rows[#rows + 1] = table.concat(px)
    end
    local function chunk(kind, data)
        return be32(#data) .. kind .. data .. be32(crc32(kind .. data))
    end
    return "\137PNG\r\n\26\n"
        .. chunk("IHDR", be32(W) .. be32(H) .. "\8\0\0\0\0")
        .. chunk("IDAT", zlib_stored(table.concat(rows)))
        .. chunk("IEND", "")
end

-- A zip of stored entries, in the order given (mimetype first).
local function zip(entries)
    local out, central, offset = {}, {}, 0
    for _, e in ipairs(entries) do
        local name, data = e[1], e[2]
        local crc = crc32(data)
        -- version 10, no flags, stored, a fixed time and date (2026-01-01).
        local common = u16(10) .. u16(0) .. u16(0) .. u16(0) .. u16(0x5C21) .. u32(crc) .. u32(#data) .. u32(#data)
            .. u16(#name)
        local lh = "PK\3\4" .. common .. u16(0) .. name
        out[#out + 1] = lh .. data
        central[#central + 1] = "PK\1\2" .. u16(20) .. common .. u16(0) .. u16(0) .. u16(0) .. u16(0) .. u32(0)
            .. u32(offset) .. name
        offset = offset + #lh + #data
    end
    local cd = table.concat(central)
    return table.concat(out) .. cd .. "PK\5\6" .. u16(0) .. u16(0) .. u16(#entries) .. u16(#entries)
        .. u32(#cd) .. u32(offset) .. u16(0)
end

function MakeEpub.write(path, identifiers, css)
    seed = 12345
    local manifest, spine, nav = {}, {}, {}
    local files = {
        { "mimetype", "application/epub+zip" },
        { "META-INF/container.xml", '<?xml version="1.0"?>\n<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
            .. '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>\n' },
        { "OEBPS/style.css", "h1 { text-align: center; margin: 1em 0; } p { text-align: justify; text-indent: 1.2em; margin: 0; }"
            .. " div.pic { text-align: center; margin: 1em 0; } aside { font-size: 0.8em; }\n" .. (css or "") },
        { "OEBPS/quay.png", png() },
    }
    for c, ch in ipairs(MakeEpub.CHAPTERS) do
        local id = "ch" .. c
        files[#files + 1] = { "OEBPS/" .. id .. ".xhtml", chapter(c, ch) }
        manifest[#manifest + 1] = string.format('<item id="%s" href="%s.xhtml" media-type="application/xhtml+xml"/>', id, id)
        spine[#spine + 1] = string.format('<itemref idref="%s"%s/>', id, ch.linear == false and ' linear="no"' or "")
        nav[#nav + 1] = string.format('<navPoint id="n%d" playOrder="%d"><navLabel><text>Chapter %s</text></navLabel><content src="%s.xhtml"/></navPoint>',
            c, c, NUMBERS[c], id)
    end
    files[#files + 1] = { "OEBPS/toc.ncx", '<?xml version="1.0" encoding="utf-8"?>\n<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
        .. '<head><meta name="dtb:uid" content="kobodraw-epub-spike"/></head><docTitle><text>The Quay</text></docTitle><navMap>'
        .. table.concat(nav) .. '</navMap></ncx>\n' }
    files[#files + 1] = { "OEBPS/content.opf", '<?xml version="1.0" encoding="utf-8"?>\n'
        .. '<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">'
        .. '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>The Quay</dc:title><dc:creator>kobo-draw tests</dc:creator>'
        .. '<dc:language>en</dc:language><dc:identifier id="uid">kobodraw-epub-spike</dc:identifier>' .. (identifiers or "") .. '</metadata>'
        .. '<manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
        .. '<item id="css" href="style.css" media-type="text/css"/><item id="quay" href="quay.png" media-type="image/png"/>'
        .. table.concat(manifest) .. '</manifest><spine toc="ncx">' .. table.concat(spine) .. '</spine></package>\n' }
    local f = assert(io.open(path, "wb"))
    f:write(zip(files))
    f:close()
end

if arg and arg[0] and arg[0]:find("make_epub%.lua$") and arg[1] then
    MakeEpub.write(arg[1], arg[2], arg[3])
end

return MakeEpub
