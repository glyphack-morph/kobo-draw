local T = require("helper")
local Smtp = require("kobodraw.smtp")
local MailMime = require("kobodraw.mail_mime")
local ImageFiles = require("kobodraw.image_files")
local FakeSmtp = require("fake_smtp")

local USER = "tablet@example.com"
local PASSWORD = "Secr3t-Pass-word"

local function message(body)
    return assert(MailMime.build({
        from = USER,
        to = { "me@example.com" },
        subject = "Garden plan",
        body = body or "Note Garden plan, sent from Draw on the Kobo.",
        attachments = { { name = "Garden plan.png", mime = "image/png", data = string.rep("\137PNG", 100) } },
        time = 1796911200,
        offset = 0,
    }))
end

-- Sends through a fake server; returns the result, the server and the log.
local function send(server_opts, opts)
    server_opts = server_opts or {}
    server_opts.user = server_opts.user or USER
    server_opts.password = server_opts.password or PASSWORD
    local server = FakeSmtp.new(server_opts)
    local log = {}
    local o = {
        net = server.net,
        host = "smtp.example.com",
        port = 465,
        security = "ssl",
        user = USER,
        password = PASSWORD,
        from = USER,
        to = { "me@example.com" },
        message = message(),
        cafile = "/test/ca.pem",
        log = function(line) log[#log + 1] = line end,
    }
    for k, v in pairs(opts or {}) do
        o[k] = v
    end
    local result = Smtp.send(o)
    return result, server, log
end

local SECRETS = {
    PASSWORD,
    ImageFiles.base64(PASSWORD),
    ImageFiles.base64("\0" .. USER .. "\0" .. PASSWORD),
}

-- Fails when the password shows in the log or anywhere in the result.
local function no_secret(result, log)
    local texts = {}
    for _, line in ipairs(log or {}) do
        texts[#texts + 1] = line
    end
    for k, v in pairs(result) do
        texts[#texts + 1] = tostring(k) .. "=" .. tostring(v)
    end
    texts[#texts + 1] = tostring(result)
    for _, text in ipairs(texts) do
        for _, secret in ipairs(SECRETS) do
            T.falsy(text:find(secret, 1, true), "the password leaked into: " .. text)
        end
    end
end

T.case("certificate names cover a host exactly or by one wildcard label", function()
    T.truthy(Smtp.name_matches("smtp.gmail.com", "smtp.gmail.com"))
    T.truthy(Smtp.name_matches("SMTP.Gmail.com.", "smtp.gmail.com"))
    T.truthy(Smtp.name_matches("smtp.gmail.com", "*.gmail.com"))
    T.falsy(Smtp.name_matches("gmail.com", "*.gmail.com"))
    T.falsy(Smtp.name_matches("a.smtp.gmail.com", "*.gmail.com"))
    T.falsy(Smtp.name_matches("smtp.gmail.com", "*.com"))
    T.falsy(Smtp.name_matches("smtp.gmail.com", "smtp*.gmail.com"))
    T.falsy(Smtp.name_matches("smtp.gmail.com", "*.*.com"))
    T.falsy(Smtp.name_matches("smtp.gmail.com.evil.net", "smtp.gmail.com"))
    T.falsy(Smtp.name_matches("smtp.gmail.com", ""))
    T.truthy(Smtp.host_matches("smtp.gmail.com", { "mx.google.com", "smtp.gmail.com" }))
    T.falsy(Smtp.host_matches("smtp.gmail.com", { "mx.google.com" }))
    T.falsy(Smtp.host_matches("smtp.gmail.com", nil))
    T.truthy(Smtp.host_matches("192.0.2.7", { "192.0.2.7" }, { "192.0.2.7" }))
    T.falsy(Smtp.host_matches("192.0.2.7", { "192.0.2.7" }, {}), "an IP host needs an IP name")
end)

T.case("the CA bundle is KOReader's, else the first one found", function()
    T.eq(Smtp.find_cafile({ get_system_ca = function() return "data/ca-bundle.crt" end }), "data/ca-bundle.crt")
    local asked = {}
    local found = Smtp.find_cafile({}, function(p)
        asked[#asked + 1] = p
        return p == "/etc/ssl/certs/ca-certificates.crt"
    end)
    T.eq(found, "/etc/ssl/certs/ca-certificates.crt")
    T.eq(asked[1], "data/ca-bundle.crt")
    T.eq(Smtp.find_cafile({ get_system_ca = function() return nil end }, function() return false end), nil)
end)

T.case("SSL/TLS: TLS before the greeting, AUTH PLAIN, the whole message", function()
    local msg = message()
    local result, server, log = send(nil, { message = msg })
    T.eq(result.ok, true)
    T.eq(server.connected_to.ip, "203.0.113.5")
    T.eq(server.connected_to.port, 465)
    T.eq(server.params.verify, "peer")
    T.eq(server.params.mode, "client")
    T.eq(server.params.cafile, "/test/ca.pem")
    T.eq(server.sni, "smtp.example.com")
    T.eq(server.timeouts[1], 20)
    T.eq(server.timeouts[2], 20)
    for _, l in ipairs(server.lines) do
        T.truthy(l.tls, "sent before TLS: " .. l.line)
    end
    T.truthy(server.lines[1].line:find("^EHLO %[192%.168%.1%.20%]$"))
    T.truthy(server.lines[2].line:find("^AUTH PLAIN "))
    T.eq(server.mail_from, "MAIL FROM:<" .. USER .. "> SIZE=" .. msg.size)
    T.same(server.rcpts, { "me@example.com" })
    T.eq(server.message, table.concat(msg.chunks))
    T.truthy(server.quit)
    T.truthy(server.closed)
    T.falsy(server.auth_without_tls)
    T.truthy(table.concat(log, "\n"):find("C: AUTH PLAIN (hidden)", 1, true))
    no_secret(result, log)
end)

T.case("STARTTLS: EHLO, STARTTLS, handshake, EHLO again, AUTH LOGIN", function()
    local result, server, log = send({ ext = { "AUTH LOGIN" } }, { port = 587, security = "starttls" })
    T.eq(result.ok, true)
    T.eq(server.connected_to.port, 587)
    local plain = {}
    for _, l in ipairs(server.lines) do
        if not l.tls then
            plain[#plain + 1] = l.line:match("^%S+")
        end
    end
    T.same(plain, { "EHLO", "STARTTLS" })
    T.eq(server.handshakes, 1)
    local after = {}
    for _, l in ipairs(server.lines) do
        if l.tls then
            after[#after + 1] = l.line
        end
    end
    T.truthy(after[1]:find("^EHLO "))
    T.eq(after[2], "AUTH LOGIN")
    T.truthy(server.message)
    T.falsy(server.auth_without_tls)
    local joined = table.concat(log, "\n")
    T.truthy(joined:find("C: (hidden)", 1, true))
    no_secret(result, log)
end)

T.case("old servers that write AUTH=LOGIN are understood", function()
    local result, server = send({ ext = { "AUTH=LOGIN" } })
    T.eq(result.ok, true)
    T.truthy(server.lines[2].line == "AUTH LOGIN")
end)

T.case("without STARTTLS on offer nothing is sent, the password least of all", function()
    local result, server, log = send({ plain_ext = { "SIZE 1000000", "AUTH PLAIN LOGIN" } },
        { port = 587, security = "starttls" })
    T.eq(result.ok, false)
    T.eq(result.kind, "no_starttls")
    T.eq(server.wrapped, 0)
    T.falsy(server.auth_without_tls)
    T.eq(#server.lines, 1)
    no_secret(result, log)
end)

T.case("a wrong password is auth, the app password hint is app_password", function()
    local result, _, log = send({ password = "other" })
    T.eq(result.kind, "auth")
    T.eq(result.code, 535)
    T.truthy(result.reply:find("Username and Password not accepted", 1, true))
    no_secret(result, log)
    result, _, log = send({ password = "other", ext = { "AUTH LOGIN" } })
    T.eq(result.kind, "auth")
    no_secret(result, log)
    result = send({ password = "other", wrong_reply = "534-5.7.9 Application-specific password required.\n534 5.7.9 Learn more" })
    T.eq(result.kind, "app_password")
    result = send({ password = "other", wrong_reply = "534 5.7.14 Please log in with your web browser" })
    T.eq(result.kind, "auth_other")
end)

T.case("a server that echoes the login gets it scrubbed", function()
    local result, _, log = send({ password = "other", echo_auth = true })
    T.eq(result.kind, "auth")
    T.truthy(result.reply:find("(hidden)", 1, true))
    no_secret(result, log)
end)

T.case("no login on offer is no_auth", function()
    local result = send({ ext = { "SIZE 1000" } })
    T.eq(result.kind, "no_auth")
    result = send({ ext = { "AUTH XOAUTH2" } })
    T.eq(result.kind, "no_auth")
    T.truthy(result.error:find("XOAUTH2", 1, true))
end)

T.case("a refused recipient names the address and stops", function()
    local result, server = send({ rcpt = { ["bad@example.com"] = "550 5.1.1 The email account does not exist" } },
        { to = { "me@example.com", "bad@example.com", "later@example.com" } })
    T.eq(result.kind, "recipient")
    T.eq(result.code, 550)
    T.eq(result.address, "bad@example.com")
    T.same(server.rcpts, { "me@example.com", "bad@example.com" })
    T.eq(server.message, nil)
    result = send({ rcpt = { ["me@example.com"] = "553 5.1.3 bad address" } })
    T.eq(result.kind, "recipient")
    result = send({ rcpt = { ["me@example.com"] = "451 4.3.0 try later" } })
    T.eq(result.kind, "server")
end)

T.case("too large: by the advertised SIZE before MAIL, or by a 552", function()
    local result, server = send({ ext = { "SIZE 1000", "AUTH PLAIN" } })
    T.eq(result.kind, "too_large")
    T.eq(result.limit, 1000)
    T.eq(server.mail_from, nil)
    result = send({ data_reply = "552 5.3.4 Your message exceeded Google's message size limits" })
    T.eq(result.kind, "too_large")
    T.eq(result.code, 552)
    result = send({ mail_reply = "552 5.3.4 too big" })
    T.eq(result.kind, "too_large")
    result = send({ mail_reply = "553 5.7.1 Sender not allowed" })
    T.eq(result.kind, "sender")
end)

T.case("network failures: unknown host, refused, timeout, lost", function()
    local result = send(nil, { host = "nowhere.example.com" })
    T.eq(result.kind, "resolve")
    result = send({ connect_error = "connection refused" })
    T.eq(result.kind, "connect")
    T.eq(result.error, "connection refused")
    result = send({ connect_error = "timeout" })
    T.eq(result.kind, "timeout")
    result = send({ send_error = "closed" })
    T.eq(result.kind, "lost")
    T.eq(result.stage, "data")
    result = send({ greeting = "" })
    T.eq(result.kind, "server")
end)

T.case("no reply to the end of the message is unsure", function()
    local result, server = send({ data_reply = false })
    T.eq(result.kind, "unsure")
    T.truthy(server.message)
end)

T.case("the replies to DATA and to the closing dot may take two minutes, the others 20 seconds", function()
    local result, server = send()
    T.eq(result.ok, true)
    T.eq(Smtp.DATA_TIMEOUT, 120)
    local by_reply = {}
    for _, w in ipairs(server.waits) do
        T.truthy(w.line, "every read got a reply")
        by_reply[#by_reply + 1] = w.line:sub(1, 3) .. "@" .. tostring(w.timeout)
    end
    local all = table.concat(by_reply, " ")
    T.truthy(all:find("354@120", 1, true), all)
    T.truthy(all:find("250@120 221@20", 1, true), "the queued reply waited 120, QUIT 20: " .. all)
    for _, w in ipairs(server.waits) do
        local code = w.line:sub(1, 3)
        if code ~= "354" and not w.line:find("queued", 1, true) then
            T.eq(w.timeout, 20, w.line)
        end
    end
    -- No reply after the closing dot: unsure only after the long wait.
    result, server = send({ data_reply = false })
    T.eq(result.kind, "unsure")
    T.eq(server.waits[#server.waits].line, nil)
    T.eq(server.waits[#server.waits].timeout, 120)
    -- Its own value can be given.
    result, server = send(nil, { data_timeout = 300 })
    T.eq(result.ok, true)
    local longest = 0
    for _, w in ipairs(server.waits) do
        longest = math.max(longest, w.timeout)
    end
    T.eq(longest, 300)
end)

T.case("an untrusted certificate stops before anything is sent", function()
    local result, server, log = send({ verified = false })
    T.eq(result.kind, "cert")
    T.eq(result.error, "self-signed certificate")
    T.eq(#server.lines, 0)
    no_secret(result, log)
    result, server = send({ verified = false, verify_errors = { [1] = { "certificate has expired" } } },
        { port = 587, security = "starttls" })
    T.eq(result.kind, "cert")
    T.eq(result.error, "certificate has expired")
    for _, l in ipairs(server.lines) do
        T.falsy(l.line:find("^AUTH"))
    end
    result = send({ handshake_error = "certificate verify failed" })
    T.eq(result.kind, "cert")
    result = send({ handshake_error = "wrong version number" })
    T.eq(result.kind, "tls")
    result = send({ no_verification = true })
    T.eq(result.kind, "cert")
end)

T.case("a certificate for another name stops before anything is sent", function()
    local result, server = send({ san_dns = { "mail.other.net", "*.other.net" } })
    T.eq(result.kind, "hostname")
    T.truthy(result.error:find("mail.other.net", 1, true))
    T.eq(#server.lines, 0)
    result, server = send({ dns = { ["mx.example.com"] = "203.0.113.5" }, san_dns = { "*.example.com" } },
        { host = "mx.example.com" })
    T.eq(result.ok, true)
    result, server = send({ san_dns = {}, san_ip = { "203.0.113.5" } }, { host = "203.0.113.5" })
    T.eq(result.ok, true)
    T.eq(server.sni, nil)
end)

T.case("lines that start with a dot are stuffed and come back whole", function()
    local msg = message(".hidden line\n..two dots\nend")
    local result, server = send(nil, { message = msg })
    T.eq(result.ok, true)
    T.eq(server.message, table.concat(msg.chunks))
    T.truthy(server.raw_data:find("\r\n..hidden line\r\n", 1, true))
    T.truthy(server.raw_data:find("\r\n...two dots\r\n", 1, true))
end)

T.case("missing settings, TLS or CA bundle fail before connecting", function()
    local result, server = send(nil, { host = "" })
    T.eq(result.kind, "config")
    T.eq(server.connected_to, nil)
    T.eq(send(nil, { port = "abc" }).kind, "config")
    T.eq(send(nil, { port = 70000 }).kind, "config")
    T.eq(send(nil, { security = "none" }).kind, "config")
    T.eq(send(nil, { password = "" }).kind, "config")
    T.eq(send(nil, { user = "" }).kind, "config")
    local fake = FakeSmtp.new()
    result = Smtp.send({ net = { socket = fake.net.socket }, host = "smtp.example.com", port = 465,
        security = "ssl", user = USER, password = PASSWORD, from = USER, to = { USER }, message = message() })
    T.eq(result.kind, "no_tls")
    local saved = Smtp.CA_PATHS
    Smtp.CA_PATHS = { "/nonexistent/ca.pem" }
    result = Smtp.send({ net = fake.net, host = "smtp.example.com", port = 465,
        security = "ssl", user = USER, password = PASSWORD, from = USER, to = { USER }, message = message() })
    Smtp.CA_PATHS = saved
    T.eq(result.kind, "no_ca")
    T.eq(fake.connected_to, nil)
end)
