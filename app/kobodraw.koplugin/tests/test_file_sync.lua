local T = require("helper")
local Fakes = require("fakes")
local FileSync = require("kobodraw.file_sync")
local SyncClient = require("kobodraw.sync")
local codec = require("kobodraw.jsoncodec")

local A = string.rep("aa", 20)
local B = string.rep("bb", 20)

-- A store holding pictures in memory: files[note][file] = bytes.
local function mem_store(files, notes)
    local s = { files = files, writes = 0 }
    function s:has_file(n, f) return self.files[n] ~= nil and self.files[n][f] ~= nil end
    function s:read_file(n, f)
        local d = self.files[n] and self.files[n][f]
        return d, d and "image/png"
    end
    function s:write_file(n, f, data)
        local ImageFiles = require("kobodraw.image_files")
        local mime, why = ImageFiles.check(data)
        if not mime then return nil, why end
        self.files[n] = self.files[n] or {}
        self.files[n][f] = data
        self.writes = self.writes + 1
        return mime
    end
    function s:exists(n) return notes[n] == true end
    return s
end

-- A sync client stand-in with what FileSync uses, on the fake socket.
local function fake_sync(store, opts)
    opts = opts or {}
    local sock, conn = Fakes.socket()
    local t = 0
    local sync = {
        state = "ready",
        busy = function() return opts.busy == true end,
        net = { socket = sock, ssl = Fakes.ssl() },
        ip = "10.0.0.2", port = 8788, host = "10.0.0.2",
        macs = Fakes.macs(),
        now = function() return t end,
        store = store,
        log = function() end,
        live_note = function() return nil end,
        read_image = SyncClient.read_image,
        unknown_certificate = SyncClient.unknown_certificate,
        denied = 0,
    }
    function sync:_block(reason) self.blocked = reason; self.state = "blocked" end
    function sync:_on_denied() self.denied = self.denied + 1 end
    local files = FileSync.new(sync)
    files.supported = true
    return files, conn, function(dt) t = t + dt end, sync
end

local function lines(sent)
    local out = {}
    for line in sent:gmatch("([^\n]*)\n") do
        local msg = codec.decode(line)
        if type(msg) == "table" then out[#out + 1] = msg end
    end
    return out
end

T.case("pictures the hub lacks are uploaded with the token, header then bytes", function()
    local png = Fakes.png(3, 2, "rest")
    local store = mem_store({ n1 = { [A] = png } }, { n1 = true })
    local files, conn = fake_sync(store)
    files:on_welcome({ { note = "n1", file = A }, { note = "n1", file = B } }, true)
    T.eq(files:pending(), 1)
    conn.inbox = '{"t":"file_stored","note":"n1","file":"' .. A .. '"}\n'
    T.truthy(files:step(0))
    local nl = conn.sent:find("\n", 1, true)
    local head = codec.decode(conn.sent:sub(1, nl - 1))
    T.eq(head.t, "put_file")
    T.eq(head.file, A)
    T.eq(head.size, #png)
    T.eq(head.type, "image/png")
    T.eq(head.token, Fakes.TOKEN)
    T.eq(conn.sent:sub(nl + 1), png)
    T.eq(files:pending(), 0)
    T.truthy(conn.closed)
end)

T.case("missing pictures are downloaded, stored and announced", function()
    local png = Fakes.png(5, 5)
    local store = mem_store({}, { n1 = true })
    local files, conn = fake_sync(store)
    local got = {}
    files.on_file = function(n, f) got[#got + 1] = n .. "/" .. f end
    files:on_welcome(nil, true)
    files:want("n1", { A })
    conn.inbox = codec.encode({ t = "image", note = "n1", file = A, type = "image/png", size = #png, w = 5, h = 5 })
        .. "\n" .. png
    files:step(0)
    T.eq(lines(conn.sent)[1].t, "get_file")
    T.eq(lines(conn.sent)[1].token, Fakes.TOKEN)
    T.eq(store.files.n1[A], png)
    T.eq(got[1], "n1/" .. A)
    -- Known now: asking again queues nothing.
    files:download("n1", A)
    T.eq(files:pending(), 0)
    -- Nor does a note whose id leaves the notes folder.
    files:download("../n1", A)
    T.eq(files:pending(), 0)
end)

T.case("bytes that are not a picture are refused and not asked for again", function()
    local store = mem_store({}, { n1 = true })
    local files, conn = fake_sync(store)
    files:download("n1", A)
    conn.inbox = codec.encode({ t = "image", note = "n1", file = A, type = "image/png", size = 4 }) .. "\nevil"
    files:step(0)
    T.eq(store.writes, 0)
    files:download("n1", A)
    T.eq(files:pending(), 0)
    -- A new connection tries again.
    files:on_welcome(nil, true)
    files:want("n1", { A })
    T.eq(files:pending(), 1)
end)

T.case("a lost connection retries later, transfers wait for the pen", function()
    local png = Fakes.png(5, 5)
    local store = mem_store({ n1 = { [A] = png } }, { n1 = true })
    local files, conn, _, sync = fake_sync(store)
    files:upload("n1", A)
    conn.inbox = ""
    T.truthy(files:step(0))
    T.eq(files:pending(), 1)
    T.falsy(files:step(1))
    T.truthy(files.next_try > 1)
    files.next_try = 0
    sync.busy = function() return true end
    T.falsy(files:step(10))
    sync.busy = function() return false end
    files.hold = function() return true end
    T.falsy(files:step(10))
end)

T.case("a hub from before pictures never gets a files request", function()
    local store = mem_store({ n1 = { [A] = Fakes.png(1, 1) } }, { n1 = true })
    local files, conn = fake_sync(store)
    files:on_welcome({ { note = "n1", file = A } }, nil)
    files:want("n1", { B })
    T.falsy(files:step(0))
    T.eq(conn.sent, "")
    T.eq(files:pending(), 0)
end)

T.case("bad file ids and unknown notes are never queued", function()
    local store = mem_store({}, { n1 = true })
    local files = fake_sync(store)
    files:download("n1", "../../etc/passwd")
    files:on_line({ t = "file", note = "other", file = A })
    T.eq(files:pending(), 0)
    files:on_line({ t = "file", note = "n1", file = A })
    T.eq(files:pending(), 1)
end)

T.case("the sync client queues uploads from the welcome and need_file lines", function()
    local sock, conn = Fakes.socket()
    local t = 0
    local store = mem_store({ n1 = { [A] = Fakes.png(1, 1), [B] = Fakes.png(1, 1) } }, { n1 = true })
    store.list = function() return {} end
    local c = SyncClient.new{ socket = sock, ssl = Fakes.ssl(), macs = Fakes.macs(),
        now = function() return t end, store = store, busy = function() return true end }
    c:set_address("10.0.0.2", 8788)
    c:resolve_host()
    c:start()
    for _ = 1, 3 do t = t + 0.01; c:waitEvent() end
    conn.inbox = '{"t":"welcome","proto":3,"known":[],"files":true,"need":[{"note":"n1","file":"' .. A .. '"}]}\n'
    t = t + 0.01; c:waitEvent()
    T.eq(c.state, "ready")
    T.eq(c.files:pending(), 1)
    conn.inbox = '{"t":"need_file","note":"n1","file":"' .. B .. '"}\n'
    t = t + 0.01; c:waitEvent()
    T.eq(c.files:pending(), 2)
    conn.sent = ""
    T.truthy(c:send_raw('{"t":"background","note":"n1","taken":true,"rev":1794390000123}\n'))
    t = t + 0.01; c:waitEvent()
    T.truthy(conn.sent:find('"rev":1794390000123}', 1, true))
    c:stop()
    T.eq(c.files:pending(), 0)
end)
