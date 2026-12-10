local T = require("helper")
local HttpsGet = require("kobodraw.https_get")
local FakeHttps = require("fake_https")

local function any()
    return true
end

-- A GET through the fake web; any https URL is allowed and 1 MB taken
-- unless opts say otherwise.
local function get(web, opts)
    opts.net = web.net
    opts.cafile = opts.cafile or "/test/ca.pem"
    opts.allow = opts.allow or any
    opts.max_bytes = opts.max_bytes or 1024 * 1024
    return HttpsGet.get(opts)
end

T.case("parse_url takes https URLs only, without user names or spaces", function()
    T.same(HttpsGet.parse_url("https://api.github.com/repos/a/b?x=1#frag"),
        { host = "api.github.com", port = 443, path = "/repos/a/b?x=1" })
    T.same(HttpsGet.parse_url("https://Example.COM:8443"), { host = "example.com", port = 8443, path = "/" })
    T.same(HttpsGet.parse_url("https://example.com?q"), { host = "example.com", port = 443, path = "/?q" })
    T.falsy(HttpsGet.parse_url("http://github.com/x"))
    T.falsy(HttpsGet.parse_url("ftp://github.com/x"))
    T.falsy(HttpsGet.parse_url("https://user@github.com/x"))
    T.falsy(HttpsGet.parse_url("https://github.com/a b"))
    T.falsy(HttpsGet.parse_url("https://github.com/a\r\nX-Evil: 1"))
    T.falsy(HttpsGet.parse_url("https:///x"))
    T.falsy(HttpsGet.parse_url("https://github.com:0/x"))
    T.falsy(HttpsGet.parse_url("https://[::1]/x"))
    T.falsy(HttpsGet.parse_url("/relative"))
    T.falsy(HttpsGet.parse_url(nil))
end)

T.case("resolve_location: absolute as it is, a path on the same host, nothing else", function()
    local base = { host = "github.com", port = 443 }
    T.eq(HttpsGet.resolve_location(base, "https://x.example/y"), "https://x.example/y")
    T.eq(HttpsGet.resolve_location(base, "/a/b"), "https://github.com/a/b")
    T.eq(HttpsGet.resolve_location({ host = "h", port = 8443 }, "/a"), "https://h:8443/a")
    T.eq(HttpsGet.resolve_location(base, "//cdn.example/a"), "https://cdn.example/a")
    T.eq(HttpsGet.resolve_location(base, "a/b"), nil)
    T.eq(HttpsGet.resolve_location(base, nil), nil)
end)

T.case("a GET sends a generic request over checked TLS and reads the body", function()
    local web = FakeHttps.new{ hosts = { ["api.github.com"] = { routes = {
        ["/x"] = { status = 200, body = "hello", headers = { ["Content-Type"] = "text/plain" } },
    } } } }
    local r = get(web, { url = "https://api.github.com/x", accept = "application/vnd.github+json" })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.body, "hello")
    T.eq(r.bytes, 5)
    T.eq(r.headers["content-type"], "text/plain")
    local req = web.requests[1]
    T.eq(req.method, "GET")
    T.eq(req.path, "/x")
    T.same(req.headers, {
        host = "api.github.com",
        ["user-agent"] = "kobo-draw-updater",
        accept = "application/vnd.github+json",
        ["accept-encoding"] = "identity",
        connection = "close",
    })
    local c = web.connections[1]
    T.eq(c.sni, "api.github.com")
    T.eq(c.port, 443)
    T.eq(c.params.verify, "peer")
    T.eq(c.params.cafile, "/test/ca.pem")
    T.truthy(c.closed, "the connection is closed")
end)

T.case("a chunked body and a body that ends when the connection closes", function()
    local body = string.rep("0123456789", 300)
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = {
        ["/chunked"] = { body = body, chunked = 7 },
        ["/close"] = { body = body, no_length = true },
    } } } }
    local r = get(web, { url = "https://h.test/chunked" })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.body, body)
    r = get(web, { url = "https://h.test/close" })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.body, body)
end)

T.case("redirects are followed only where allow() says yes, at most MAX_REDIRECTS hops", function()
    local web = FakeHttps.new{ hosts = {
        ["github.com"] = { routes = {
            ["/a"] = { status = 302, headers = { Location = "https://cdn.test/file?sig=1" } },
            ["/rel"] = { status = 301, headers = { Location = "/a" } },
            ["/plain"] = { status = 302, headers = { Location = "http://cdn.test/file" } },
            ["/away"] = { status = 302, headers = { Location = "https://evil.test/file" } },
            ["/none"] = { status = 302 },
            ["/loop"] = { status = 302, headers = { Location = "https://github.com/loop" } },
        } },
        ["cdn.test"] = { routes = { ["/file?sig=1"] = { body = "data" } } },
        ["evil.test"] = { routes = { ["/file"] = { body = "evil" } } },
    } }
    local asked = {}
    local function allow(target)
        asked[#asked + 1] = target.host .. target.path
        if target.host == "evil.test" then
            return false, "evil.test is not GitHub"
        end
        return true
    end
    local r = get(web, { url = "https://github.com/a", allow = allow })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.body, "data")
    T.eq(r.url, "https://cdn.test/file?sig=1")
    T.same(asked, { "github.com/a", "cdn.test/file?sig=1" })

    r = get(web, { url = "https://github.com/rel", allow = allow })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.body, "data")

    local before = #web.connections
    r = get(web, { url = "https://github.com/plain", allow = allow })
    T.eq(r.kind, "refused")
    T.eq(r.error, "http is not https")
    T.eq(#web.connections, before + 1, "plain http was never connected to")

    r = get(web, { url = "https://github.com/away", allow = allow })
    T.eq(r.kind, "refused")
    T.eq(r.error, "evil.test is not GitHub")
    for _, c in ipairs(web.connections) do
        T.truthy(c.host ~= "evil.test", "the refused host was connected to")
    end

    r = get(web, { url = "https://github.com/none", allow = allow })
    T.eq(r.kind, "redirects")

    local count = #web.requests
    r = get(web, { url = "https://github.com/loop", allow = allow })
    T.eq(r.kind, "redirects")
    T.eq(r.error, "more than 5 redirects")
    T.eq(#web.requests - count, HttpsGet.MAX_REDIRECTS + 1, "the first request and five hops")
end)

T.case("the first URL goes through allow() too; without allow or max_bytes nothing is fetched", function()
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = { ["/"] = { body = "x" } } } } }
    local r = get(web, { url = "https://h.test/", allow = function() return false, "no" end })
    T.eq(r.kind, "refused")
    T.eq(#web.connections, 0)
    r = HttpsGet.get({ net = web.net, url = "https://h.test/", cafile = "/test/ca.pem", max_bytes = 10 })
    T.eq(r.kind, "bug")
    T.eq(r.error, "HttpsGet.get needs allow and max_bytes")
    r = HttpsGet.get({ net = web.net, url = "https://h.test/", cafile = "/test/ca.pem", allow = any })
    T.eq(r.kind, "bug")
    T.eq(#web.connections, 0)
end)

T.case("the size cap: refused from Content-Length before reading, or once passed", function()
    local big = string.rep("x", 5000)
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = {
        ["/len"] = { body = big },
        ["/chunked"] = { body = big, chunked = 1000 },
        ["/close"] = { body = big, no_length = true },
        ["/fits"] = { body = big },
    } } } }
    local taken = 0
    local sink = function(chunk)
        taken = taken + #chunk
        return true
    end
    local r = get(web, { url = "https://h.test/len", max_bytes = 4999, sink = sink })
    T.eq(r.kind, "too_large")
    T.eq(r.size, 5000)
    T.eq(taken, 0, "nothing was read")
    for _, path in ipairs({ "/chunked", "/close" }) do
        r = get(web, { url = "https://h.test" .. path, max_bytes = 4999, sink = sink })
        T.eq(r.kind, "too_large", path)
        T.truthy(taken < 5000, path .. ": stopped before the end")
    end
    taken = 0
    r = get(web, { url = "https://h.test/fits", max_bytes = 5000, sink = sink })
    T.truthy(r.ok)
    T.eq(r.body, nil, "a sink takes the body")
    T.eq(taken, 5000)
end)

T.case("progress follows the body; a failing sink stops it", function()
    local body = string.rep("y", 40000)
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = { ["/f"] = { body = body } } } } }
    local seen = {}
    local r = get(web, { url = "https://h.test/f", sink = function() return true end,
        progress = function(bytes, total) seen[#seen + 1] = { bytes, total } end })
    T.truthy(r.ok)
    T.eq(#seen, 3, "three blocks of 16 KB at most")
    T.same(seen[#seen], { 40000, 40000 })
    r = get(web, { url = "https://h.test/f", sink = function() return nil, "No space left on device" end })
    T.eq(r.kind, "sink")
    T.eq(r.error, "No space left on device")
end)

T.case("a body cut short, a stalled server and the deadline fail plainly", function()
    local web = FakeHttps.new{ hosts = {
        ["h.test"] = { routes = {
            ["/cut"] = { body = string.rep("z", 3000), cut = 1000 },
            ["/cutchunk"] = { body = string.rep("z", 3000), chunked = 1000, cut = 1500 },
            ["/slow"] = { body = string.rep("z", 100000) },
        } },
        ["stall.test"] = { stall = true, routes = { ["/x"] = { body = string.rep("z", 3000), cut = 10 } } },
    } }
    local r = get(web, { url = "https://h.test/cut" })
    T.eq(r.kind, "lost")
    r = get(web, { url = "https://h.test/cutchunk" })
    T.eq(r.kind, "lost")
    r = get(web, { url = "https://stall.test/x" })
    T.eq(r.kind, "timeout")
    web.tick = 1
    r = get(web, { url = "https://h.test/slow", deadline = 5 })
    T.eq(r.kind, "timeout")
    T.eq(r.error, "took longer than 5 seconds")
end)

T.case("an answer other than 200 comes back as status with its headers", function()
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = {
        ["/limit"] = { status = 403, headers = { ["X-RateLimit-Remaining"] = "0" }, body = "{}" },
    } } } }
    local r = get(web, { url = "https://h.test/limit" })
    T.eq(r.kind, "status")
    T.eq(r.status, 403)
    T.eq(r.headers["x-ratelimit-remaining"], "0")
    r = get(web, { url = "https://h.test/missing" })
    T.eq(r.status, 404)
end)

T.case("an untrusted certificate or another name: refused before anything is sent", function()
    local web = FakeHttps.new{ hosts = {
        ["bad.test"] = { verified = false, routes = { ["/"] = { body = "x" } } },
        ["other.test"] = { san = { "*.elsewhere.test" }, routes = { ["/"] = { body = "x" } } },
        ["shake.test"] = { handshake_error = "certificate verify failed" },
    } }
    local r = get(web, { url = "https://bad.test/" })
    T.eq(r.kind, "cert")
    T.eq(r.error, "unable to get local issuer certificate")
    T.eq(web.connections[1].received, 0)
    T.truthy(web.connections[1].closed)
    r = get(web, { url = "https://other.test/" })
    T.eq(r.kind, "hostname")
    T.eq(web.connections[2].received, 0)
    r = get(web, { url = "https://shake.test/" })
    T.eq(r.kind, "cert")
    T.eq(#web.requests, 0)
end)

T.case("no LuaSec, no CA bundle, an unknown host and a refused connection", function()
    local web = FakeHttps.new{ hosts = { ["down.test"] = { connect_error = "connection refused" } } }
    local opts = { url = "https://down.test/", allow = any, max_bytes = 10 }
    opts.net = { socket = web.net.socket }
    T.eq(HttpsGet.get(opts).kind, "no_tls")
    local VerifiedTls = require("kobodraw.verified_tls")
    local saved = VerifiedTls.CA_PATHS
    VerifiedTls.CA_PATHS = { "/nonexistent/ca.pem" }
    opts.net = web.net
    local r = HttpsGet.get(opts)
    VerifiedTls.CA_PATHS = saved
    T.eq(r.kind, "no_ca")
    T.eq(#web.connections, 0)
    T.eq(get(web, { url = "https://nowhere.test/" }).kind, "resolve")
    T.eq(get(web, { url = "https://down.test/" }).kind, "connect")
end)

T.case("a reply that is not HTTP, a bad chunk and too many headers are bad_reply", function()
    local many = {}
    for i = 1, 120 do
        many["X-H" .. i] = "v"
    end
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = {
        ["/junk"] = { raw = "SSH-2.0-OpenSSH\r\n\r\n" },
        ["/chunk"] = { raw = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\nabc\r\n0\r\n\r\n" },
        ["/headers"] = { headers = many, body = "x" },
        ["/length"] = { raw = "HTTP/1.1 200 OK\r\nContent-Length: -5\r\n\r\n" },
    } } } }
    for _, path in ipairs({ "/junk", "/chunk", "/headers", "/length" }) do
        T.eq(get(web, { url = "https://h.test" .. path }).kind, "bad_reply", path)
    end
end)
