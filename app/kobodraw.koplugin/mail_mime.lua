--[[
Builds an e-mail message: a short plain text body and attachments, as one
multipart/mixed MIME message with CRLF line ends. Pure: no network, no
KOReader requires.

  local msg, err = MailMime.build{
      from = "tablet@example.com",
      to = { "me@example.com" },
      subject = "Garden plan",
      body = "Note Garden plan, sent from Draw on the Kobo.",
      attachments = { { name = "Garden plan.png", mime = "image/png", data = png } },
      time = os.time(),
  }
  -- msg.chunks: strings to send in order, msg.size: their total length.

A subject that is not plain ASCII goes as RFC 2047 encoded words, a file
name that is not plain ASCII as an RFC 2231 filename* (in numbered
sections when long) with an ASCII fallback. Attachments are base64 in
lines of 76 characters.

The message is not dot-stuffed; the SMTP side does that.
]]

local ImageFiles = require("kobodraw.image_files")

local MailMime = {}

-- Larger messages are refused before connecting. Gmail takes 25 MB of
-- message, encoded attachments included.
MailMime.MAX_BYTES = 24 * 1024 * 1024
MailMime.LINE = 76
-- SMTP's longest line, CRLF left out. A text body with a longer line goes
-- as base64.
MailMime.MAX_LINE = 998

local CRLF = "\r\n"

local DAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

-- True for a plain address: something@domain.tld, no spaces, no
-- brackets, no quotes, no line breaks.
function MailMime.valid_address(s)
    if type(s) ~= "string" or #s > 254 then
        return false
    end
    local user, domain = s:match("^([%w%.!#%$%%&'%*%+/=%?%^_`{|}~%-]+)@([%w%.%-]+)$")
    if not user or #user > 64 then
        return false
    end
    if user:sub(1, 1) == "." or user:sub(-1) == "." or user:find("..", 1, true) then
        return false
    end
    if not domain:find(".", 1, true) or domain:find("..", 1, true) then
        return false
    end
    if domain:sub(1, 1) == "." or domain:sub(-1) == "." or domain:sub(1, 1) == "-" then
        return false
    end
    return true
end

-- Splits the text of a To field into addresses. Commas, semicolons and
-- spaces separate them. Returns the list, or nil and the first part that
-- is not an address ("" when there is none at all).
function MailMime.parse_addresses(text)
    local out, seen = {}, {}
    for part in tostring(text or ""):gmatch("[^,;%s]+") do
        if not MailMime.valid_address(part) then
            return nil, part
        end
        local key = part:lower()
        if not seen[key] then
            seen[key] = true
            out[#out + 1] = part
        end
    end
    if #out == 0 then
        return nil, ""
    end
    return out
end

-- The domain of an address, for the Message-ID.
local function domain_of(address)
    return (address or ""):match("@([%w%.%-]+)$") or "kobo.invalid"
end

-- The offset of local time from UTC at time t, in minutes.
function MailMime.local_offset(t)
    local here = os.date("*t", t)
    local utc = os.date("!*t", t)
    utc.isdst = here.isdst
    return math.floor(os.difftime(t, os.time(utc)) / 60 + 0.5)
end

-- An RFC 5322 date of time t at an offset from UTC in minutes. Day and
-- month names are English whatever the locale.
function MailMime.date(t, offset_minutes)
    local shifted = os.date("!*t", t + offset_minutes * 60)
    local sign = offset_minutes < 0 and "-" or "+"
    local off = math.abs(offset_minutes)
    return string.format("%s, %d %s %d %02d:%02d:%02d %s%02d%02d",
        DAYS[shifted.wday], shifted.day, MONTHS[shifted.month], shifted.year,
        shifted.hour, shifted.min, shifted.sec, sign, math.floor(off / 60), off % 60)
end

-- Control characters (line breaks included) become spaces.
local function one_line(s)
    return (tostring(s or ""):gsub("[%z\1-\31\127]", " "))
end

local function is_ascii(s)
    return not s:find("[\128-\255]")
end

-- Cuts UTF-8 text into pieces of at most max bytes, never inside a
-- character.
local function utf8_pieces(s, max)
    local out = {}
    local i, n = 1, #s
    while i <= n do
        local j = math.min(i + max - 1, n)
        -- Step back while the byte after j continues a character.
        while j < n and j > i do
            local b = s:byte(j + 1)
            if b < 0x80 or b >= 0xC0 then
                break
            end
            j = j - 1
        end
        out[#out + 1] = s:sub(i, j)
        i = j + 1
    end
    return out
end

-- The Subject header line, folded, CRLF included. Plain ASCII that fits
-- on one line of 78 characters stays as it is; anything else, a long
-- subject too, goes as UTF-8 base64 encoded words of at most 75
-- characters, one per line, so no line comes near SMTP's limit of 998.
function MailMime.subject_header(subject)
    subject = one_line(subject)
    if is_ascii(subject) and #subject <= 78 - #"Subject: " then
        return "Subject: " .. subject .. CRLF
    end
    -- 45 bytes make 60 base64 characters; with "=?UTF-8?B?" and "?="
    -- an encoded word is 72 characters. The first is shorter so that
    -- "Subject: " fits on its line.
    local words = {}
    local first = utf8_pieces(subject, 39)[1]
    words[1] = "=?UTF-8?B?" .. ImageFiles.base64(first) .. "?="
    for _, piece in ipairs(utf8_pieces(subject:sub(#first + 1), 45)) do
        words[#words + 1] = "=?UTF-8?B?" .. ImageFiles.base64(piece) .. "?="
    end
    return "Subject: " .. table.concat(words, CRLF .. " ") .. CRLF
end

-- A quoted-string of ASCII text.
local function quoted(s)
    return '"' .. s:gsub('[\\"]', "\\%0") .. '"'
end

-- The ASCII stand-in of a file name: anything else becomes "_".
local function ascii_name(name)
    local out = one_line(name):gsub("[\128-\255]+", "_")
    return out
end

-- RFC 2231 percent encoding of UTF-8 text.
local function percent(s)
    return (s:gsub("[^%w!#%$&%+%-%.%^_`|~]", function(c)
        return string.format("%%%02X", c:byte())
    end))
end

-- An RFC 2231 parameter of UTF-8 text, CRLF and space before it: one
-- `param*=UTF-8''...` when it is short, else numbered sections
-- (`param*0*=UTF-8''...`, `param*1*=...`) of at most 60 characters, cut
-- only between characters, so that every header line stays within 78 and
-- a reader that decodes each section on its own still gets whole letters.
local function extended_param(param, value)
    local encoded = percent(value)
    if #encoded <= 60 then
        return CRLF .. " " .. param .. "*=UTF-8''" .. encoded
    end
    -- Units that stay whole: the charset prefix, then one encoded
    -- character each.
    local units = { "UTF-8''" }
    local i = 1
    while i <= #value do
        -- A byte and the continuation bytes after it.
        local j = i
        while j < #value and j < i + 3 do
            local b = value:byte(j + 1)
            if b < 0x80 or b > 0xBF then
                break
            end
            j = j + 1
        end
        units[#units + 1] = percent(value:sub(i, j))
        i = j + 1
    end
    local sections, current = {}, ""
    for _, unit in ipairs(units) do
        if #current + #unit > 60 then
            sections[#sections + 1] = current
            current = ""
        end
        current = current .. unit
    end
    sections[#sections + 1] = current
    local out = {}
    for k, section in ipairs(sections) do
        out[k] = CRLF .. " " .. param .. "*" .. (k - 1) .. "*=" .. section
    end
    return table.concat(out, ";")
end

-- The Content-Type and Content-Disposition lines of an attachment.
function MailMime.attachment_headers(name, mime)
    name = one_line(name)
    local fallback = quoted(ascii_name(name))
    -- Each parameter on a folded line of its own, so that usual names stay
    -- within 78 characters a line.
    local lines = {
        "Content-Type: " .. mime .. ";" .. CRLF .. " name=" .. fallback,
        "Content-Disposition: attachment;" .. CRLF .. " filename=" .. fallback,
    }
    if not is_ascii(name) then
        -- The full name first: readers that take the first filename get it,
        -- the rest fall back to the plain one.
        lines[2] = "Content-Disposition: attachment;" .. extended_param("filename", name)
            .. ";" .. CRLF .. " filename=" .. fallback
    end
    lines[#lines + 1] = "Content-Transfer-Encoding: base64"
    return table.concat(lines, CRLF) .. CRLF
end

-- Body text with CRLF line ends.
local function crlf_lines(text)
    text = tostring(text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    if text:sub(-1) ~= "\n" then
        text = text .. "\n"
    end
    return (text:gsub("\n", CRLF))
end

-- The length of the longest line of CRLF text, CRLF left out.
local function longest_line(text)
    local longest = 0
    for line in text:gmatch("([^\r\n]*)\r\n") do
        if #line > longest then
            longest = #line
        end
    end
    return longest
end

-- The exact length of n bytes as base64 lines of MailMime.LINE.
function MailMime.encoded_length(n)
    if n == 0 then
        return 0
    end
    local chars = math.ceil(n / 3) * 4
    return chars + 2 * math.ceil(chars / MailMime.LINE)
end

local function hex(bytes)
    return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

-- Random hex of n bytes from `random_bytes(n)` when given, else math.random.
local function random_hex(n, random_bytes)
    local raw = random_bytes and random_bytes(n)
    if type(raw) == "string" and #raw >= n then
        return hex(raw:sub(1, n))
    end
    local out = {}
    for i = 1, n do
        out[i] = string.format("%02x", math.random(0, 255))
    end
    return table.concat(out)
end

--[[
Builds the message. opts:
  from         sender address
  to           list of recipient addresses
  subject      text, any UTF-8
  body         plain text, any UTF-8
  attachments  list of { name, mime, data }
  time         seconds since the epoch (default now)
  offset       minutes from UTC for the Date (default the local offset)
  random_bytes function(n) returning n random bytes (optional)
  max_bytes    size limit (default MailMime.MAX_BYTES)
Returns { chunks, size }, or nil, "too_large" and the size it would have.
]]
function MailMime.build(opts)
    local time = opts.time or os.time()
    local offset = opts.offset or MailMime.local_offset(time)
    local max_bytes = opts.max_bytes or MailMime.MAX_BYTES
    local boundary = "=_kobodraw_" .. random_hex(12, opts.random_bytes)
    local message_id = "<" .. random_hex(16, opts.random_bytes) .. "." .. time
        .. "@" .. domain_of(opts.from) .. ">"

    local body = crlf_lines(opts.body)
    local body_head
    if is_ascii(body) and longest_line(body) <= MailMime.MAX_LINE then
        body_head = "Content-Type: text/plain; charset=UTF-8" .. CRLF
            .. "Content-Transfer-Encoding: 7bit" .. CRLF
    else
        body_head = "Content-Type: text/plain; charset=UTF-8" .. CRLF
            .. "Content-Transfer-Encoding: base64" .. CRLF
        body = ImageFiles.base64(body, MailMime.LINE)
    end

    local head = table.concat({
        "Date: " .. MailMime.date(time, offset),
        "From: " .. opts.from,
        "To: " .. table.concat(opts.to, "," .. CRLF .. " "),
    }, CRLF) .. CRLF
        .. MailMime.subject_header(opts.subject)
        .. "Message-ID: " .. message_id .. CRLF
        .. "MIME-Version: 1.0" .. CRLF
        .. "Content-Type: multipart/mixed; boundary=" .. quoted(boundary) .. CRLF
        .. CRLF

    local open = "--" .. boundary .. CRLF
    local parts = {
        head,
        open .. body_head .. CRLF .. body,
    }
    local attachment_heads = {}
    local size = #parts[1] + #parts[2]
    for i, a in ipairs(opts.attachments or {}) do
        attachment_heads[i] = open .. MailMime.attachment_headers(a.name, a.mime) .. CRLF
        size = size + #attachment_heads[i] + MailMime.encoded_length(#a.data)
    end
    local close = "--" .. boundary .. "--" .. CRLF
    size = size + #close
    if size > max_bytes then
        return nil, "too_large", size
    end

    for i, a in ipairs(opts.attachments or {}) do
        parts[#parts + 1] = attachment_heads[i]
        parts[#parts + 1] = ImageFiles.base64(a.data, MailMime.LINE)
    end
    parts[#parts + 1] = close
    local total = 0
    for _, p in ipairs(parts) do
        total = total + #p
    end
    return { chunks = parts, size = total, message_id = message_id }
end

return MailMime
