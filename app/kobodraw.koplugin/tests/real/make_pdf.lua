--[[
Writes a small PDF for the real runs (tests/real/run.sh): pages of
different sizes, one turned by its /Rotate entry, text in a base font and
coloured blocks with known colours, so a render can be checked for colour
and channel order. No library: the objects are written by hand.

  MakePdf.write(path)   writes the file
  MakePdf.PAGES         the pages: { w, h, rotate } in points
  MakePdf.RED, ...      the block colours as { r, g, b } bytes
  MakePdf.block(n)      the red block of page n: x, y, w, h in points from
                        the top left of the unrotated page
]]

local MakePdf = {}

MakePdf.PAGES = {
    { w = 595, h = 842 },              -- A4 portrait
    { w = 842, h = 595 },              -- A4 landscape
    { w = 595, h = 842, rotate = 90 }, -- A4 turned by /Rotate
    { w = 300, h = 400 },              -- small
}
MakePdf.RED = { 255, 0, 0 }
MakePdf.BLUE = { 0, 0, 255 }

-- The red block: 120 by 60 points, 40 from the left, 80 from the top.
function MakePdf.block(n)
    return 40, 80, 120, 60
end

local LINES = {
    "Alice was beginning to get very tired of sitting by her sister on the",
    "bank, and of having nothing to do: once or twice she had peeped into",
    "the book her sister was reading, but it had no pictures or",
    "conversations in it, and what is the use of a book, thought Alice,",
    "without pictures or conversations? So she was considering in her own",
    "mind (as well as she could, for the hot day made her feel very sleepy",
    "and stupid), whether the pleasure of making a daisy-chain would be",
    "worth the trouble of getting up and picking the daisies, when suddenly",
    "a White Rabbit with pink eyes ran close by her.",
}

local function content(n, p)
    local out = {}
    local function add(s) out[#out + 1] = s end
    local bx, by, bw, bh = MakePdf.block(n)
    -- PDF y runs up from the bottom.
    add(string.format("1 0 0 rg %d %d %d %d re f", bx, p.h - by - bh, bw, bh))
    add(string.format("0 0 1 rg %d %d %d %d re f", bx + bw + 20, p.h - by - bh, bw, bh))
    add("0.5 g 40 20 100 20 re f")
    add("0 g BT /F1 22 Tf")
    add(string.format("40 %d Td (Page %d of the test PDF) Tj", p.h - 180, n))
    add("/F1 11 Tf 0 -30 Td 14 TL")
    local lines = math.floor((p.h - 260) / 14)
    for i = 1, lines do
        add("(" .. LINES[(i - 1) % #LINES + 1]:gsub("[()\\]", "\\%0") .. ") '")
    end
    add("ET")
    return table.concat(out, "\n")
end

function MakePdf.write(path)
    local objs = {}
    local function obj(s)
        objs[#objs + 1] = s
        return #objs
    end
    local catalog = obj("")
    local pages = obj("")
    local font = obj("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    local kids = {}
    for n, p in ipairs(MakePdf.PAGES) do
        local c = content(n, p)
        local stream = obj(string.format("<< /Length %d >>\nstream\n%s\nendstream", #c, c))
        kids[#kids + 1] = obj(string.format(
            "<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %d %d]%s /Resources << /Font << /F1 %d 0 R >> >> /Contents %d 0 R >>",
            pages, p.w, p.h, p.rotate and (" /Rotate " .. p.rotate) or "", font, stream))
    end
    local refs = {}
    for i, k in ipairs(kids) do
        refs[i] = k .. " 0 R"
    end
    objs[catalog] = string.format("<< /Type /Catalog /Pages %d 0 R >>", pages)
    objs[pages] = string.format("<< /Type /Pages /Kids [%s] /Count %d >>", table.concat(refs, " "), #kids)
    local out = { "%PDF-1.4\n" }
    local offsets = {}
    local size = #out[1]
    for i, s in ipairs(objs) do
        local o = string.format("%d 0 obj\n%s\nendobj\n", i, s)
        offsets[i] = size
        out[#out + 1] = o
        size = size + #o
    end
    local xref = { string.format("xref\n0 %d\n0000000000 65535 f \n", #objs + 1) }
    for i = 1, #objs do
        xref[#xref + 1] = string.format("%010d 00000 n \n", offsets[i])
    end
    out[#out + 1] = table.concat(xref)
    out[#out + 1] = string.format("trailer\n<< /Size %d /Root %d 0 R >>\nstartxref\n%d\n%%%%EOF\n", #objs + 1, catalog, size)
    local f = assert(io.open(path, "wb"))
    f:write(table.concat(out))
    f:close()
end

return MakePdf
