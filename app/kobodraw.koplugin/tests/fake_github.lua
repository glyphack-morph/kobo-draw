--[[
GitHub as scripted HTTPS servers (tests/fake_https.lua) for the update's
tests: the API's list of releases, github.com's asset links that redirect to
release-assets.githubusercontent.com, which serves the files, as the real
GitHub does. Zips are the stand-in format of tests/fake_fs.lua.

  local web = FakeGithub.new{ tag = "v0.10.0" }
  web.net, web.requests, web.zip

FakeGithub.sha2() is KOReader's own ffi/sha2 from vendor/koreader, as the
plugin loads it on the device.
]]

local FakeFs = require("fake_fs")
local FakeHttps = require("fake_https")
local codec = require("kobodraw.jsoncodec")

local FakeGithub = {}

local tests_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]+$")
local SHA2_PATH = tests_dir .. "/../../../vendor/koreader/base/ffi/sha2.lua"

function FakeGithub.sha2()
    local f = io.open(SHA2_PATH, "rb")
    if not f then
        error("KOReader's ffi/sha2.lua is missing at " .. SHA2_PATH .. "; clone KOReader into vendor/koreader to run this check")
    end
    f:close()
    package.preload["ffi/sha2"] = package.preload["ffi/sha2"] or function() return dofile(SHA2_PATH) end
    return require("ffi/sha2")
end

FakeGithub.META = 'local _ = require("gettext")\nreturn {\n    name = "kobodraw",\n    fullname = _("Draw"),\n}\n'
FakeGithub.API_PATH = "/repos/glyphack-morph/kobo-draw/releases?per_page=20"
FakeGithub.LATEST_PATH = "/repos/glyphack-morph/kobo-draw/releases/latest"
FakeGithub.ASSETS = "/github-production-release-asset/1/"
local META, API_PATH, ASSETS = FakeGithub.META, FakeGithub.API_PATH, FakeGithub.ASSETS

-- The files of a release zip of `version`.
function FakeGithub.release_files(version)
    return {
        { path = "kobodraw.koplugin/", mode = "directory" },
        { path = "kobodraw.koplugin/main.lua", data = "-- main " .. version },
        { path = "kobodraw.koplugin/_meta.lua", data = META },
        { path = "kobodraw.koplugin/version.lua", data = '-- Stamped by the release workflow.\nreturn "' .. version .. '"\n' },
        { path = "kobodraw.koplugin/icons/", mode = "directory" },
        { path = "kobodraw.koplugin/icons/pen.svg", data = "<svg " .. version .. "/>" },
    }
end

--[[
The fake GitHub. opts: the release, or releases = { the opts of each, in
GitHub's order (newest first) }. A release's opts: tag (v0.10.0), zip
(bytes; a zip of release_files(tag)), sum (the checksum file, by default
the right one; false: none in the release), no_zip, zip_resp (the
response for the zip), release (changes to its JSON). Besides: api (the
API's response), latest (the opts of the release GitHub's releases/latest
answers with, which the list need not hold; without it that answers 404).
Returns the fake web, with the zip of the first release as web.zip. The
assets of the first release are served under ASSETS, of the second under
/github-production-release-asset/2/ and so on, the latest one's last.
]]
function FakeGithub.new(opts)
    opts = opts or {}
    local list = {}
    local redirects = {}
    local served = {}
    local first_zip
    local all = { unpack(opts.releases or { opts }) }
    all[#all + 1] = opts.latest
    for i, o in ipairs(all) do
        local tag = o.tag or "v0.10.0"
        local zip = o.zip or FakeFs.zip(FakeGithub.release_files(tag))
        first_zip = first_zip or zip
        local sum = o.sum
        if sum == nil then
            sum = FakeGithub.sha2().sha256(zip) .. "  kobodraw.koplugin.zip\n"
        end
        local prefix = "/glyphack-morph/kobo-draw/releases/download/" .. tag .. "/"
        local link = "https://github.com" .. prefix
        local assets_path = ASSETS:gsub("/1/$", "/" .. i .. "/")
        local assets = {
            { name = "kobodraw-hub-macos.zip", size = 7000000, browser_download_url = link .. "kobodraw-hub-macos.zip" },
        }
        if not o.no_zip then
            assets[#assets + 1] = { name = "kobodraw.koplugin.zip", size = #zip, browser_download_url = link .. "kobodraw.koplugin.zip" }
        end
        if sum then
            assets[#assets + 1] = { name = "kobodraw.koplugin.zip.sha256", size = #sum, browser_download_url = link .. "kobodraw.koplugin.zip.sha256" }
        end
        for _, a in ipairs(assets) do
            redirects[prefix .. a.name] = "https://release-assets.githubusercontent.com" .. assets_path .. a.name .. "?sp=r&sig=abc"
        end
        served[assets_path .. "kobodraw.koplugin.zip?sp=r&sig=abc"] = o.zip_resp or { body = zip }
        served[assets_path .. "kobodraw.koplugin.zip.sha256?sp=r&sig=abc"] = { body = sum or "" }
        local release = { tag_name = tag, name = tag, draft = false, prerelease = false, body = "What changed", assets = assets }
        for k, v in pairs(o.release or {}) do
            release[k] = v
        end
        list[#list + 1] = release
    end
    local routes = {}
    if opts.latest then
        routes[FakeGithub.LATEST_PATH] = { body = codec.encode(table.remove(list)), headers = { ["Content-Type"] = "application/json" } }
    end
    routes[API_PATH] = opts.api or { body = codec.encode(list), headers = { ["Content-Type"] = "application/json" } }
    local web = FakeHttps.new{ hosts = {
        ["api.github.com"] = { routes = routes },
        ["github.com"] = { handler = function(req)
            local location = redirects[req.path]
            if location then
                return { status = 302, headers = { Location = location } }
            end
            return { status = 404 }
        end },
        ["release-assets.githubusercontent.com"] = { routes = served },
    } }
    web.zip = first_zip
    return web
end

return FakeGithub
