--[[
GitHub as scripted HTTPS servers (tests/fake_https.lua) for the update's
tests: the API's latest release, github.com's asset links that redirect to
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
FakeGithub.API_PATH = "/repos/glyphack-morph/kobo-draw/releases/latest"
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
The fake GitHub. opts: tag (v0.10.0), zip (bytes; a zip of
release_files(tag)), sum (the checksum file, by default the right one;
false: none in the release), no_zip, api (the API's response), zip_resp
(the response for the zip), release (changes to the JSON). Returns the
fake web, with the zip as web.zip.
]]
function FakeGithub.new(opts)
    opts = opts or {}
    local tag = opts.tag or "v0.10.0"
    local zip = opts.zip or FakeFs.zip(FakeGithub.release_files(tag))
    local sum = opts.sum
    if sum == nil then
        sum = FakeGithub.sha2().sha256(zip) .. "  kobodraw.koplugin.zip\n"
    end
    local prefix = "/glyphack-morph/kobo-draw/releases/download/" .. tag .. "/"
    local link = "https://github.com" .. prefix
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
            local name = req.path:sub(1, #prefix) == prefix and req.path:sub(#prefix + 1)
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

return FakeGithub
