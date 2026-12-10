--[[
A small HTTPS client for GET requests, for the update (updater.lua): it
asks GitHub for the latest release and downloads its files.

Only https URLs are fetched, over TLS with the certificate chain and the
host name checked before the request is sent (verified_tls.lua). There is
no plain HTTP and no way to turn the checks off. Redirects are followed
only to URLs the caller's allow() accepts, at most max_redirects hops.
Every socket step waits at most `timeout` seconds, the whole request with
its redirects at most `deadline` seconds, and a body larger than
max_bytes is refused (before reading when the server announces its size,
else as soon as it passes the limit).

Blocking, like Share by email: the caller shows a message first.
LuaSocket and LuaSec come in as a `net` table { socket, ssl }, so tests can
pass fakes.
]]

local Tls = require("kobodraw.tls")
local VerifiedTls = require("kobodraw.verified_tls")

local HttpsGet = {}

-- Seconds any one socket step may wait.
HttpsGet.TIMEOUT = 20
-- Bytes read at a time.
HttpsGet.BLOCK = 16384
-- The largest body taken when the caller gives no limit.
HttpsGet.MAX_BYTES = 1024 * 1024
-- Redirects followed at most.
HttpsGet.MAX_REDIRECTS = 5
-- Header lines and the length of a status or header line taken at most.
HttpsGet.MAX_HEADERS = 100
HttpsGet.MAX_LINE = 8192
-- A generic name: nothing about the tablet or its owner is sent.
HttpsGet.USER_AGENT = "kobo-draw-updater"

local REDIRECTS = { [301] = true, [302] = true, [303] = true, [307] = true, [308] = true }

local function failure(kind, fields)
    fields = fields or {}
    fields.ok = false
    fields.kind = kind
    return setmetatable(fields, { __tostring = function(r) return "https " .. r.kind .. ": " .. tostring(r.error) end })
end

local function fail(kind, fields)
    error(failure(kind, fields), 0)
end

--[[
Splits an https URL into { host, port, path }. Returns nil and the reason
for anything else: another scheme (plain http included), a user name in
it, spaces or control characters, no host.
]]
function HttpsGet.parse_url(url)
    if type(url) ~= "string" or url == "" then
        return nil, "no URL"
    end
    if url:find("[%c%s]") then
        return nil, "the URL has spaces or control characters"
    end
    local scheme, rest = url:match("^(%a[%w+.%-]*)://(.*)$")
    if not scheme then
        return nil, "not a full URL"
    end
    if scheme:lower() ~= "https" then
        return nil, scheme:lower() .. " is not https"
    end
    local authority, path = rest:match("^([^/?#]*)(.*)$")
    path = path:gsub("#.*$", "")
    if authority:find("@", 1, true) then
        return nil, "the URL has a user name"
    end
    local host, port = authority, nil
    local h, p = authority:match("^(.*):(%d*)$")
    if h then
        host, port = h, tonumber(p)
        if not port or port < 1 or port > 65535 then
            return nil, "bad port"
        end
    end
    if host == "" or not host:match("^[%w%.%-]+$") then
        return nil, "bad host"
    end
    if path == "" then
        path = "/"
    elseif path:sub(1, 1) == "?" then
        path = "/" .. path
    end
    return { host = host:lower(), port = port or 443, path = path }
end

-- The URL a Location header points to: an absolute URL as it is, one
-- that starts with / on the same host. nil for anything else.
function HttpsGet.resolve_location(base, location)
    if type(location) ~= "string" or location == "" then
        return nil
    end
    if location:match("^%a[%w+.%-]*://") then
        return location
    end
    if location:sub(1, 2) == "//" then
        return "https:" .. location
    end
    if location:sub(1, 1) == "/" then
        local port = base.port ~= 443 and (":" .. base.port) or ""
        return "https://" .. base.host .. port .. location
    end
    return nil
end

local function io_kind(err)
    if err == "timeout" or err == "wantread" or err == "wantwrite" then
        return "timeout"
    end
    return "lost"
end

--[[
One request on one connection: connect, check TLS, send, read the status
and the headers, then the body when asked. Fails by raising a failure.
]]
local Request = {}
Request.__index = Request

function Request:check_deadline()
    if self.deadline_at and self.clock() > self.deadline_at then
        fail("timeout", { error = "took longer than " .. self.deadline .. " seconds", url = self.url })
    end
end

function Request:connect()
    local socket = self.net.socket
    local ip, rerr = Tls.resolve(socket, self.target.host)
    if not ip then
        fail("resolve", { error = tostring(rerr), url = self.url })
    end
    self:check_deadline()
    local tcp, terr = socket.tcp()
    if not tcp then
        fail("connect", { error = tostring(terr), url = self.url })
    end
    self.tcp = tcp
    tcp:settimeout(self.timeout)
    local ok, err = tcp:connect(ip, self.target.port)
    if not ok then
        fail(err == "timeout" and "timeout" or "connect", { error = tostring(err), url = self.url })
    end
    local conn, kind, werr, made = VerifiedTls.wrap(self.net, tcp, self.target.host, self.cafile, self.timeout)
    self.conn = conn or made
    if not conn then
        fail(kind, { error = werr, url = self.url })
    end
end

function Request:close()
    local conn, tcp = self.conn, self.tcp
    self.conn, self.tcp = nil, nil
    if conn then
        Tls.Link.new(conn, tcp):close()
    elseif tcp then
        pcall(tcp.close, tcp)
    end
end

function Request:send_request()
    local t = self.target
    local host = t.port ~= 443 and (t.host .. ":" .. t.port) or t.host
    local lines = {
        "GET " .. t.path .. " HTTP/1.1",
        "Host: " .. host,
        "User-Agent: " .. HttpsGet.USER_AGENT,
        "Accept: " .. (self.accept or "*/*"),
        "Accept-Encoding: identity",
        "Connection: close",
    }
    local data = table.concat(lines, "\r\n") .. "\r\n\r\n"
    local ok, err = self.conn:send(data)
    if not ok then
        fail(io_kind(err), { error = tostring(err), url = self.url })
    end
end

function Request:line()
    local line, err = self.conn:receive("*l")
    if not line then
        fail(io_kind(err), { error = tostring(err), url = self.url })
    end
    if #line > HttpsGet.MAX_LINE then
        fail("bad_reply", { error = "a line of the answer is too long", url = self.url })
    end
    self:check_deadline()
    return (line:gsub("\r$", ""))
end

-- Reads the status line and the headers. Interim 1xx answers are
-- skipped.
function Request:read_head()
    for _ = 1, 5 do
        local status_line = self:line()
        local code = status_line:match("^HTTP/1%.[01] (%d%d%d)")
        if not code then
            fail("bad_reply", { error = "not an HTTP answer", url = self.url })
        end
        local headers = {}
        for i = 1, HttpsGet.MAX_HEADERS + 1 do
            local line = self:line()
            if line == "" then
                break
            end
            if i > HttpsGet.MAX_HEADERS then
                fail("bad_reply", { error = "too many header lines", url = self.url })
            end
            local name, value = line:match("^([^:%s]+):%s*(.-)%s*$")
            if not name then
                fail("bad_reply", { error = "a header line is not one", url = self.url })
            end
            name = name:lower()
            headers[name] = headers[name] and (headers[name] .. ", " .. value) or value
        end
        code = tonumber(code)
        if code >= 200 then
            return code, headers
        end
    end
    fail("bad_reply", { error = "no final answer", url = self.url })
end

-- Hands a piece of the body on, counting it against the limit.
function Request:take(chunk)
    self.bytes = self.bytes + #chunk
    if self.bytes > self.max_bytes then
        fail("too_large", { error = "more than " .. self.max_bytes .. " bytes", limit = self.max_bytes, url = self.url })
    end
    if self.sink then
        local ok, err = self.sink(chunk)
        if not ok then
            fail("sink", { error = tostring(err), url = self.url })
        end
    else
        self.parts[#self.parts + 1] = chunk
    end
    if self.progress then
        self.progress(self.bytes, self.total)
    end
    self:check_deadline()
end

-- Reads exactly n bytes and takes them.
function Request:read_exact(n)
    local left = n
    while left > 0 do
        local want = math.min(left, HttpsGet.BLOCK)
        local data, err, partial = self.conn:receive(want)
        local got = data or partial
        if got and #got > 0 then
            left = left - #got
            self:take(got)
        end
        if not data then
            if err == "closed" then
                fail("lost", { error = "the connection closed " .. left .. " bytes early", url = self.url })
            end
            fail(io_kind(err), { error = tostring(err), url = self.url })
        end
    end
end

function Request:read_chunked()
    while true do
        local size_line = self:line()
        local hex = size_line:match("^(%x+)%s*;?.*$")
        local size = hex and #hex <= 8 and tonumber(hex, 16)
        if not size then
            fail("bad_reply", { error = "bad chunk size", url = self.url })
        end
        if size == 0 then
            -- Trailer lines, up to the empty one.
            for _ = 1, HttpsGet.MAX_HEADERS do
                if self:line() == "" then
                    return
                end
            end
            fail("bad_reply", { error = "too many trailer lines", url = self.url })
        end
        if self.bytes + size > self.max_bytes then
            fail("too_large", { error = "more than " .. self.max_bytes .. " bytes", limit = self.max_bytes, url = self.url })
        end
        self:read_exact(size)
        if self:line() ~= "" then
            fail("bad_reply", { error = "a chunk does not end where it should", url = self.url })
        end
    end
end

function Request:read_to_close()
    while true do
        local data, err, partial = self.conn:receive(HttpsGet.BLOCK)
        local got = data or partial
        if got and #got > 0 then
            self:take(got)
        end
        if not data then
            if err == "closed" then
                return
            end
            fail(io_kind(err), { error = tostring(err), url = self.url })
        end
    end
end

function Request:read_body(headers)
    local te = headers["transfer-encoding"]
    if te and te:lower():find("chunked", 1, true) then
        self:read_chunked()
        return
    end
    local length = headers["content-length"]
    if length then
        local n = length:match("^%d+$") and tonumber(length)
        if not n then
            fail("bad_reply", { error = "bad content length", url = self.url })
        end
        if n > self.max_bytes then
            fail("too_large", { error = n .. " bytes, more than " .. self.max_bytes, size = n, limit = self.max_bytes, url = self.url })
        end
        self.total = n
        self:read_exact(n)
        return
    end
    self:read_to_close()
end

-- Runs one request. Returns status and headers; reads the body only for
-- 200.
function Request:run()
    self:connect()
    self:send_request()
    local status, headers = self:read_head()
    if status == 200 then
        self:read_body(headers)
    end
    return status, headers
end

--[[
Gets a URL. opts:
  net        { socket, ssl }
  url        an https URL
  allow(url) true when the URL may be fetched, else false and the reason;
             asked for the first URL and every redirect (default: any
             https URL)
  max_bytes  the largest body taken (default MAX_BYTES)
  sink(chunk)  takes the body piece by piece, returns true or nil and an
             error; without one the body comes back as a string
  progress(bytes, total)  after every piece; total is nil when the
             server did not say
  accept     the Accept header (default */*)
  cafile     CA bundle (default VerifiedTls.find_cafile)
  timeout    seconds per socket step (default TIMEOUT)
  deadline   seconds for everything, redirects included (default none)
  clock()    seconds, for the deadline (default net.socket.gettime)
  max_redirects  (default MAX_REDIRECTS)
Returns { ok = true, status = 200, headers, body (without a sink), bytes,
url (the last one) }, or { ok = false, kind, error, url, status,
headers }. kind is one of config, no_tls, no_ca, refused (allow() said no
or the URL is not https), redirects (too many or without a usable
Location), resolve, connect, timeout, tls, cert, hostname, lost,
bad_reply, too_large, sink, status (an answer other than 200 or a
redirect; status and headers say which), or bug for an error in this code.
]]
function HttpsGet.get(opts)
    local net = opts.net
    if not (net and net.socket and net.ssl and net.ssl.wrap) then
        return failure("no_tls")
    end
    local cafile = opts.cafile or VerifiedTls.find_cafile(net.ssl)
    if not cafile then
        return failure("no_ca")
    end
    local clock = opts.clock or net.socket.gettime or os.time
    local deadline_at = opts.deadline and (clock() + opts.deadline) or nil
    local allow = opts.allow or function() return true end
    local max_redirects = opts.max_redirects or HttpsGet.MAX_REDIRECTS
    local url = opts.url
    local hops = 0
    while true do
        local target, why = HttpsGet.parse_url(url)
        if not target then
            return failure("refused", { error = why, url = url })
        end
        local allowed, reason = allow(url, target)
        if not allowed then
            return failure("refused", { error = reason or "not allowed", url = url })
        end
        local req = setmetatable({
            net = net,
            url = url,
            target = target,
            cafile = cafile,
            timeout = opts.timeout or HttpsGet.TIMEOUT,
            deadline = opts.deadline,
            deadline_at = deadline_at,
            clock = clock,
            accept = opts.accept,
            max_bytes = opts.max_bytes or HttpsGet.MAX_BYTES,
            sink = opts.sink,
            progress = opts.progress,
            bytes = 0,
            parts = {},
        }, Request)
        local ok, status, headers = pcall(req.run, req)
        req:close()
        if not ok then
            local err = status
            if type(err) == "table" and err.kind then
                return err
            end
            return failure("bug", { error = tostring(err), url = url })
        end
        if REDIRECTS[status] then
            local next_url = HttpsGet.resolve_location(target, headers.location)
            if not next_url then
                return failure("redirects", { error = "a redirect without a usable Location", url = url, status = status })
            end
            hops = hops + 1
            if hops > max_redirects then
                return failure("redirects", { error = "more than " .. max_redirects .. " redirects", url = url, status = status })
            end
            url = next_url
        elseif status ~= 200 then
            return failure("status", { error = "HTTP " .. status, status = status, headers = headers, url = url })
        else
            return {
                ok = true,
                status = status,
                headers = headers,
                body = not opts.sink and table.concat(req.parts) or nil,
                bytes = req.bytes,
                url = url,
            }
        end
    end
end

return HttpsGet
