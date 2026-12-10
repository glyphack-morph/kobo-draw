local T = require("helper")
local Updater = require("kobodraw.updater")
local FakeFs = require("fake_fs")
local FakeHttps = require("fake_https")
local codec = require("kobodraw.jsoncodec")

local tests_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]+$")
-- KOReader's own sha2.lua from the read only KOReader checkout, as the
-- plugin loads it on the device (ffi/sha2).
local SHA2_PATH = tests_dir .. "/../../../vendor/koreader/base/ffi/sha2.lua"

local function sha2()
    local f = io.open(SHA2_PATH, "rb")
    if not f then
        error("KOReader's ffi/sha2.lua is missing at " .. SHA2_PATH .. "; clone KOReader into vendor/koreader to run this check")
    end
    f:close()
    package.preload["ffi/sha2"] = package.preload["ffi/sha2"] or function() return dofile(SHA2_PATH) end
    return require("ffi/sha2")
end

local ROOT = "/mnt/onboard/.adds/koreader"
local PLUGIN = ROOT .. "/plugins/kobodraw.koplugin"
local WORK = ROOT .. "/kobodraw-update"
local META = 'local _ = require("gettext")\nreturn {\n    name = "kobodraw",\n    fullname = _("Draw"),\n}\n'
local API_PATH = "/repos/glyphack-morph/kobo-draw/releases/latest"
local ASSETS = "/github-production-release-asset/1/"

-- The files of a release zip of `version`.
local function release_files(version)
    return {
        { path = "kobodraw.koplugin/", mode = "directory" },
        { path = "kobodraw.koplugin/main.lua", data = "-- main " .. version },
        { path = "kobodraw.koplugin/_meta.lua", data = META },
        { path = "kobodraw.koplugin/version.lua", data = '-- Stamped by the release workflow.\nreturn "' .. version .. '"\n' },
        { path = "kobodraw.koplugin/icons/", mode = "directory" },
        { path = "kobodraw.koplugin/icons/pen.svg", data = "<svg " .. version .. "/>" },
    }
end

-- A file system with the plugin of `version` installed (nil: a
-- development build).
local function installed(version)
    local fs = FakeFs.new()
    fs:add_file(PLUGIN .. "/main.lua", "-- main installed")
    fs:add_file(PLUGIN .. "/_meta.lua", META)
    fs:add_file(PLUGIN .. "/version.lua", version and ('return "' .. version .. '"\n') or "-- a checkout\nreturn nil\n")
    fs:add_file(PLUGIN .. "/icons/pen.svg", "<svg installed/>")
    return fs
end

--[[
GitHub as fake servers: the API's latest release, github.com's asset
links redirecting to release-assets.githubusercontent.com, which serves
the files. opts: tag, zip (bytes), sum (the checksum file; false: none in
the release), no_zip, api (the API's response), zip_resp (the response
for the zip), release (changes to the JSON). Returns the fake web, with
the zip as web.zip.
]]
local function github(opts)
    opts = opts or {}
    local tag = opts.tag or "v0.10.0"
    local zip = opts.zip or FakeFs.zip(release_files(tag))
    local sum = opts.sum
    if sum == nil then
        sum = sha2().sha256(zip) .. "  kobodraw.koplugin.zip\n"
    end
    local link = "https://github.com/glyphack-morph/kobo-draw/releases/download/" .. tag .. "/"
    local assets = {
        { name = "kobodraw-hub-macos.zip", size = 7000000, browser_download_url = link .. "kobodraw-hub-macos.zip" },
    }
    if not opts.no_zip then
        assets[#assets + 1] = { name = "kobodraw.koplugin.zip", size = #zip, browser_download_url = link .. "kobodraw.koplugin.zip" }
    end
    if sum then
        assets[#assets + 1] = { name = "kobodraw.koplugin.zip.sha256", size = #sum, browser_download_url = link .. "kobodraw.koplugin.zip.sha256" }
    end
    local release = { tag_name = tag, name = tag, draft = false, body = "What changed", assets = assets }
    for k, v in pairs(opts.release or {}) do
        release[k] = v
    end
    local web = FakeHttps.new{ hosts = {
        ["api.github.com"] = { routes = {
            [API_PATH] = opts.api or { body = codec.encode(release), headers = { ["Content-Type"] = "application/json" } },
        } },
        ["github.com"] = { handler = function(req)
            local name = req.path:sub(1, #link - 18) == link:sub(19) and req.path:sub(#link - 17)
            if name then
                return { status = 302, headers = { Location = "https://release-assets.githubusercontent.com" .. ASSETS .. name .. "?sp=r&sig=abc" } }
            end
            return { status = 404 }
        end },
        ["release-assets.githubusercontent.com"] = { routes = {
            [ASSETS .. "kobodraw.koplugin.zip?sp=r&sig=abc"] = opts.zip_resp or { body = zip },
            [ASSETS .. "kobodraw.koplugin.zip.sha256?sp=r&sig=abc"] = { body = sum or "" },
        } },
    } }
    web.zip = zip
    return web
end

local function context(fs, web)
    return {
        net = web.net,
        fs = fs,
        sha256 = function() return sha2().sha256() end,
        unpack = FakeFs.unpacker(fs),
        plugin_dir = PLUGIN,
        cafile = "/test/ca.pem",
    }
end

-- Checks and installs; returns the install result (or the check's
-- failure) and the check.
local function update(fs, web, progress)
    local ctx = context(fs, web)
    local check = Updater.check(ctx)
    if not check.ok then
        return check
    end
    return Updater.install(ctx, check.release, progress), check
end

local INSTALLED = nil
local function remember(fs)
    INSTALLED = fs:listing(PLUGIN)
    return INSTALLED
end

local function unchanged(fs, label)
    T.eq(fs:listing(PLUGIN), INSTALLED, (label or "") .. ": the installed plugin changed")
    T.eq(fs.mode(WORK), nil, (label or "") .. ": the work folder stayed")
end

T.case("versions compare by their numbers: v0.10.0 is newer than v0.9.0", function()
    T.eq(Updater.compare("v0.10.0", "v0.9.0"), 1)
    T.eq(Updater.compare("v0.9.0", "v0.10.0"), -1)
    T.eq(Updater.compare("v0.9.0", "v0.9.0"), 0)
    T.eq(Updater.compare("v1.0", "v1.0.0"), 0)
    T.eq(Updater.compare("0.9.1", "v0.9.0"), 1)
    T.eq(Updater.compare("v2.0.0", "v10.0.0"), -1)
    T.eq(Updater.compare("v1.0.0-rc1", "v1.0.0"), -1)
    T.eq(Updater.compare("v1.0.0-rc.2", "v1.0.0-rc.10"), -1)
    T.eq(Updater.compare("v1.0.1-rc1", "v1.0.0"), 1)
    T.eq(Updater.compare(nil, "v1.0.0"), nil)
    T.eq(Updater.compare("main", "v1.0.0"), nil)
    T.eq(Updater.compare("v1..0", "v1.0.0"), nil)
    T.eq(Updater.compare("v1.0.", "v1.0.0"), nil)
    T.eq(Updater.compare("v1.0.0 beta", "v1.0.0"), nil)
end)

T.case("read_stamp reads the release workflow's stamp; return nil is a development build", function()
    T.eq(Updater.read_stamp('-- Stamped by the release workflow.\nreturn "v0.10.0"\n'), "v0.10.0")
    T.eq(Updater.read_stamp('return "v0.10.0"'), "v0.10.0")
    T.eq(Updater.read_stamp("-- a checkout\nreturn nil\n"), nil)
    T.eq(Updater.read_stamp('-- return "v9.9.9"\nreturn nil\n'), nil)
    T.eq(Updater.read_stamp('return "v1 && rm"'), nil)
    T.eq(Updater.read_stamp('return ""'), nil)
    T.eq(Updater.read_stamp(nil), nil)
    -- The file in the source tree.
    local f = assert(io.open(tests_dir .. "/../version.lua", "rb"))
    local text = f:read("*a")
    f:close()
    T.eq(Updater.read_stamp(text), nil, "a checkout is a development build")
end)

T.case("allowed_url: https on GitHub's hosts and port 443 only", function()
    for _, url in ipairs({
        "https://api.github.com/repos/glyphack-morph/kobo-draw/releases/latest",
        "https://github.com/glyphack-morph/kobo-draw/releases/download/v1.0.0/kobodraw.koplugin.zip",
        "https://objects.githubusercontent.com/github-production-release-asset-2e65be/1?X=1",
        "https://release-assets.githubusercontent.com/github-production-release-asset/1/x?sp=r",
        "https://GitHub.com:443/x",
    }) do
        T.truthy(Updater.allowed_url(url), url)
    end
    for _, url in ipairs({
        "http://github.com/x",
        "https://github.com.evil.test/x",
        "https://evil.test/github.com",
        "https://raw.githubusercontent.com/x",
        "https://github.com:8443/x",
        "https://user@github.com/x",
        "file:///etc/passwd",
    }) do
        T.falsy(Updater.allowed_url(url), url)
    end
end)

T.case("parse_release finds the zip and its checksum, and says what is missing", function()
    local link = "https://github.com/glyphack-morph/kobo-draw/releases/download/v0.10.0/"
    local function doc(assets, extra)
        local d = { tag_name = "v0.10.0", assets = assets }
        for k, v in pairs(extra or {}) do
            d[k] = v
        end
        return codec.encode(d)
    end
    local zip = { name = "kobodraw.koplugin.zip", size = 282119, browser_download_url = link .. "kobodraw.koplugin.zip" }
    local sum = { name = "kobodraw.koplugin.zip.sha256", size = 89, browser_download_url = link .. "kobodraw.koplugin.zip.sha256" }
    local r = Updater.parse_release(doc({ sum, zip }))
    T.same(r, { tag = "v0.10.0", zip = { url = zip.browser_download_url, size = 282119 },
        sum = { url = sum.browser_download_url, size = 89 } })
    local _, kind, detail, tag = Updater.parse_release(doc({ sum }))
    T.eq(kind, "no_zip")
    T.eq(detail, "kobodraw.koplugin.zip")
    T.eq(tag, "v0.10.0")
    _, kind = Updater.parse_release(doc({ zip }))
    T.eq(kind, "no_checksum")
    _, kind = Updater.parse_release(doc({}))
    T.eq(kind, "no_zip")
    _, kind = Updater.parse_release(doc({ zip, sum }, { tag_name = codec.null }))
    T.eq(kind, "no_tag")
    _, kind = Updater.parse_release(doc({ zip, sum }, { tag_name = "v1; rm -rf" }))
    T.eq(kind, "no_tag")
    local off = { name = "kobodraw.koplugin.zip", size = 1, browser_download_url = "https://evil.test/kobodraw.koplugin.zip" }
    _, kind, detail = Updater.parse_release(doc({ off, sum }))
    T.eq(kind, "bad_url")
    T.eq(detail, "evil.test is not GitHub")
    local huge = { name = "kobodraw.koplugin.zip", size = Updater.MAX_ZIP_BYTES + 1, browser_download_url = zip.browser_download_url }
    _, kind = Updater.parse_release(doc({ huge, sum }))
    T.eq(kind, "too_large")
    _, kind = Updater.parse_release("<html>rate limited</html>")
    T.eq(kind, "bad_json")
    _, kind = Updater.parse_release("[1, 2]")
    T.eq(kind, "no_tag")
    _, kind = Updater.parse_release(nil)
    T.eq(kind, "bad_json")
end)

T.case("parse_checksum: sha256sum and shasum lines, or the hex alone", function()
    local hex = string.rep("ab", 32)
    T.eq(Updater.parse_checksum(hex .. "  kobodraw.koplugin.zip\n"), hex)
    T.eq(Updater.parse_checksum(hex:upper() .. " *kobodraw.koplugin.zip"), hex)
    T.eq(Updater.parse_checksum(hex .. "\n"), hex)
    T.eq(Updater.parse_checksum(hex .. "  other.zip\n"), nil)
    T.eq(Updater.parse_checksum(string.rep("ab", 31) .. "  kobodraw.koplugin.zip"), nil)
    T.eq(Updater.parse_checksum("Not Found"), nil)
    T.eq(Updater.parse_checksum(""), nil)
end)

T.case("check_entries: files and folders inside kobodraw.koplugin only", function()
    local function check(entries)
        local ok, why = Updater.check_entries(entries)
        return ok and "ok" or why
    end
    T.eq(check({ { path = "kobodraw.koplugin/", mode = "directory" },
        { path = "kobodraw.koplugin/main.lua", mode = "file", size = 10 } }), "ok")
    T.eq(check({}), "the archive is empty")
    T.eq(check({ { path = "../kobodraw.koplugin/main.lua", mode = "file" } }), "a path that leaves its folder: ../kobodraw.koplugin/main.lua")
    T.eq(check({ { path = "kobodraw.koplugin/../../x", mode = "file" } }), "a path that leaves its folder: kobodraw.koplugin/../../x")
    T.eq(check({ { path = "kobodraw.koplugin//x", mode = "file" } }), "a path that leaves its folder: kobodraw.koplugin//x")
    T.eq(check({ { path = "/etc/passwd", mode = "file" } }), "an absolute path: /etc/passwd")
    T.eq(check({ { path = "other.koplugin/main.lua", mode = "file" } }), "a file outside kobodraw.koplugin: other.koplugin/main.lua")
    T.eq(check({ { path = "__MACOSX/x", mode = "file" } }), "a file outside kobodraw.koplugin: __MACOSX/x")
    T.eq(check({ { path = "kobodraw.koplugin/link", mode = "link" } }), "not a file or folder (link): kobodraw.koplugin/link")
    T.eq(check({ { path = "kobodraw.koplugin\\x", mode = "file" } }), "an entry with a bad name")
    T.eq(check({ { path = "kobodraw.koplugin/a", mode = "file" }, { path = "kobodraw.koplugin/a", mode = "file" } }),
        "an entry twice: kobodraw.koplugin/a")
    T.eq(check({ { path = "kobodraw.koplugin/big", mode = "file", size = Updater.MAX_UNPACKED_BYTES + 1 } }),
        "it unpacks to more than " .. Updater.MAX_UNPACKED_BYTES .. " bytes")
end)

T.case("paths: the work folder sits next to the plugins folder; elsewhere is refused", function()
    local p = Updater.paths("plugins/kobodraw.koplugin", "/mnt/onboard/.adds/koreader")
    T.same(p, {
        plugin = PLUGIN,
        plugins = ROOT .. "/plugins",
        work = WORK,
        download = WORK .. "/kobodraw.koplugin.zip",
        unpacked = WORK .. "/unpacked",
        new = WORK .. "/unpacked/kobodraw.koplugin",
        old = WORK .. "/old",
    })
    T.eq(Updater.paths("./plugins/kobodraw.koplugin/", ROOT .. "/").plugin, PLUGIN)
    T.eq(Updater.paths(PLUGIN, nil).work, WORK)
    T.falsy(Updater.paths("/home/me/kobo-draw/app/kobodraw.koplugin"), "a source checkout")
    T.falsy(Updater.paths(ROOT .. "/plugins/kobodraw"), "not a .koplugin folder")
    T.falsy(Updater.paths("plugins/kobodraw.koplugin", nil), "relative without a working folder")
    T.falsy(Updater.paths(nil))
end)

T.case("rate limits: Retry-After, else X-RateLimit-Reset against the answer's Date", function()
    T.eq(Updater.http_date("Thu, 10 Dec 2026 13:12:00 GMT"), 1796908320)
    T.eq(Updater.http_date("Thu, 01 Jan 1970 00:00:00 GMT"), 0)
    T.eq(Updater.http_date("Tue, 29 Feb 2028 23:59:59 GMT"), 1835481599)
    T.eq(Updater.http_date("yesterday"), nil)
    T.eq(Updater.rate_limit_wait({ ["retry-after"] = "120" }), 120)
    T.eq(Updater.rate_limit_wait({ ["x-ratelimit-reset"] = "1796909220", date = "Thu, 10 Dec 2026 13:12:00 GMT" }), 900)
    T.eq(Updater.rate_limit_wait({ ["x-ratelimit-reset"] = "1796909220" }), nil)
    T.eq(Updater.rate_limit_wait(nil), nil)
end)

T.case("check: the installed and the latest version and how they relate", function()
    local cases = {
        { "v0.9.0", "older" }, { "v0.10.0", "same" }, { "v0.11.0", "newer" }, { nil, "unknown" }, { "nightly", "unknown" },
    }
    for _, c in ipairs(cases) do
        local fs = installed(c[1])
        local web = github()
        local r = Updater.check(context(fs, web))
        T.truthy(r.ok, tostring(r.kind))
        T.eq(r.installed, c[1], tostring(c[1]))
        T.eq(r.relation, c[2], tostring(c[1]))
        T.eq(r.release.tag, "v0.10.0")
        T.eq(#web.requests, 1, "only the API was asked")
        T.eq(web.requests[1].path, API_PATH)
        T.eq(web.requests[1].headers["user-agent"], "kobo-draw-updater")
        T.eq(web.requests[1].headers.accept, "application/vnd.github+json")
        T.eq(fs.mode(WORK), nil, "a check writes nothing")
    end
end)

T.case("check failures: rate limit, no release, an answer that is not JSON, a refused certificate", function()
    local fs = installed("v0.9.0")
    local web = github({ api = { status = 403, headers = { ["X-RateLimit-Remaining"] = "0",
        ["X-RateLimit-Reset"] = "1796909220", Date = "Thu, 10 Dec 2026 13:12:00 GMT" }, body = "{}" } })
    local r = Updater.check(context(fs, web))
    T.eq(r.kind, "rate_limited")
    T.eq(r.wait, 900)
    T.eq(r.stage, "check")
    r = Updater.check(context(fs, github({ api = { status = 429, headers = { ["Retry-After"] = "60" } } })))
    T.eq(r.kind, "rate_limited")
    T.eq(r.wait, 60)
    r = Updater.check(context(fs, github({ api = { status = 403, body = "{}" } })))
    T.eq(r.kind, "status")
    T.eq(r.status, 403)
    r = Updater.check(context(fs, github({ api = { status = 404, body = "{}" } })))
    T.eq(r.kind, "no_release")
    r = Updater.check(context(fs, github({ api = { body = "<html></html>" } })))
    T.eq(r.kind, "bad_json")
    r = Updater.check(context(fs, github({ sum = false })))
    T.eq(r.kind, "no_checksum")
    T.eq(r.tag, "v0.10.0")
    r = Updater.check(context(fs, github({ no_zip = true })))
    T.eq(r.kind, "no_zip")
    web = github()
    web.hosts["api.github.com"].verified = false
    r = Updater.check(context(fs, web))
    T.eq(r.kind, "cert")
    T.eq(#web.requests, 0, "nothing was sent")
    local ctx = context(fs, github())
    ctx.plugin_dir = "/home/me/kobo-draw/app/kobodraw.koplugin"
    r = Updater.check(ctx)
    T.eq(r.kind, "not_plugins")
end)

T.case("install: checksum, then the zip through the redirect, checked, unpacked, swapped, cleaned up", function()
    local fs = installed("v0.9.0")
    local web = github()
    local seen = {}
    local r, check = update(fs, web, function(bytes, total) seen[#seen + 1] = { bytes, total } end)
    T.truthy(r.ok, tostring(r.kind) .. " " .. tostring(r.error))
    T.eq(check.relation, "older")
    T.eq(r.tag, "v0.10.0")
    T.eq(r.leftover, nil)
    local paths = {}
    for _, req in ipairs(web.requests) do
        paths[#paths + 1] = req.host .. req.path
        T.eq(req.headers["user-agent"], "kobo-draw-updater")
        T.eq(req.headers.authorization, nil)
        T.eq(req.headers.cookie, nil)
    end
    T.same(paths, {
        "api.github.com" .. API_PATH,
        "github.com/glyphack-morph/kobo-draw/releases/download/v0.10.0/kobodraw.koplugin.zip.sha256",
        "release-assets.githubusercontent.com" .. ASSETS .. "kobodraw.koplugin.zip.sha256?sp=r&sig=abc",
        "github.com/glyphack-morph/kobo-draw/releases/download/v0.10.0/kobodraw.koplugin.zip",
        "release-assets.githubusercontent.com" .. ASSETS .. "kobodraw.koplugin.zip?sp=r&sig=abc",
    })
    T.eq(fs:listing(PLUGIN), table.concat({
        "_meta.lua=" .. META,
        "icons/",
        "icons/pen.svg=<svg v0.10.0/>",
        "main.lua=-- main v0.10.0",
        'version.lua=-- Stamped by the release workflow.\nreturn "v0.10.0"\n',
    }, "\n"))
    T.eq(fs.mode(WORK), nil, "the work folder and the old plugin are gone")
    T.eq(fs.synced, 1, "written to storage before the swap")
    T.truthy(#seen >= 1)
    T.eq(seen[#seen][1], seen[#seen][2])
    -- Checked again, it is the latest now.
    T.eq(Updater.check(context(fs, github())).relation, "same")
end)

T.case("leftovers of an interrupted update are deleted first, at the next update", function()
    local fs = installed("v0.9.0")
    fs:add_file(WORK .. "/kobodraw.koplugin.zip", "half a zip")
    fs:add_file(WORK .. "/unpacked/kobodraw.koplugin/main.lua", "-- half")
    fs:add_file(WORK .. "/old/main.lua", "-- an old plugin")
    local r = update(fs, github())
    T.truthy(r.ok, tostring(r.kind))
    T.eq(fs.mode(WORK), nil)
    T.eq(fs.read(PLUGIN .. "/main.lua"), "-- main v0.10.0")
    -- And when the update fails afterwards.
    fs = installed("v0.9.0")
    remember(fs)
    fs:add_file(WORK .. "/old/main.lua", "-- an old plugin")
    r = update(fs, github({ sum = string.rep("0", 64) .. "  kobodraw.koplugin.zip\n" }))
    T.eq(r.kind, "checksum")
    unchanged(fs, "checksum")
    -- Leftovers that cannot be deleted stop the update before it downloads.
    fs = installed("v0.9.0")
    remember(fs)
    fs:add_file(WORK .. "/old/main.lua", "-- an old plugin")
    fs:fail("remove_tree", 1, "Permission denied")
    local web = github()
    r = update(fs, web)
    T.eq(r.kind, "cleanup")
    T.eq(r.error, "Permission denied")
    T.eq(#web.requests, 1, "only the check")
    T.eq(fs:listing(PLUGIN), INSTALLED)
end)

T.case("the size cap: a zip larger than 30 MB is stopped; the plugin stays", function()
    local fs = installed("v0.9.0")
    remember(fs)
    local zip = FakeFs.zip(release_files("v0.10.0"))
    -- The API says the true size; the server sends more than the cap.
    local web = github({ zip = zip, zip_resp = { body = zip, headers = { ["Content-Length"] = tostring(Updater.MAX_ZIP_BYTES + 1) } } })
    local r = update(fs, web)
    T.eq(r.kind, "too_large")
    T.eq(r.stage, "download")
    unchanged(fs, "too large")
    -- The API already says it is too large: nothing is downloaded.
    web = github({ release = {} })
    local check = Updater.check(context(fs, web))
    T.truthy(check.ok)
    local doc = codec.decode(web.hosts["api.github.com"].routes[API_PATH].body)
    for _, a in ipairs(doc.assets) do
        if a.name == "kobodraw.koplugin.zip" then
            a.size = Updater.MAX_ZIP_BYTES + 1
        end
    end
    web.hosts["api.github.com"].routes[API_PATH].body = codec.encode(doc)
    r = Updater.check(context(fs, web))
    T.eq(r.kind, "too_large")
    T.eq(r.stage, "check")
end)

T.case("a checksum mismatch, a truncated download and a checksum file without one", function()
    local fs = installed("v0.9.0")
    remember(fs)
    local r = update(fs, github({ sum = string.rep("0", 64) .. "  kobodraw.koplugin.zip\n" }))
    T.eq(r.kind, "checksum")
    T.eq(r.expected, string.rep("0", 64))
    unchanged(fs, "mismatch")
    local zip = FakeFs.zip(release_files("v0.10.0"))
    r = update(fs, github({ zip = zip, zip_resp = { body = zip, cut = 100 } }))
    T.eq(r.kind, "lost")
    T.eq(r.stage, "download")
    unchanged(fs, "truncated")
    -- Truncated without the server saying how long: the checksum catches it.
    r = update(fs, github({ zip = zip, zip_resp = { body = zip:sub(1, 100), no_length = true } }))
    T.eq(r.kind, "checksum")
    unchanged(fs, "short")
    r = update(fs, github({ sum = "Not Found" }))
    T.eq(r.kind, "bad_checksum")
    unchanged(fs, "no checksum in it")
end)

T.case("a zip that does not unpack, or holds something else, leaves the plugin", function()
    local fs = installed("v0.9.0")
    remember(fs)
    local r = update(fs, github({ zip = "PK\3\4 broken" }))
    T.eq(r.kind, "unpack")
    T.eq(r.error, "Unrecognized archive format")
    unchanged(fs, "broken zip")
    local function with(files, label)
        local result = update(fs, github({ zip = FakeFs.zip(files) }))
        unchanged(fs, label)
        return result
    end
    local files = release_files("v0.10.0")
    files[#files + 1] = { path = "kobodraw.koplugin/../escape.lua", data = "x" }
    r = with(files, "escape")
    T.eq(r.kind, "content")
    files = release_files("v0.10.0")
    files[#files + 1] = { path = "kobodraw.koplugin/link", mode = "link" }
    r = with(files, "link")
    T.eq(r.kind, "content")
    files = release_files("v0.10.0")
    table.remove(files, 2)
    r = with(files, "no main.lua")
    T.eq(r.kind, "content")
    T.eq(r.error, "no main.lua")
    files = release_files("v0.10.0")
    files[3].data = 'return { name = "otherplugin" }'
    r = with(files, "another plugin")
    T.eq(r.kind, "content")
    T.eq(r.error, "_meta.lua is not Draw's")
    r = with({ { path = "kobodraw.koplugin/main.lua" } }, "only main.lua")
    T.eq(r.kind, "content")
    -- Stamped with another version than the release's tag.
    r = with(release_files("v0.9.5"), "version")
    T.eq(r.kind, "version")
    T.eq(r.found, "v0.9.5")
    files = release_files("v0.10.0")
    files[4].data = "return nil\n"
    r = with(files, "unstamped")
    T.eq(r.kind, "version")
    T.eq(r.found, "no version")
end)

T.case("a failed swap at each step leaves the installed plugin", function()
    -- The first rename (the plugin aside) fails: nothing moved.
    local fs = installed("v0.9.0")
    remember(fs)
    fs:fail("rename", 1, "Device or resource busy")
    local r = update(fs, github())
    T.eq(r.kind, "swap_aside")
    T.eq(r.error, "Device or resource busy")
    unchanged(fs, "aside")
    -- The second (the new one in place) fails: the plugin is put back.
    fs = installed("v0.9.0")
    fs:fail("rename", 2, "Input/output error")
    r = update(fs, github())
    T.eq(r.kind, "swap_in")
    unchanged(fs, "in")
    -- The second fails and putting it back too: the message says where it
    -- is and the work folder with it stays.
    fs = installed("v0.9.0")
    fs:fail("rename", 2, "Input/output error")
    fs:fail("rename", 3, "Read-only file system")
    r = update(fs, github())
    T.eq(r.kind, "swap_lost")
    T.eq(r.error, "Input/output error")
    T.eq(r.back_error, "Read-only file system")
    T.eq(r.path, PLUGIN)
    T.eq(r.old, WORK .. "/old")
    T.eq(fs.mode(PLUGIN), nil)
    T.eq(fs:listing(WORK .. "/old"), INSTALLED, "the installed plugin is in the work folder")
    -- The next update refuses and keeps that copy.
    r = Updater.install(context(fs, github()), Updater.check(context(fs, github())).release)
    T.eq(r.kind, "plugin_missing")
    T.eq(r.old, WORK .. "/old")
    T.eq(fs:listing(WORK .. "/old"), INSTALLED)
end)

T.case("after the swap, a work folder that cannot be deleted stays for the next update", function()
    local fs = installed("v0.9.0")
    fs:fail("remove_tree", 2, "Device or resource busy")
    local r = update(fs, github())
    T.truthy(r.ok)
    T.eq(r.leftover, WORK)
    T.eq(r.cleanup_error, "Device or resource busy")
    T.eq(fs.read(PLUGIN .. "/main.lua"), "-- main v0.10.0")
    T.eq(fs.mode(WORK .. "/old"), "directory")
    r = update(fs, github({ tag = "v0.11.0" }))
    T.truthy(r.ok)
    T.eq(fs.mode(WORK), nil)
    T.eq(fs.read(PLUGIN .. "/main.lua"), "-- main v0.11.0")
end)

T.case("the download cannot be written, closed or its folder made: the plugin stays", function()
    for _, c in ipairs({ { "write_open", 1 }, { "write", 1 }, { "close", 1 }, { "mkdir", 1 }, { "mkdir", 2 } }) do
        local fs = installed("v0.9.0")
        remember(fs)
        fs:fail(c[1], c[2], "No space left on device")
        local r = update(fs, github())
        T.eq(r.kind, c[1] == "mkdir" and "work" or "write", c[1])
        T.eq(r.error, "No space left on device", c[1])
        unchanged(fs, c[1])
    end
end)

T.case("a missing plugin folder or main.lua stops before anything is deleted", function()
    local fs = installed("v0.9.0")
    fs:add_file(WORK .. "/old/main.lua", "-- the only copy")
    fs.nodes[PLUGIN .. "/main.lua"] = nil
    local web = github()
    local r = Updater.install(context(fs, web), Updater.check(context(fs, web)).release)
    T.eq(r.kind, "plugin_missing")
    T.eq(fs.read(WORK .. "/old/main.lua"), "-- the only copy")
end)

T.case("nothing but the API is asked by a check, and the release's other files are never fetched", function()
    local fs = installed("v0.9.0")
    local web = github()
    update(fs, web)
    for _, req in ipairs(web.requests) do
        T.falsy(req.path:find("kobodraw-hub", 1, true), "the hub zip was fetched")
    end
end)

T.case("real_fs on a temporary folder: links are deleted, not followed (needs LuaFileSystem)", function()
    local has_lfs, lfs = pcall(require, "lfs")
    if not has_lfs then
        io.write("  (skipped: no LuaFileSystem for this LuaJIT)\n")
        return
    end
    package.preload["libs/libkoreader-lfs"] = package.preload["libs/libkoreader-lfs"] or function() return lfs end
    local fs = Updater.real_fs()
    local base = os.tmpname()
    os.remove(base)
    T.truthy(fs.mkdir(base))
    T.truthy(fs.mkdir(base .. "/keep"))
    local f = assert(fs.write_open(base .. "/keep/file"))
    f:write("kept")
    T.truthy(f:close())
    T.truthy(fs.mkdir(base .. "/work"))
    T.truthy(fs.mkdir(base .. "/work/sub"))
    f = assert(fs.write_open(base .. "/work/sub/x"))
    f:write("x")
    f:close()
    os.execute("ln -s '" .. base .. "/keep' '" .. base .. "/work/link'")
    T.eq(fs.mode(base .. "/work/sub"), "directory")
    T.eq(fs.mode(base .. "/work/sub/x"), "file")
    T.eq(fs.read(base .. "/work/sub/x", 10), "x")
    T.truthy(fs.rename(base .. "/work/sub", base .. "/work/moved"))
    T.eq(fs.mode(base .. "/work/moved/x"), "file")
    local ok, err = fs.rename(base .. "/nothing", base .. "/else")
    T.falsy(ok)
    T.truthy(err)
    T.truthy(fs.remove_tree(base .. "/work"))
    T.eq(fs.mode(base .. "/work"), nil)
    T.eq(fs.read(base .. "/keep/file"), "kept", "the link's target is untouched")
    T.truthy(fs.remove_tree(base .. "/work"), "nothing to delete is fine")
    fs.sync()
    fs.sync_dir(base)
    T.truthy(fs.remove_tree(base))
    T.eq(fs.mode(base), nil)
end)
