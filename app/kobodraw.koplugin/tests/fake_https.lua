--[[
Scripted HTTPS servers behind fake LuaSocket and LuaSec modules, for the
update's tests (test_https_get.lua, test_updater.lua, smoke_update.lua).
The client talks to them through net = { socket, ssl } exactly as to the
real ones.

  local web = FakeHttps.new{ hosts = {
      ["api.github.com"] = { routes = { ["/x"] = { status = 200, body = "{}" } } },
  } }
  HttpsGet.get{ net = web.net, url = "https://api.github.com/x", cafile = "ca" }
  web.requests      -- every request: { host, port, path, headers, raw }
  web.on_request    -- set to a function(request) to hear of each one
  web.connections   -- every connection: { host, port, sni, received
                       (bytes the client sent), closed }

A host takes (all optional):
  routes[path]      a response, or function(request) returning one
  handler(request)  for paths without a route (default 404)
  verified, verify_errors   what getpeerverification returns
  san               the certificate's DNS names (default the host)
  handshake_error, connect_error
  stall             receive times out once the response is used up,
                    instead of reporting the connection closed

A response: status (200), reason, headers ({ name = value }), body (""),
chunked (true, or a chunk size), no_length (no Content-Length, the body
ends when the connection closes), cut (bytes of the body sent before the
connection breaks), raw (the whole response as it is).
]]

local FakeHttps = {}

local REASONS = { [200] = "OK", [301] = "Moved Permanently", [302] = "Found", [403] = "Forbidden",
    [404] = "Not Found", [429] = "Too Many Requests", [500] = "Internal Server Error" }

local function build_response(resp)
    if resp.raw then
        return resp.raw
    end
    local status = resp.status or 200
    local body = resp.body or ""
    local lines = { "HTTP/1.1 " .. status .. " " .. (resp.reason or REASONS[status] or "Status") }
    local headers = resp.headers or {}
    for name, value in pairs(headers) do
        lines[#lines + 1] = name .. ": " .. value
    end
    local payload = body
    if resp.chunked then
        lines[#lines + 1] = "Transfer-Encoding: chunked"
        local size = type(resp.chunked) == "number" and resp.chunked or 1000
        local parts = {}
        for i = 1, #body, size do
            local piece = body:sub(i, i + size - 1)
            parts[#parts + 1] = string.format("%x\r\n%s\r\n", #piece, piece)
        end
        parts[#parts + 1] = "0\r\n\r\n"
        payload = table.concat(parts)
    elseif not resp.no_length and not headers["Content-Length"] then
        lines[#lines + 1] = "Content-Length: " .. #body
    end
    lines[#lines + 1] = "Connection: close"
    local head = table.concat(lines, "\r\n") .. "\r\n\r\n"
    if resp.cut then
        payload = payload:sub(1, resp.cut)
    end
    return head .. payload
end

local function parse_request(raw)
    local head = raw:match("^(.-)\r\n\r\n")
    local first, rest = head:match("^([^\r\n]*)\r?\n?(.*)$")
    local method, path = first:match("^(%S+) (%S+) HTTP/1%.1$")
    local headers = {}
    for line in (rest .. "\r\n"):gmatch("(.-)\r\n") do
        local name, value = line:match("^([^:]+):%s*(.*)$")
        if name then
            headers[name:lower()] = value
        end
    end
    return { method = method, path = path, headers = headers, raw = raw }
end

function FakeHttps.new(opts)
    opts = opts or {}
    local web = {
        hosts = opts.hosts or {},
        requests = {},
        connections = {},
        clock = 0,
        -- Seconds the clock moves on every receive.
        tick = opts.tick or 0,
    }
    local by_ip = {}
    local n = 0
    for host, h in pairs(web.hosts) do
        n = n + 1
        h.ip = h.ip or ("192.0.2." .. n)
        by_ip[h.ip] = host
    end

    local socket = { dns = {} }
    function socket.dns.toip(host)
        local h = web.hosts[host]
        if not h then
            return nil, "host not found"
        end
        return h.ip
    end
    function socket.gettime()
        return web.clock
    end
    function socket.tcp()
        local conn = { received = 0, sent = "", out = "", closed = false, timeouts = {} }
        local tcp = {}
        function tcp:settimeout(t)
            conn.timeouts[#conn.timeouts + 1] = t
            return 1
        end
        function tcp:connect(ip, port)
            local host = by_ip[ip]
            conn.host, conn.port = host, port
            web.connections[#web.connections + 1] = conn
            local h = host and web.hosts[host]
            if not h then
                return nil, "connection refused"
            end
            if h.connect_error then
                return nil, h.connect_error
            end
            conn.h = h
            return 1
        end
        function tcp:setoption()
            return 1
        end
        function tcp:close()
            conn.closed = true
            return 1
        end
        tcp.conn = conn
        return tcp
    end

    local function respond(conn)
        local req = parse_request(conn.sent)
        req.host, req.port = conn.host, conn.port
        web.requests[#web.requests + 1] = req
        if web.on_request then
            web.on_request(req)
        end
        local h = conn.h
        local route = h.routes and h.routes[req.path]
        local resp
        if type(route) == "function" then
            resp = route(req)
        elseif route then
            resp = route
        elseif h.handler then
            resp = h.handler(req)
        else
            resp = { status = 404, body = "not found" }
        end
        conn.out = build_response(resp)
    end

    local ssl = {}
    function ssl.wrap(tcp, params)
        local conn = tcp.conn
        conn.params = params
        local tls = {}
        function tls:sni(name)
            conn.sni = name
        end
        function tls:settimeout(t)
            conn.timeouts[#conn.timeouts + 1] = t
            return 1
        end
        function tls:dohandshake()
            if conn.h.handshake_error then
                return nil, conn.h.handshake_error
            end
            conn.handshaken = true
            return true
        end
        function tls:getpeerverification()
            if conn.h.verified == false then
                return false, conn.h.verify_errors or { [0] = { "unable to get local issuer certificate" } }
            end
            return true
        end
        function tls:getpeercertificate()
            return {
                extensions = function()
                    return { ["2.5.29.17"] = { dNSName = conn.h.san or { conn.host } } }
                end,
            }
        end
        function tls:send(data, i, j)
            data = data:sub(i or 1, j or -1)
            conn.received = conn.received + #data
            conn.sent = conn.sent .. data
            if not conn.answered and conn.sent:find("\r\n\r\n", 1, true) then
                conn.answered = true
                respond(conn)
            end
            return #data
        end
        function tls:receive(pattern)
            web.clock = web.clock + web.tick
            local out = conn.out
            local ended = conn.h.stall and "timeout" or "closed"
            if pattern == "*l" then
                local i = out:find("\n", 1, true)
                if not i then
                    conn.out = ""
                    return nil, ended, out
                end
                conn.out = out:sub(i + 1)
                return (out:sub(1, i - 1):gsub("\r$", ""))
            end
            assert(type(pattern) == "number", "the client reads lines or sizes")
            if #out >= pattern then
                conn.out = out:sub(pattern + 1)
                return out:sub(1, pattern)
            end
            conn.out = ""
            return nil, ended, out
        end
        function tls:close()
            conn.closed = true
            return 1
        end
        return tls
    end

    web.net = { socket = socket, ssl = ssl }
    return web
end

return FakeHttps
