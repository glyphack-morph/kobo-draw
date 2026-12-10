--[[
Sends one e-mail message over SMTP with TLS: implicit TLS (SSL/TLS,
usually port 465) or STARTTLS (usually port 587), then AUTH PLAIN or AUTH
LOGIN, MAIL FROM, RCPT TO and DATA. Blocking: every socket step waits at
most `timeout` seconds, except the replies to DATA and to the closing dot,
which may take `data_timeout`. Nothing is ever sent without TLS, the
password least of all.

The server's certificate is checked for real: LuaSec verifies the chain
against the CA bundle KOReader uses, and since LuaSec's wrap does not
check names, the host name is then matched against the certificate's
subject alternative names here.

The password never reaches the log or the result: AUTH lines are logged as
"(hidden)", and any server text that echoes it is scrubbed.

LuaSocket and LuaSec come in as a `net` table { socket, ssl }, so tests can
pass fakes. Messages come from mail_mime.lua ({ chunks, size }).
]]

local ImageFiles = require("kobodraw.image_files")
local Tls = require("kobodraw.tls")

local Smtp = {}

-- Seconds any one network step may wait.
Smtp.TIMEOUT = 20
-- Seconds the replies to DATA and to the message's closing dot may take:
-- the server may check the whole message before it answers, and giving
-- up too early leaves the user unsure whether it went (RFC 5321 suggests
-- up to 10 minutes for the last one).
Smtp.DATA_TIMEOUT = 120

-- Where KOReader keeps its CA bundle (relative to its folder, which is the
-- working directory), then where Linux systems keep theirs. Used when this
-- LuaSec cannot say which bundle it uses.
Smtp.CA_PATHS = {
    "data/ca-bundle.crt",
    "/etc/ssl/certs/ca-certificates.crt",
    "/etc/pki/tls/certs/ca-bundle.crt",
    "/etc/ssl/cert.pem",
}

-- Settings for ssl.wrap: as KOReader's own https, plus lsec_continue so
-- that a certificate problem is reported in words after the handshake
-- instead of as a bare handshake failure. The result of the check is read
-- right after the handshake and nothing is sent unless it passed.
Smtp.PARAMS = {
    mode = "client",
    protocol = "any",
    verify = "peer",
    verifyext = { "lsec_continue" },
    options = { "all", "no_sslv2", "no_sslv3", "no_tlsv1" },
}

local HIDDEN = "(hidden)"

local function is_ip(host)
    return host:match("^%d+%.%d+%.%d+%.%d+$") ~= nil or host:find(":", 1, true) ~= nil
end

-- The CA bundle to verify against: the one KOReader's LuaSec found, else
-- the first of CA_PATHS that exists. nil when there is none.
function Smtp.find_cafile(ssl, exists)
    if ssl and type(ssl.get_system_ca) == "function" then
        local ok, path = pcall(ssl.get_system_ca)
        if ok and type(path) == "string" and path ~= "" then
            return path
        end
    end
    exists = exists or function(path)
        local f = io.open(path, "rb")
        if f then
            f:close()
            return true
        end
        return false
    end
    for _, path in ipairs(Smtp.CA_PATHS) do
        if exists(path) then
            return path
        end
    end
    return nil
end

-- True when a certificate name (from the subject alternative names)
-- covers the host. A wildcard stands for exactly one whole label, only as
-- the first label, and only above at least two more labels: *.example.com
-- covers mail.example.com, not example.com nor a.b.example.com.
function Smtp.name_matches(host, name)
    if type(host) ~= "string" or type(name) ~= "string" then
        return false
    end
    host = host:lower():gsub("%.$", "")
    name = name:lower():gsub("%.$", "")
    if host == "" or name == "" then
        return false
    end
    if name:sub(1, 2) == "*." then
        local rest = name:sub(3)
        if not rest:find(".", 1, true) or rest:find("*", 1, true) then
            return false
        end
        local first, host_rest = host:match("^([^%.]+)%.(.+)$")
        return first ~= nil and host_rest == rest
    end
    if name:find("*", 1, true) then
        return false
    end
    return host == name
end

-- True when the certificate's subject alternative names cover the host:
-- a DNS name for a host name, an IP address for an IP address.
function Smtp.host_matches(host, dns_names, ip_names)
    if is_ip(host) then
        for _, ip in ipairs(ip_names or {}) do
            if tostring(ip):lower() == host:lower() then
                return true
            end
        end
        return false
    end
    for _, name in ipairs(dns_names or {}) do
        if Smtp.name_matches(host, name) then
            return true
        end
    end
    return false
end

-- The names a LuaSec certificate carries in its subject alternative names.
local function cert_names(cert)
    local ok, ext = pcall(function() return cert:extensions() end)
    local san = ok and type(ext) == "table" and ext["2.5.29.17"] or nil
    if type(san) ~= "table" then
        return {}, {}
    end
    return san.dNSName or {}, san.iPAddress or {}
end

-- The first error text of LuaSec's getpeerverification result.
local function verification_text(errs)
    if type(errs) == "string" then
        return errs
    end
    if type(errs) == "table" then
        for depth = 0, 10 do
            local list = errs[depth]
            if type(list) == "table" and list[1] then
                return tostring(list[1])
            elseif type(list) == "string" then
                return list
            end
        end
        for _, list in pairs(errs) do
            if type(list) == "table" and list[1] then
                return tostring(list[1])
            end
        end
    end
    return "certificate not trusted"
end

--[[
One SMTP session. Fails by raising a result table { kind, error, code,
reply, address, stage }, which send() catches; every other error is a bug
and is passed on.
]]
local Session = {}
Session.__index = Session

local function failure(kind, fields)
    fields = fields or {}
    fields.ok = false
    fields.kind = kind
    return setmetatable(fields, { __tostring = function(r) return "smtp " .. r.kind .. ": " .. tostring(r.error) end })
end

function Session:fail(kind, fields)
    error(failure(kind, fields), 0)
end

-- Text with the password and its base64 forms taken out.
function Session:scrub(text)
    text = tostring(text or "")
    for _, secret in ipairs(self.secrets) do
        local from = 1
        while true do
            local i, j = text:find(secret, from, true)
            if not i then
                break
            end
            text = text:sub(1, i - 1) .. HIDDEN .. text:sub(j + 1)
            from = i + #HIDDEN
        end
    end
    return text
end

function Session:log(line)
    if self.logger then
        self.logger(self:scrub(line))
    end
end

-- A socket error as a failure kind: timeout, or lost for a broken link.
local function io_kind(err)
    if err == "timeout" or err == "wantread" or err == "wantwrite" then
        return "timeout"
    end
    return "lost"
end

function Session:write(line, shown)
    self:log("C: " .. (shown or line))
    local ok, err = self.conn:send(line .. "\r\n")
    if not ok then
        self:fail(io_kind(err), { error = tostring(err), stage = self.stage })
    end
end

-- Reads one reply, multi-line ones included. Returns the code (a
-- number) and the text of its lines joined by spaces, and the lines.
function Session:read()
    local lines = {}
    for _ = 1, 200 do
        local line, err = self.conn:receive("*l")
        if not line then
            self:fail(io_kind(err), { error = tostring(err), stage = self.stage })
        end
        line = line:gsub("\r$", "")
        self:log("S: " .. line)
        local code, sep, text = line:match("^(%d%d%d)([ %-]?)(.*)$")
        if not code then
            self:fail("server", { error = "unexpected reply", reply = self:scrub(line), stage = self.stage })
        end
        lines[#lines + 1] = text
        if sep ~= "-" then
            return tonumber(code), self:scrub(table.concat(lines, " ")), lines
        end
    end
    self:fail("server", { error = "reply too long", stage = self.stage })
end

-- Runs read with the socket waiting up to `seconds`, then puts the step
-- timeout back.
function Session:slow(seconds, read, ...)
    self.conn:settimeout(seconds)
    local a, b, c = read(self, ...)
    self.conn:settimeout(self.timeout)
    return a, b, c
end

-- Reads a reply and fails as server unless its code is the wanted one.
function Session:expect(wanted)
    local code, text, lines = self:read()
    if code ~= wanted then
        self:fail("server", { code = code, reply = text, stage = self.stage })
    end
    return code, text, lines
end

function Session:close()
    local conn, tcp = self.conn, self.tcp
    self.conn, self.tcp = nil, nil
    if conn and conn ~= tcp then
        Tls.Link.new(conn, tcp):close()
    elseif tcp then
        pcall(tcp.close, tcp)
    end
end

function Session:connect()
    self.stage = "connect"
    local socket = self.net.socket
    local ip, rerr = Tls.resolve(socket, self.host)
    if not ip then
        self:fail("resolve", { error = tostring(rerr) })
    end
    local tcp = socket.tcp()
    self.tcp = tcp
    self.conn = tcp
    tcp:settimeout(self.timeout)
    local ok, err = tcp:connect(ip, self.port)
    if not ok then
        self:fail(err == "timeout" and "timeout" or "connect", { error = tostring(err), stage = "connect" })
    end
    if tcp.getsockname then
        local local_ip = tcp:getsockname()
        if type(local_ip) == "string" and local_ip ~= "" then
            self.local_ip = local_ip
        end
    end
end

-- Turns the plain connection into a checked TLS one.
function Session:start_tls()
    self.stage = "tls"
    local tcp = self.tcp
    if tcp.setoption then
        tcp:setoption("tcp-nodelay", true)
    end
    local params = {}
    for k, v in pairs(Smtp.PARAMS) do
        params[k] = v
    end
    params.cafile = self.cafile
    local conn, werr = self.net.ssl.wrap(tcp, params)
    if not conn then
        self:fail("tls", { error = tostring(werr), stage = "tls" })
    end
    self.conn = conn
    if not is_ip(self.host) and conn.sni then
        conn:sni(self.host)
    end
    conn:settimeout(self.timeout)
    local ok, herr = conn:dohandshake()
    if not ok then
        local text = tostring(herr)
        local kind = "tls"
        if text:find("certificate", 1, true) then
            kind = "cert"
        elseif herr == "timeout" or herr == "wantread" or herr == "wantwrite" then
            kind = "timeout"
        end
        self:fail(kind, { error = text, stage = "tls" })
    end
    if type(conn.getpeerverification) ~= "function" then
        self:fail("cert", { error = "this LuaSec cannot report the certificate check", stage = "tls" })
    end
    local verified, errs = conn:getpeerverification()
    if not verified then
        self:fail("cert", { error = verification_text(errs), stage = "tls" })
    end
    local cert = conn:getpeercertificate()
    if not cert then
        self:fail("cert", { error = "the server sent no certificate", stage = "tls" })
    end
    local dns, ips = cert_names(cert)
    if not Smtp.host_matches(self.host, dns, ips) then
        local names = {}
        for _, n in ipairs(dns) do
            names[#names + 1] = n
        end
        self:fail("hostname", { error = "certificate is for " .. (#names > 0 and table.concat(names, ", ") or "another name"), stage = "tls" })
    end
end

-- The name this side gives in EHLO: its address as a literal.
function Session:ehlo_name()
    local ip = self.local_ip
    if not ip then
        return "[127.0.0.1]"
    end
    if ip:find(":", 1, true) then
        return "[IPv6:" .. ip .. "]"
    end
    return "[" .. ip .. "]"
end

-- Sends EHLO and keeps the extensions the server offers.
function Session:ehlo()
    self.stage = "ehlo"
    self:write("EHLO " .. self:ehlo_name())
    local _, _, lines = self:expect(250)
    local ext = {}
    for i = 2, #lines do
        local line = lines[i]
        local keyword, params = line:match("^(%S+)%s*(.*)$")
        if keyword then
            keyword = keyword:upper()
            -- Old servers write AUTH=PLAIN LOGIN.
            local legacy = keyword:match("^AUTH=(.*)$")
            if legacy then
                params = legacy .. " " .. params
                keyword = "AUTH"
            end
            local list = ext[keyword] or {}
            for word in params:gmatch("%S+") do
                list[#list + 1] = word:upper()
            end
            ext[keyword] = list
        end
    end
    self.ext = ext
end

local function has(list, word)
    for _, w in ipairs(list or {}) do
        if w == word then
            return true
        end
    end
    return false
end

local AUTH_KINDS = { [535] = "auth", [534] = "auth_other", [530] = "auth_other", [538] = "auth_other" }

function Session:auth_failed_kind(code, text)
    if code == 534 and text:lower():find("application%-specific password") then
        return "app_password"
    end
    return AUTH_KINDS[code] or "auth_other"
end

function Session:auth_reply(wanted)
    local code, text = self:read()
    if code == wanted then
        return
    end
    self:fail(self:auth_failed_kind(code, text), { code = code, reply = text, stage = "auth" })
end

function Session:auth()
    self.stage = "auth"
    local mechs = self.ext.AUTH
    if not mechs then
        self:fail("no_auth", { error = "the server offers no login", stage = "auth" })
    end
    local b64 = ImageFiles.base64
    if has(mechs, "PLAIN") then
        self:write("AUTH PLAIN " .. b64("\0" .. self.user .. "\0" .. self.password), "AUTH PLAIN " .. HIDDEN)
        self:auth_reply(235)
    elseif has(mechs, "LOGIN") then
        self:write("AUTH LOGIN")
        self:auth_reply(334)
        self:write(b64(self.user), HIDDEN)
        self:auth_reply(334)
        self:write(b64(self.password), HIDDEN)
        self:auth_reply(235)
    else
        self:fail("no_auth", { error = "the server offers only " .. table.concat(mechs, " "), stage = "auth" })
    end
end

-- Writes the message with dot-stuffing, then the closing dot.
function Session:write_data(message)
    local conn = self.conn
    local line_start = true
    local function put(data)
        local ok, err = conn:send(data)
        if not ok then
            self:fail(io_kind(err), { error = tostring(err), stage = "data" })
        end
    end
    for _, chunk in ipairs(message.chunks) do
        if #chunk > 0 then
            if line_start and chunk:sub(1, 1) == "." then
                put(".")
            end
            if chunk:find("\n.", 1, true) then
                chunk = chunk:gsub("\n%.", "\n..")
            end
            put(chunk)
            line_start = chunk:sub(-1) == "\n"
        end
    end
    if not line_start then
        put("\r\n")
    end
    self:log("C: (" .. message.size .. " bytes of message)")
    self:write(".")
end

function Session:run(message)
    self:connect()
    if self.security == "ssl" then
        self:start_tls()
        self.stage = "greeting"
        self:expect(220)
        self:ehlo()
    else
        self.stage = "greeting"
        self:expect(220)
        self:ehlo()
        if not self.ext.STARTTLS then
            self:fail("no_starttls", { stage = "ehlo" })
        end
        self.stage = "starttls"
        self:write("STARTTLS")
        self:expect(220)
        self:start_tls()
        self:ehlo()
    end
    self:auth()

    self.stage = "mail"
    local size_limit = self.ext.SIZE and tonumber(self.ext.SIZE[1])
    if size_limit and size_limit > 0 and message.size > size_limit then
        self:fail("too_large", { error = "the server takes at most " .. size_limit .. " bytes", limit = size_limit, stage = "mail" })
    end
    local size_param = self.ext.SIZE and (" SIZE=" .. message.size) or ""
    self:write("MAIL FROM:<" .. self.from .. ">" .. size_param)
    local mcode, mtext = self:read()
    if mcode ~= 250 then
        local kind = mcode == 552 and "too_large" or (mcode >= 500 and "sender" or "server")
        self:fail(kind, { code = mcode, reply = mtext, address = self.from, stage = "mail" })
    end

    self.stage = "rcpt"
    for _, address in ipairs(self.to) do
        self:write("RCPT TO:<" .. address .. ">")
        local code, text = self:read()
        if code ~= 250 and code ~= 251 then
            local kind = code == 552 and "too_large" or (code >= 500 and "recipient" or "server")
            self:fail(kind, { code = code, reply = text, address = address, stage = "rcpt" })
        end
    end

    self.stage = "data"
    self:write("DATA")
    self:slow(self.data_timeout, self.expect, 354)
    self:write_data(message)
    self.stage = "sent"
    local code, text = self:slow(self.data_timeout, self.read_final)
    if code ~= 250 then
        self:fail(code == 552 and "too_large" or "server", { code = code, reply = text, stage = "sent" })
    end
    self.stage = "quit"
    pcall(function()
        self:write("QUIT")
        self:read()
    end)
end

-- The reply to the closing dot. A timeout or a broken link here leaves
-- it open whether the message went.
function Session:read_final()
    local ok, code, text = pcall(self.read, self)
    if ok then
        return code, text
    end
    local err = code
    if type(err) == "table" and (err.kind == "timeout" or err.kind == "lost") then
        self:fail("unsure", { error = err.error, stage = "sent" })
    end
    error(err, 0)
end

--[[
Sends a message. opts:
  net        { socket, ssl }
  host, port the mail server
  security   "ssl" (TLS from the start) or "starttls"
  user       account name, password its password
  from       sender address, to a list of addresses
  message    { chunks, size } from MailMime.build
  cafile     CA bundle (default: Smtp.find_cafile)
  timeout    seconds per step (default Smtp.TIMEOUT)
  data_timeout  seconds for the replies to DATA and to the closing dot
             (default Smtp.DATA_TIMEOUT)
  log        function(line), gets the conversation with AUTH hidden
Returns { ok = true }, or { ok = false, kind, error, code, reply, address,
stage }. kind is one of config, no_tls, no_ca, resolve, connect, timeout,
tls, cert, hostname, no_starttls, no_auth, auth, app_password,
auth_other, sender, recipient, too_large, server, lost, unsure, or bug
for an error in this code.
]]
function Smtp.send(opts)
    local port = tonumber(opts.port)
    if type(opts.host) ~= "string" or opts.host == "" or not port or port < 1 or port > 65535
        or port % 1 ~= 0 then
        return failure("config", { error = "mail server or port missing" })
    end
    if opts.security ~= "ssl" and opts.security ~= "starttls" then
        return failure("config", { error = "unknown security " .. tostring(opts.security) })
    end
    if type(opts.user) ~= "string" or opts.user == "" or type(opts.password) ~= "string" or opts.password == "" then
        return failure("config", { error = "account or password missing" })
    end
    if not (opts.net and opts.net.ssl and opts.net.ssl.wrap) then
        return failure("no_tls")
    end
    local cafile = opts.cafile or Smtp.find_cafile(opts.net.ssl)
    if not cafile then
        return failure("no_ca")
    end
    local b64 = ImageFiles.base64
    local session = setmetatable({
        net = opts.net,
        host = opts.host,
        port = port,
        security = opts.security,
        user = opts.user,
        password = opts.password,
        from = opts.from,
        to = opts.to,
        cafile = cafile,
        timeout = opts.timeout or Smtp.TIMEOUT,
        data_timeout = opts.data_timeout or Smtp.DATA_TIMEOUT,
        logger = opts.log,
        secrets = {
            b64("\0" .. opts.user .. "\0" .. opts.password),
            b64(opts.password),
            opts.password,
        },
        stage = "start",
        ext = {},
    }, Session)
    local ok, err = pcall(session.run, session, opts.message)
    session:close()
    if ok then
        return { ok = true }
    end
    if type(err) == "table" and err.kind then
        if err.error then
            err.error = session:scrub(err.error)
        end
        return err
    end
    return failure("bug", { error = session:scrub(tostring(err)) })
end

return Smtp
