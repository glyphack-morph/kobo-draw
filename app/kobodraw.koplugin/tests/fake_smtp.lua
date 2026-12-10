--[[
A scripted SMTP server behind fake LuaSocket and LuaSec modules, for
tests/test_smtp.lua and the email smoke test. The client talks to it
through net = { socket, ssl } exactly as to the real ones.

  local server = FakeSmtp.new{ user = "me@example.com", password = "pw" }
  Smtp.send{ net = server.net, ... }
  server.message    -- the DATA the client sent, dot-stuffing undone
  server.lines      -- every client line: { line, tls }
  server.waits      -- every reply read: { line (nil when none came),
                       timeout (seconds the client waited at most) }
]]

local FakeSmtp = {}

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function FakeSmtp.b64decode(s)
    local map = {}
    for i = 1, 64 do
        map[B64:sub(i, i)] = i - 1
    end
    local out = {}
    s = s:gsub("[^%w%+/=]", "")
    for i = 1, #s, 4 do
        local q = s:sub(i, i + 3)
        local a, b, c, d = map[q:sub(1, 1)], map[q:sub(2, 2)], map[q:sub(3, 3)], map[q:sub(4, 4)]
        local v = (a or 0) * 262144 + (b or 0) * 4096 + (c or 0) * 64 + (d or 0)
        out[#out + 1] = string.char(math.floor(v / 65536) % 256)
        if q:sub(3, 3) ~= "=" then
            out[#out + 1] = string.char(math.floor(v / 256) % 256)
        end
        if q:sub(4, 4) ~= "=" then
            out[#out + 1] = string.char(v % 256)
        end
    end
    return table.concat(out)
end

local Server = {}
Server.__index = Server

--[[
opts (all optional):
  user, password      the account the server takes
  ext                 EHLO extension lines once TLS is on
  plain_ext           EHLO extension lines before STARTTLS
  greeting            the 220 line
  auth_reply          reply to a login with the right password (default 235)
  wrong_reply         reply to a wrong one (default 535)
  echo_auth           put the client's AUTH line in the failure reply
  mail_reply          reply to MAIL FROM (default 250)
  rcpt                address -> reply for RCPT TO (default 250)
  data_reply          reply after the message (default 250), or false for none
  starttls_reply      reply to STARTTLS (default 220)
  dns                 host -> ip; a host missing here is unknown
  connect_error       error tcp:connect returns
  handshake_error     error dohandshake returns
  verified, verify_errors   what getpeerverification returns
  san_dns, san_ip     the certificate's subject alternative names
  no_verification     the TLS object has no getpeerverification
  send_error          error conn:send returns once the message starts
  on_connect(server)  called when the client connects
]]
function FakeSmtp.new(opts)
    opts = opts or {}
    local server = setmetatable({
        opts = opts,
        user = opts.user or "tablet@example.com",
        password = opts.password or "abcd efgh ijkl mnop",
        out = {},
        inbuf = "",
        lines = {},
        tls = false,
        mode = "command",
        message = nil,
        wrapped = 0,
        handshakes = 0,
        auth_without_tls = false,
        closed = false,
        connected_to = nil,
        sni = nil,
        params = nil,
        timeouts = {},
        waits = {},
    }, Server)
    server.net = { socket = server:socket_module(), ssl = server:ssl_module() }
    return server
end

function Server:reply(text)
    for line in (text .. "\n"):gmatch("(.-)\n") do
        self.out[#self.out + 1] = line .. "\r\n"
    end
end

function Server:ext_reply(list)
    local lines = { "smtp.example.com at your service" }
    for _, e in ipairs(list) do
        lines[#lines + 1] = e
    end
    local out = {}
    for i, l in ipairs(lines) do
        out[i] = "250" .. (i < #lines and "-" or " ") .. l
    end
    self:reply(table.concat(out, "\n"))
end

function Server:auth_check(user, password, line)
    local o = self.opts
    if not self.tls then
        self.auth_without_tls = true
    end
    if user == self.user and password == self.password then
        self:reply(o.auth_reply or "235 2.7.0 Accepted")
    else
        local text = o.wrong_reply or "535-5.7.8 Username and Password not accepted.\n535 5.7.8 Learn more"
        if o.echo_auth then
            text = text .. " " .. line
        end
        self:reply(text)
    end
end

function Server:command(line)
    local o = self.opts
    self.lines[#self.lines + 1] = { line = line, tls = self.tls }
    if self.login_step == "user" then
        self.login_user = FakeSmtp.b64decode(line)
        self.login_step = "password"
        self:reply("334 UGFzc3dvcmQ6")
        return
    elseif self.login_step == "password" then
        self.login_step = nil
        self:auth_check(self.login_user, FakeSmtp.b64decode(line), line)
        return
    end
    local verb = line:match("^(%S+)"):upper()
    if verb == "EHLO" then
        if self.tls then
            self:ext_reply(o.ext or { "SIZE 35882577", "8BITMIME", "AUTH LOGIN PLAIN XOAUTH2" })
        else
            self:ext_reply(o.plain_ext or { "SIZE 35882577", "STARTTLS" })
        end
    elseif verb == "STARTTLS" then
        self:reply(o.starttls_reply or "220 2.0.0 Ready to start TLS")
    elseif verb == "AUTH" then
        local mech, initial = line:match("^%S+%s+(%S+)%s*(%S*)")
        if mech:upper() == "PLAIN" then
            local decoded = FakeSmtp.b64decode(initial)
            local _, user, password = decoded:match("^(.-)%z(.-)%z(.*)$")
            self:auth_check(user, password, line)
        elseif mech:upper() == "LOGIN" then
            if not self.tls then
                self.auth_without_tls = true
            end
            self.login_step = "user"
            self:reply("334 VXNlcm5hbWU6")
        else
            self:reply("504 5.7.4 Unrecognized authentication type")
        end
    elseif verb == "MAIL" then
        self.mail_from = line
        self:reply(o.mail_reply or "250 2.1.0 OK")
    elseif verb == "RCPT" then
        local address = line:match("<(.-)>")
        self.rcpts = self.rcpts or {}
        self.rcpts[#self.rcpts + 1] = address
        self:reply((o.rcpt or {})[address] or "250 2.1.5 OK")
    elseif verb == "DATA" then
        self.mode = "data"
        self.data = {}
        self:reply("354 Go ahead")
    elseif verb == "QUIT" then
        self.quit = true
        self:reply("221 2.0.0 closing connection")
    else
        self:reply("502 5.5.1 Unrecognized command")
    end
end

function Server:feed(data)
    self.inbuf = self.inbuf .. data
    while true do
        if self.mode == "data" then
            local i = self.inbuf:find("\r\n.\r\n", 1, true)
            local whole = self.inbuf
            if whole:sub(1, 3) == ".\r\n" then
                i = -1
            end
            if not i then
                return
            end
            local body = i == -1 and "" or whole:sub(1, i + 1)
            self.inbuf = whole:sub(i == -1 and 4 or i + 5)
            -- Undo dot-stuffing.
            if body:sub(1, 1) == "." then
                body = body:sub(2)
            end
            self.message = body:gsub("\r\n%.", "\r\n")
            self.raw_data = whole:sub(1, i == -1 and 0 or i + 1)
            self.mode = "command"
            if self.opts.data_reply ~= false then
                self:reply(self.opts.data_reply or "250 2.0.0 OK 1702000000 queued")
            end
        else
            local i = self.inbuf:find("\r\n", 1, true)
            if not i then
                return
            end
            local line = self.inbuf:sub(1, i - 1)
            self.inbuf = self.inbuf:sub(i + 2)
            self:command(line)
        end
    end
end

-- A connection end: the plain TCP socket or the TLS object on top.
local function endpoint(server, is_tls)
    local e = { server = server, is_tls = is_tls }
    function e:settimeout(t)
        server.timeouts[#server.timeouts + 1] = t
        e.timeout = t
        return 1
    end
    function e:send(data, i, j)
        if is_tls ~= server.tls then
            return nil, "wrong layer"
        end
        if server.opts.send_error and server.mode == "data" then
            return nil, server.opts.send_error, 0
        end
        data = data:sub(i or 1, j or -1)
        server:feed(data)
        return #data
    end
    function e:receive(pattern)
        assert(pattern == "*l", "the client reads lines")
        if is_tls ~= server.tls then
            return nil, "wrong layer"
        end
        local line = table.remove(server.out, 1)
        server.waits[#server.waits + 1] = { line = line and line:gsub("\r\n$", ""), timeout = e.timeout }
        if not line then
            return nil, "timeout"
        end
        return (line:gsub("\r\n$", ""))
    end
    function e:close()
        server.closed = true
        return 1
    end
    return e
end

function Server:socket_module()
    local server = self
    local socket = {}
    socket.dns = {
        toip = function(host)
            local dns = server.opts.dns or { ["smtp.example.com"] = "203.0.113.5" }
            local ip = dns[host]
            if not ip then
                return nil, "host not found"
            end
            return ip
        end,
    }
    function socket.tcp()
        local tcp = endpoint(server, false)
        function tcp:connect(ip, port)
            server.connected_to = { ip = ip, port = port }
            if server.opts.on_connect then
                server.opts.on_connect(server)
            end
            if server.opts.connect_error then
                return nil, server.opts.connect_error
            end
            server:reply(server.opts.greeting or "220 smtp.example.com ESMTP ready")
            return 1
        end
        function tcp:getsockname()
            return "192.168.1.20", 50000
        end
        function tcp:setoption()
            return 1
        end
        server.tcp = tcp
        return tcp
    end
    return socket
end

function Server:ssl_module()
    local server = self
    local ssl = {}
    function ssl.wrap(tcp, params)
        server.params = params
        server.wrapped = server.wrapped + 1
        local conn = endpoint(server, true)
        function conn:sni(name)
            server.sni = name
        end
        function conn:dohandshake()
            server.handshakes = server.handshakes + 1
            if server.opts.handshake_error then
                return nil, server.opts.handshake_error
            end
            server.tls = true
            return true
        end
        if not server.opts.no_verification then
            function conn:getpeerverification()
                if server.opts.verified == false then
                    return false, server.opts.verify_errors or { [0] = { "self-signed certificate" } }
                end
                return true
            end
        end
        function conn:getpeercertificate()
            return {
                extensions = function()
                    return { ["2.5.29.17"] = {
                        dNSName = server.opts.san_dns or { "smtp.example.com" },
                        iPAddress = server.opts.san_ip,
                    } }
                end,
            }
        end
        function conn:getfd()
            return 7
        end
        return conn
    end
    return ssl
end

return FakeSmtp
