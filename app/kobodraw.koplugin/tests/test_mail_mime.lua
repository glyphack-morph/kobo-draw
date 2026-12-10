local T = require("helper")
local MailMime = require("kobodraw.mail_mime")
local ImageFiles = require("kobodraw.image_files")
local codec = require("kobodraw.jsoncodec")

local tests_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]+$")

local function random_bytes(n, seed)
    math.randomseed(seed or 1)
    local t = {}
    for i = 1, n do
        t[i] = string.char(math.random(0, 255))
    end
    return table.concat(t)
end

local function write(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

local function shell_quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
end

-- Runs tests/check_mime.py on a message; returns its decoded report.
local function python_check(message, expected)
    local dir = os.tmpname()
    os.remove(dir)
    os.execute("mkdir -p " .. shell_quote(dir))
    local msg_path = dir .. "/message.eml"
    write(msg_path, message)
    local args = { "python3", "-I", shell_quote(tests_dir .. "/check_mime.py"), shell_quote(msg_path) }
    local i = 0
    for name, data in pairs(expected or {}) do
        i = i + 1
        local p = dir .. "/expected" .. i
        write(p, data)
        args[#args + 1] = shell_quote(name .. "=" .. p)
    end
    local proc = io.popen(table.concat(args, " ") .. " 2>&1")
    local out = proc:read("*a")
    proc:close()
    os.execute("rm -rf " .. shell_quote(dir))
    local report = codec.decode(out)
    if type(report) ~= "table" then
        error("check_mime.py (needs python3) gave no report: " .. out, 2)
    end
    return report
end

T.case("addresses are checked and split", function()
    T.truthy(MailMime.valid_address("me@example.com"))
    T.truthy(MailMime.valid_address("first.last+kobo@mail.example.co.uk"))
    T.falsy(MailMime.valid_address("me@example"))
    T.falsy(MailMime.valid_address("me example@example.com"))
    T.falsy(MailMime.valid_address("<me@example.com>"))
    T.falsy(MailMime.valid_address("me@@example.com"))
    T.falsy(MailMime.valid_address(".me@example.com"))
    T.falsy(MailMime.valid_address("me@example.com\r\nBcc: x@y.z"))
    T.falsy(MailMime.valid_address(""))
    T.falsy(MailMime.valid_address(nil))

    local list = MailMime.parse_addresses(" a@example.com, b@example.org;c@example.net  A@example.com ")
    T.same(list, { "a@example.com", "b@example.org", "c@example.net" })
    local none, bad = MailMime.parse_addresses("  ,  ")
    T.eq(none, nil)
    T.eq(bad, "")
    none, bad = MailMime.parse_addresses("a@example.com, bob")
    T.eq(none, nil)
    T.eq(bad, "bob")
end)

T.case("dates are RFC 5322 with English names and the offset", function()
    T.eq(MailMime.date(0, 0), "Thu, 1 Jan 1970 00:00:00 +0000")
    T.eq(MailMime.date(0, 90), "Thu, 1 Jan 1970 01:30:00 +0130")
    T.eq(MailMime.date(0, -330), "Wed, 31 Dec 1969 18:30:00 -0530")
    T.eq(MailMime.date(1796911200, 60), "Thu, 10 Dec 2026 15:00:00 +0100")
    local off = MailMime.local_offset(os.time())
    T.truthy(off >= -720 and off <= 840)
end)

T.case("a plain subject stays as it is, others become encoded words", function()
    T.eq(MailMime.subject_header("Garden plan (selection)"), "Subject: Garden plan (selection)\r\n")
    T.eq(MailMime.subject_header("two\r\nlines"), "Subject: two  lines\r\n")
    local subject = string.rep("Caf\195\169 \226\130\172 ", 12)
    local header = MailMime.subject_header(subject)
    local decoded = {}
    local first = true
    for line in header:gmatch("(.-)\r\n") do
        local word = first and line:match("^Subject: (.*)$") or line:match("^ (.*)$")
        first = false
        T.truthy(word, "every line is the header or a folded line")
        T.truthy(#word <= 75, "an encoded word has at most 75 characters")
        local b64 = word:match("^=%?UTF%-8%?B%?(.*)%?=$")
        T.truthy(b64)
        T.eq(#b64 % 4, 0)
        decoded[#decoded + 1] = b64
    end
    T.truthy(#decoded > 1)
    -- The Python check below decodes the words back to the subject.
end)

T.case("file names that are not ASCII get filename* and a fallback", function()
    local h = MailMime.attachment_headers("Garden plan.png", "image/png")
    T.truthy(h:find('Content-Type: image/png;\r\n name="Garden plan.png"', 1, true))
    T.truthy(h:find('Content-Disposition: attachment;\r\n filename="Garden plan.png"', 1, true))
    T.falsy(h:find("filename*", 1, true))
    h = MailMime.attachment_headers("Caf\195\169.png", "image/png")
    T.truthy(h:find('filename="Caf_.png"', 1, true))
    T.truthy(h:find("filename*=UTF-8''Caf%C3%A9.png", 1, true))
    h = MailMime.attachment_headers('a"b\\c.png', "image/png")
    T.truthy(h:find('filename="a\\"b\\\\c.png"', 1, true))
end)

T.case("names in other scripts come back exactly, long ones in RFC 2231 sections", function()
    local persian = "\217\133\216\175\216\177\216\179\217\135 \216\168\216\167\216\186"
    local chinese = "\232\138\177\229\155\173\232\174\161\229\136\146"
    local long = string.rep(chinese, 8):sub(1, 99)
    local names = { persian .. ".png", chinese .. ".excalidraw", long .. ".png", "Caf\195\169 \226\128\148 plan.png" }
    local h = MailMime.attachment_headers(names[3], "image/png")
    T.truthy(h:find("filename*0*=UTF-8''", 1, true), h)
    T.truthy(h:find("filename*2*=", 1, true), "several sections")
    for line in h:gmatch("([^\r\n]*)\r\n") do
        T.truthy(#line <= 78, "a header line of " .. #line)
    end
    -- Sections are cut between characters: each decodes on its own.
    for section in h:gmatch("filename%*%d%*=([^;\r]*)") do
        local bytes = section:gsub("^UTF%-8''", ""):gsub("%%(%x%x)", function(x) return string.char(tonumber(x, 16)) end)
        T.truthy(not bytes:find("[\192-\255][\128-\191]*$") or bytes:find("[\240-\247][\128-\191][\128-\191][\128-\191]$")
            or bytes:find("[\224-\239][\128-\191][\128-\191]$") or bytes:find("[\192-\223][\128-\191]$"),
            "a section ends inside a character")
    end
    local attachments, expected = {}, {}
    for i, name in ipairs(names) do
        local data = random_bytes(200 + i, i)
        attachments[i] = { name = name, mime = "application/octet-stream", data = data }
        expected[name] = data
    end
    local msg = MailMime.build({
        from = "tablet@example.com", to = { "me@example.com" }, subject = chinese, body = persian,
        attachments = attachments, time = 1796911200, offset = 0,
    })
    local r = python_check(table.concat(msg.chunks), expected)
    T.same(r.defects, {})
    T.truthy(r.longest_line <= 78, "lines are short: " .. r.longest_line)
    T.eq(#r.attachments, #names)
    for i, name in ipairs(names) do
        T.eq(r.attachments[i].filename, name, "the exact UTF-8 name")
        T.eq(r.attachments[i].same, true)
    end
    T.eq(r.subject, chinese)
    T.eq((r.body:gsub("\r?\n$", "")), persian)
end)

T.case("a 2000 character name folds in the subject and keeps body lines short", function()
    local Messages = require("kobodraw.messages")
    local ascii = string.rep("Long plan ", 200)
    local other = string.rep("Caf\195\169 \232\138\177", 400)
    T.eq(#ascii, 2000)
    T.eq(MailMime.subject_header("Short"), "Subject: Short\r\n")
    T.eq(MailMime.subject_header(string.rep("x", 69)), "Subject: " .. string.rep("x", 69) .. "\r\n")
    T.truthy(MailMime.subject_header(string.rep("x", 70)):find("=?UTF-8?B?", 1, true), "a long ASCII subject is encoded")
    for _, name in ipairs({ ascii, other }) do
        local subject = Messages.share_subject(name, true)
        local body = Messages.share_body(name, "2026-12-10 14:03", true)
        local msg = MailMime.build({
            from = "tablet@example.com", to = { "me@example.com" }, subject = subject, body = body,
            attachments = { { name = "a.png", mime = "image/png", data = "png" } },
            time = 1796911200, offset = 0,
        })
        local text = table.concat(msg.chunks)
        for line in text:gmatch("([^\r\n]*)\r\n") do
            T.truthy(#line <= MailMime.MAX_LINE, "a line of " .. #line)
        end
        local r = python_check(text)
        T.same(r.defects, {})
        T.truthy(r.longest_line <= 78, "every line is short: " .. r.longest_line)
        T.eq(r.subject, subject)
        T.eq((r.body:gsub("\r?\n$", "")), body)
    end
    -- A short ASCII body stays readable as it is.
    local msg = MailMime.build({ from = "tablet@example.com", to = { "me@example.com" }, subject = "s", body = "Hello" })
    T.truthy(table.concat(msg.chunks):find("Content-Transfer-Encoding: 7bit\r\n\r\nHello\r\n", 1, true))
end)

T.case("the encoded length is exact", function()
    for _, n in ipairs({ 0, 1, 2, 3, 56, 57, 58, 1000, 12345 }) do
        local data = random_bytes(n, n)
        T.eq(MailMime.encoded_length(n), #ImageFiles.base64(data, MailMime.LINE))
    end
end)

local function sample(opts)
    opts = opts or {}
    return MailMime.build({
        from = "tablet@example.com",
        to = opts.to or { "me@example.com", "you@example.org" },
        subject = opts.subject or "Garden plan (selection)",
        body = opts.body or "Note Garden plan, 2026-12-10 14:03, sent from Draw on the Kobo.",
        attachments = opts.attachments or {
            { name = "Garden plan.png", mime = "image/png", data = opts.png or random_bytes(5000, 3) },
            { name = "Garden plan.excalidraw", mime = "application/vnd.excalidraw+json", data = '{"type":"excalidraw"}' },
        },
        time = 1796911200,
        offset = 60,
        max_bytes = opts.max_bytes,
        random_bytes = function(n) return string.rep("\1", n) end,
    })
end

T.case("the message is CRLF text with headers, body and attachments", function()
    local msg = sample()
    local text = table.concat(msg.chunks)
    T.eq(#text, msg.size)
    T.truthy(text:find("^Date: Thu, 10 Dec 2026 15:00:00 %+0100\r\n"))
    T.truthy(text:find("\r\nFrom: tablet@example.com\r\n", 1, true))
    T.truthy(text:find("\r\nTo: me@example.com,\r\n you@example.org\r\n", 1, true))
    T.truthy(text:find("\r\nMIME-Version: 1.0\r\n", 1, true))
    T.truthy(text:find("\r\nMessage-ID: <" .. string.rep("01", 16) .. ".1796911200@example.com>\r\n", 1, true))
    T.truthy(text:find('Content-Type: multipart/mixed; boundary="=_kobodraw_' .. string.rep("01", 12) .. '"', 1, true))
    T.eq(msg.message_id, "<" .. string.rep("01", 16) .. ".1796911200@example.com>")
    T.falsy(text:gsub("\r\n", ""):find("[\r\n]"), "no bare line ends")
    T.eq(text:sub(-2), "\r\n")
    -- The size is exact for attachments that end on a line, a group of
    -- three bytes or neither, and for an empty one.
    for _, n in ipairs({ 0, 1, 2, 3, 56, 57, 58, 113, 114, 115 }) do
        local m = sample({ attachments = { { name = "a.bin", mime = "application/octet-stream", data = random_bytes(n, n) } } })
        T.eq(#table.concat(m.chunks), m.size, n .. " bytes")
    end
end)

T.case("a message over the limit is refused before encoding", function()
    local msg, why, size = sample({ max_bytes = 4000 })
    T.eq(msg, nil)
    T.eq(why, "too_large")
    T.truthy(size > 4000)
    T.truthy(sample({ max_bytes = 100000 }))
end)

T.case("Python's email package reads the message back byte for byte", function()
    local png = random_bytes(100000, 9)
    local doc = '{"type":"excalidraw","version":2,"elements":[],"text":"Caf\195\169"}'
    local subject = "Caf\195\169 plan \226\128\147 with a long name that goes past one encoded word (selection)"
    local body = "Note Caf\195\169 plan, 2026-12-10 14:03, sent from Draw on the Kobo."
    local msg = MailMime.build({
        from = "tablet@example.com",
        to = { "me@example.com", "you@example.org" },
        subject = subject,
        body = body,
        attachments = {
            { name = "Caf\195\169 plan.png", mime = "image/png", data = png },
            { name = "Caf_ plan for the garden.excalidraw", mime = "application/vnd.excalidraw+json", data = doc },
        },
        time = 1796911200,
        offset = 60,
    })
    local r = python_check(table.concat(msg.chunks), {
        ["Caf\195\169 plan.png"] = png,
        ["Caf_ plan for the garden.excalidraw"] = doc,
    })
    T.same(r.defects, {})
    T.eq(r.bare_lf, false)
    T.eq(r.ends_crlf, true)
    T.truthy(r.longest_line <= 78, "lines are short: " .. r.longest_line)
    T.eq(r.subject, subject)
    T.eq(r.from, "tablet@example.com")
    T.same(r.to, { "me@example.com", "you@example.org" })
    T.eq(r.date, "2026-12-10T15:00:00+01:00")
    T.eq(r.mime_version, "1.0")
    T.eq(r.content_type, "multipart/mixed")
    T.eq((r.body:gsub("%s+$", "")), body)
    T.eq(#r.attachments, 2)
    T.eq(r.attachments[1].filename, "Caf\195\169 plan.png")
    T.eq(r.attachments[1].content_type, "image/png")
    T.eq(r.attachments[1].disposition, "attachment")
    T.eq(r.attachments[1].same, true)
    T.eq(r.attachments[2].filename, "Caf_ plan for the garden.excalidraw")
    T.eq(r.attachments[2].content_type, "application/vnd.excalidraw+json")
    T.eq(r.attachments[2].same, true)
end)

T.case("a message without attachments parses too", function()
    local msg = sample({ attachments = {}, subject = "Test from Draw", body = "It works." })
    local r = python_check(table.concat(msg.chunks))
    T.same(r.defects, {})
    T.eq(r.subject, "Test from Draw")
    T.eq((r.body:gsub("%s+$", "")), "It works.")
    T.eq(#r.attachments, 0)
end)
