--[[
Smoke test of Draw > Update: loads the real main.lua and canvas_widget.lua
over the stand-ins of tests/smoke_env.lua and updates a copy of the plugin
in a temporary plugins folder on the real file system, from a scripted
GitHub (tests/fake_github.lua) behind fake LuaSocket and LuaSec. The
SHA-256 is KOReader's own ffi/sha2; the zips are the stand-in format of
tests/fake_fs.lua, unpacked here instead of with libarchive.

Covers nothing at plugin start, the menu entry, the flow without a note
and with one (Wi-Fi off first), Other versions and a test version
installed from it with a note open, that every dialog shows above the note
and only the top widget is ever pressed, "Checking..." and
"Downloading..." painted before the network, the note saved and closed
before KOReader's restart question, a development build and a newer
installed version installed only when confirmed, and failures that end
in one message with the plugin unchanged. Run on its own:

  luajit tests/smoke_update.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_update.lua")

-- KOReader's real sha2 instead of the harness's stand-in.
package.loaded["ffi/sha2"], package.preload["ffi/sha2"] = nil, nil
local FakeGithub = require("fake_github")
FakeGithub.sha2()

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Updater = require("kobodraw.updater")
local VerifiedTls = require("kobodraw.verified_tls")
local codec = require("kobodraw.jsoncodec")
local lfs = require("lfs")

local plugin = KoboDraw:new{}
local shared = plugin.shared
local UIManager = Env.UIManager

-- The fake TLS layer checks nothing; any readable file stands in for the
-- CA bundle.
VerifiedTls.CA_PATHS = { tests_dir .. "/fake_https.lua" }

-- A KOReader folder with a plugins folder, outside the checkout: the
-- update must never replace the plugin it runs from.
local base = os.tmpname()
os.remove(base)
local ROOT = base .. "/koreader"
local PLUGIN = ROOT .. "/plugins/kobodraw.koplugin"
local WORK = ROOT .. "/kobodraw-update"
package.loaded["kobodraw.plugin_dir"] = PLUGIN

local function write(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

local function read(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local data = f:read("*a")
    f:close()
    return data
end

-- The installed plugin: Draw of `version` (nil: a development build).
local function install_plugin(version)
    os.execute("rm -rf '" .. ROOT .. "' && mkdir -p '" .. PLUGIN .. "/icons'")
    write(PLUGIN .. "/main.lua", "-- main installed")
    write(PLUGIN .. "/_meta.lua", FakeGithub.META)
    write(PLUGIN .. "/version.lua", version and ('return "' .. version .. '"\n') or "-- a checkout\nreturn nil\n")
    write(PLUGIN .. "/icons/pen.svg", "<svg installed/>")
    os.execute("mkdir -p '" .. PLUGIN .. "/benchmark-pictures'")
    write(PLUGIN .. "/benchmark-pictures/text-editor.png", "picture installed")
end

-- The text of each icon file the toolbar rendered, by file name, when it
-- rendered it.
local rendered = {}
do
    local RenderImage = require("ui/renderimage")
    local render = RenderImage.renderSVGImageFile
    RenderImage.renderSVGImageFile = function(self, path, ...)
        rendered[path:match("[^/]+$")] = read(path)
        return render(self, path, ...)
    end
end

-- The files under a folder as sorted lines, path=data.
local function listing(dir)
    local lines = {}
    local function walk(path, rel)
        for name in lfs.dir(path) do
            if name ~= "." and name ~= ".." then
                local full, r = path .. "/" .. name, rel .. name
                if lfs.attributes(full, "mode") == "directory" then
                    lines[#lines + 1] = r .. "/"
                    walk(full, r .. "/")
                else
                    lines[#lines + 1] = r .. "=" .. read(full)
                end
            end
        end
    end
    if lfs.attributes(dir, "mode") then
        walk(dir, "")
    end
    table.sort(lines)
    return table.concat(lines, "\n")
end

-- Lists and unpacks the stand-in zips on the real file system.
Updater.list_zip = function(zip)
    local data = read(zip)
    if not data or data:sub(1, 9) ~= "FAKEZIP1\n" then
        return nil, "Unrecognized archive format"
    end
    return codec.decode(data:sub(10))
end
Updater.extract_zip = function(zip, dest)
    for _, e in ipairs(assert(Updater.list_zip(zip))) do
        local path = dest .. "/" .. e.path:gsub("/$", "")
        if e.mode == "directory" then
            os.execute("mkdir -p '" .. path .. "'")
        else
            os.execute("mkdir -p '" .. path:match("^(.*)/[^/]+$") .. "'")
            write(path, e.data)
        end
    end
    return true
end

-- KOReader's restart question (UIManager:askForRestart on a device that
-- can restart): a ConfirmBox, Restart now or Restart later.
Env.restarts = 0
function UIManager:askForRestart(text)
    UIManager:nextTick(function()
        local ConfirmBox = require("ui/widget/confirmbox")
        UIManager:show(ConfirmBox:new{
            text = text,
            ok_text = "Restart now",
            cancel_text = "Restart later",
            ok_callback = function() Env.restarts = Env.restarts + 1 end,
        })
    end)
end

-- A fake GitHub as the plugin's network. Each request records what was
-- on top and how often the screen was painted.
local function new_github(opts)
    local web = FakeGithub.new(opts)
    web.seen = {}
    web.on_request = function(req)
        local top = Env.top()
        web.seen[#web.seen + 1] = { path = req.path, top = top, text = top and (top.text or top.title),
            repaints = UIManager.repaints, note = Canvas.current() }
    end
    shared.net = web.net
    return web
end

-- The button labelled `text` on the top widget, the only widget ever
-- pressed (smoke_env.lua).
local press_top = Env.press_top

-- Closes the message on top, as a tap would.
local function dismiss_top()
    UIManager:close(Env.top())
    Env.tick()
end

-- Fails unless the canvas lies under the top widget.
local function above_canvas(c, label)
    local stack = UIManager._window_stack
    local at
    for i, entry in ipairs(stack) do
        if entry.widget == c then
            at = i
        end
    end
    T.truthy(at and at < #stack, label .. ": not above the note")
end

-- The Update entry of the Draw menu.
local function update_item()
    for _, item in ipairs(plugin:draw_menu()) do
        if item.text == "Update" then
            return item
        end
    end
    error("no Update in the Draw menu")
end

-- Taps Update in the Draw menu; KOReader closes the menu first, since the
-- entry does not keep it open.
local function tap_update()
    local item = update_item()
    T.falsy(item.keep_menu_open, "the menu closes")
    item.callback()
    Env.tick()
end

-- KOReader turning Wi-Fi on (smoke_env.lua).
local koreader_wifi = Env.koreader_wifi

local OFFER = "A new version of Draw is out.\n\nInstalled: v0.9.0\nLatest: v0.10.0 (1 KB)\n\n"
    .. "Update downloads it from GitHub, checks it and replaces the plugin. KOReader then needs a restart."
local function restart_text(tag)
    return "Draw " .. tag .. " is installed. Restart KOReader to use it.\n\n"
        .. "Until the restart the old version keeps running, so restart before you go on drawing."
end
local RESTART = restart_text("v0.10.0")

-- The plugin folder holds `version` (v0.10.0) and nothing is left over.
local function updated(label, version)
    version = version or "v0.10.0"
    T.eq(read(PLUGIN .. "/main.lua"), "-- main " .. version, label)
    T.eq(read(PLUGIN .. "/version.lua"), '-- Stamped by the release workflow.\nreturn "' .. version .. '"\n', label)
    T.eq(read(PLUGIN .. "/icons/pen.svg"), "<svg " .. version .. "/>", label)
    T.eq(lfs.attributes(WORK, "mode"), nil, label .. ": the work folder stayed")
end

-- The labels of the buttons of a widget, row by row.
local function labels(w)
    local out = {}
    for _, row in ipairs(w.buttons or {}) do
        for _, b in ipairs(row) do
            out[#out + 1] = b.text
        end
    end
    return out
end

T.case("nothing runs at plugin start: no request, no work folder, the update code not loaded", function()
    install_plugin("v0.9.0")
    local web = new_github()
    Env.NetworkMgr.wifi = true
    local again = KoboDraw:new{}
    Env.advance(5)
    T.truthy(again)
    T.eq(#web.connections, 0)
    T.eq(package.loaded["kobodraw.update_ui"], nil)
    T.eq(lfs.attributes(WORK, "mode"), nil)
    Env.check_errors()
end)

T.case("Update is the last entry of the Draw menu, after Help", function()
    local items = plugin:draw_menu()
    T.eq(items[#items].text, "Update")
    T.eq(items[#items - 1].text, "Help")
end)

T.case("without a note: Checking, both versions, Update, Downloading, the plugin replaced, the restart question", function()
    install_plugin("v0.9.0")
    Env.NetworkMgr.wifi = true
    local web = new_github()
    local repaints = UIManager.repaints
    tap_update()
    T.eq(web.seen[1].path, FakeGithub.API_PATH)
    T.eq(web.seen[1].text, "Checking GitHub for the latest version of Draw…")
    T.truthy(web.seen[1].repaints > repaints, "the message was painted first")
    local offer = Env.top()
    T.eq(offer.kind, "confirm")
    T.eq(offer.text, OFFER)
    T.eq(offer.ok_text, "Update")
    T.eq(offer.cancel_text, "Cancel")
    T.truthy(offer.modal)
    T.eq(#web.requests, 1, "only the check so far")
    -- A module not loaded yet is read from its file when first required.
    local LATER = "kobodraw.speedtest_ui"
    local function source(key)
        return debug.getinfo(package.preload[key], "S").source
    end
    T.eq(package.loaded[LATER], nil)
    T.truthy(source(LATER):find("/loader.lua$"), source(LATER))
    press_top("Update")
    -- After the update it is this version's, compiled before the swap, so
    -- Restart later never runs a mix of versions (tests/test_loader.lua).
    T.eq(package.loaded[LATER], nil, "compiled, not run")
    T.truthy(source(LATER):find("/speedtest_ui.lua$"), source(LATER))
    T.eq(web.seen[2].text, "Getting the checksum of Draw v0.10.0 from GitHub…")
    T.eq(web.seen[5].path, FakeGithub.ASSETS .. "kobodraw.koplugin.zip?sp=r&sig=abc")
    T.eq(web.seen[5].text, "Downloading Draw v0.10.0 (1 KB) from GitHub…")
    updated("no note")
    local ask = Env.top()
    T.eq(ask.kind, "confirm")
    T.eq(ask.text, RESTART)
    press_top("Restart later")
    T.eq(Env.restarts, 0, "not restarted without asking")
    -- The icons and the test pictures stay this version's too: the icons
    -- were rendered and the pictures read before the swap.
    local Toolbar = require("kobodraw.toolbar")
    local tb = Toolbar.new{ width = 600, screen_height = 800, icon_dir = Toolbar.icons_dir() }
    T.truthy(tb:icon("pen"), "the pen icon")
    T.eq(rendered["pen.svg"], "<svg installed/>", "rendered from the installed version's file")
    local PictureBench = require("kobodraw.picturebench")
    T.eq(PictureBench.kept and PictureBench.kept["text-editor.png"], "picture installed",
        "the installed version's test picture")
    -- Again: it is the latest now.
    tap_update()
    local same = Env.top()
    T.eq(same.text, "You have the latest version of Draw.\n\nInstalled: v0.10.0\nLatest: v0.10.0\n\n"
        .. "Install again only to repair a damaged installation.")
    T.eq(same.ok_text, "Install again")
    T.eq(same.cancel_text, "Close")
    local count = #web.requests
    press_top("Close")
    T.eq(#web.requests, count, "nothing downloaded")
    T.eq(Env.top(), nil)
    Env.check_errors()
end)

T.case("with a note open and Wi-Fi off: every dialog above the note, the note saved and closed before restarting", function()
    install_plugin("v0.9.0")
    local web = new_github()
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    Env.stroke({ 150, 300, 190, 320, 230, 340 })
    local id = c.note.id
    local count = #c.note.elements
    T.eq(count, 1)
    Env.NetworkMgr.wifi = false
    local wifi = koreader_wifi()
    local menu = Env.open_menu(c)
    Env.close_menu(menu)
    tap_update()
    T.eq(wifi.asked, 1)
    T.eq(Env.top(), wifi.info, "KOReader's message on top")
    local stack = UIManager._window_stack
    local waiting = stack[#stack - 1].widget
    T.eq(waiting.title, "Waiting for Wi-Fi to check for an update…")
    T.truthy(waiting.modal)
    above_canvas(c, "the waiting dialog")
    T.eq(#web.connections, 0, "nothing before Wi-Fi is on")
    wifi.up()
    T.eq(web.seen[1].text, "Checking GitHub for the latest version of Draw…")
    T.eq(Env.top().text, OFFER)
    above_canvas(c, "the question")
    press_top("Update")
    T.eq(web.seen[5].note, c, "the note stays open while it downloads")
    T.eq(web.seen[5].text, "Downloading Draw v0.10.0 (1 KB) from GitHub…")
    updated("note")
    T.eq(Canvas.current(), nil, "the note closed")
    local saved = shared.store:load(id)
    T.eq(#saved.elements, count, "the stroke was saved")
    T.eq(Env.top().text, RESTART)
    press_top("Restart now")
    T.eq(Env.restarts, 1)
    Env.check_errors()
end)

T.case("Other versions with a note open: the list above the note, a test version installed from it, then its line offered", function()
    install_plugin("v0.13.0")
    Env.NetworkMgr.wifi = true
    local web = new_github({ releases = { { tag = "v0.14.0-pdf.2" }, { tag = "v0.13.0" }, { tag = "v0.14.0-pdf.1" } } })
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    Env.stroke({ 150, 300, 190, 320, 230, 340 })
    local id = c.note.id
    tap_update()
    local q = Env.top()
    T.eq(q.text, "You have the latest version of Draw.\n\nInstalled: v0.13.0\nLatest: v0.13.0\n\n"
        .. "Install again only to repair a damaged installation.", "a release, never a test version, by default")
    T.eq(q.other_buttons[1][1].text, "Other versions")
    above_canvas(c, "the question")
    press_top("Other versions")
    local list = Env.top()
    T.eq(list.kind, "buttons")
    T.truthy(list.modal)
    above_canvas(c, "the list")
    T.eq(list.title, "Install a version of Draw\nInstalled: v0.13.0")
    T.same(labels(list), { "v0.14.0-pdf.2, test version, 1 KB", "v0.13.0, 1 KB (installed)",
        "v0.14.0-pdf.1, test version, 1 KB", "Close" })
    T.eq(#web.requests, 1, "the list comes from the check")
    press_top("v0.14.0-pdf.2, test version, 1 KB")
    T.eq(web.seen[2].text, "Getting the checksum of Draw v0.14.0-pdf.2 from GitHub…")
    T.eq(web.seen[2].note, c, "the note stays open while it downloads")
    T.eq(web.seen[5].text, "Downloading Draw v0.14.0-pdf.2 (1 KB) from GitHub…")
    updated("test version", "v0.14.0-pdf.2")
    T.eq(Canvas.current(), nil, "the note closed")
    T.eq(#shared.store:load(id).elements, 1, "the stroke was saved")
    T.eq(Env.top().text, restart_text("v0.14.0-pdf.2"))
    press_top("Restart later")

    -- On the test version: the same is offered and said to be one; Close
    -- on the list installs nothing.
    tap_update()
    T.eq(Env.top().text, "You have the latest test version of Draw.\n\nInstalled: v0.14.0-pdf.2\nLatest: v0.14.0-pdf.2\n\n"
        .. "Install again only to repair a damaged installation.\n\nTest versions are offered because a test version is installed.")
    press_top("Other versions")
    T.eq(labels(Env.top())[1], "v0.14.0-pdf.2, test version, 1 KB (installed)")
    local count = #web.requests
    press_top("Close")
    T.eq(Env.top(), nil)
    T.eq(#web.requests, count, "nothing downloaded")

    -- The next test version of its line is offered, and then its release.
    new_github({ releases = { { tag = "v0.14.0-ink.1" }, { tag = "v0.14.0-pdf.3" }, { tag = "v0.14.0-pdf.2" } } })
    tap_update()
    T.eq(Env.top().text, "A new test version of Draw is out.\n\nInstalled: v0.14.0-pdf.2\nLatest: v0.14.0-pdf.3 (1 KB)\n\n"
        .. "Update downloads it from GitHub, checks it and replaces the plugin. KOReader then needs a restart.\n\n"
        .. "Test versions are offered because a test version is installed.")
    press_top("Cancel")
    new_github({ releases = { { tag = "v0.14.0" }, { tag = "v0.14.0-pdf.3" } } })
    tap_update()
    T.eq(Env.top().text, "A new version of Draw is out.\n\nInstalled: v0.14.0-pdf.2\nLatest: v0.14.0 (1 KB)\n\n"
        .. "Update downloads it from GitHub, checks it and replaces the plugin. KOReader then needs a restart.")
    press_top("Update")
    updated("its release", "v0.14.0")
    press_top("Restart later")
    Env.check_errors()
end)

T.case("only test versions in the list: the latest release is offered and listed last", function()
    install_plugin("v0.12.0")
    Env.NetworkMgr.wifi = true
    local web = new_github({ releases = { { tag = "v0.14.0-pdf.2" }, { tag = "v0.14.0-pdf.1" } }, latest = { tag = "v0.13.0" } })
    tap_update()
    T.eq(web.seen[2].path, FakeGithub.LATEST_PATH)
    T.eq(Env.top().text, "A new version of Draw is out.\n\nInstalled: v0.12.0\nLatest: v0.13.0 (1 KB)\n\n"
        .. "Update downloads it from GitHub, checks it and replaces the plugin. KOReader then needs a restart.")
    press_top("Other versions")
    T.same(labels(Env.top()), { "v0.14.0-pdf.2, test version, 1 KB", "v0.14.0-pdf.1, test version, 1 KB",
        "v0.13.0, 1 KB", "Close" })
    press_top("v0.13.0, 1 KB")
    updated("the latest release", "v0.13.0")
    press_top("Restart later")
    Env.check_errors()
end)

T.case("a development build or a newer one: said plainly, installed only when confirmed", function()
    install_plugin(nil)
    Env.NetworkMgr.wifi = true
    local web = new_github()
    tap_update()
    local q = Env.top()
    T.eq(q.text, "This Draw is a development build without a version number, so it cannot be compared with the latest release.\n\n"
        .. "Installed: development build\nLatest: v0.10.0 (1 KB)\n\nInstall v0.10.0 only to replace this build with it.")
    T.eq(q.ok_text, "Install v0.10.0")
    T.eq(q.cancel_text, "Cancel")
    press_top("Cancel")
    T.eq(#web.requests, 1, "nothing downloaded")
    T.eq(read(PLUGIN .. "/main.lua"), "-- main installed")
    T.eq(Env.top(), nil)

    install_plugin("v0.11.0")
    web = new_github()
    tap_update()
    q = Env.top()
    T.eq(q.text, "The installed Draw is newer than the latest release.\n\nInstalled: v0.11.0\nLatest: v0.10.0\n\n"
        .. "Install v0.10.0 only to go back to it.")
    press_top("Install v0.10.0")
    updated("downgrade")
    T.eq(Env.top().text, RESTART)
    press_top("Restart later")
    Env.check_errors()
end)

T.case("failures end in one message and leave the plugin as it was", function()
    Env.NetworkMgr.wifi = true
    install_plugin("v0.9.0")
    local before = listing(PLUGIN)
    local function check_unchanged(label)
        T.eq(listing(PLUGIN), before, label .. ": the plugin changed")
        T.eq(lfs.attributes(WORK, "mode"), nil, label .. ": the work folder stayed")
    end

    new_github({ sum = string.rep("0", 64) .. "  kobodraw.koplugin.zip\n" })
    tap_update()
    press_top("Update")
    local msg = Env.top()
    T.eq(msg.kind, "info")
    T.eq(msg.text, "Draw was not updated to v0.10.0: the download does not match its checksum: it is damaged or incomplete. Try again.\n\n"
        .. "The installed Draw is unchanged.")
    check_unchanged("checksum")
    dismiss_top()

    new_github({ api = { status = 403, headers = { ["X-RateLimit-Remaining"] = "0",
        ["X-RateLimit-Reset"] = "1796909220", Date = "Thu, 10 Dec 2026 13:12:00 GMT" } } })
    tap_update()
    T.eq(Env.top().text, "Draw could not check for an update: GitHub answers at most 60 update checks an hour from one network "
        .. "without a GitHub account, and they are used up. Try again in about 15 minutes.\n\nNothing was changed.")
    dismiss_top()

    local web = new_github()
    web.hosts["api.github.com"].verified = false
    tap_update()
    T.eq(Env.top().text, "Draw could not check for an update: the server's certificate could not be verified "
        .. "(unable to get local issuer certificate), so Draw stopped before sending anything. A Wi-Fi that intercepts "
        .. "secure connections, or a wrong date on the tablet, can cause this.\n\nNothing was changed.")
    T.eq(#web.requests, 0, "nothing was sent")
    dismiss_top()

    -- A zip stamped with another version than the release's.
    new_github({ zip = require("fake_fs").zip(FakeGithub.release_files("v0.9.5")) })
    tap_update()
    press_top("Update")
    T.eq(Env.top().text, "Draw was not updated to v0.10.0: the download says it is v0.9.5, not the release's v0.10.0.\n\n"
        .. "The installed Draw is unchanged.")
    check_unchanged("version")
    dismiss_top()

    -- GitHub's answer larger than the 1 MB taken for it: the message
    -- names that limit, not the zip's.
    new_github({ api = { body = string.rep(" ", Updater.MAX_JSON_BYTES + 1) } })
    tap_update()
    T.eq(Env.top().text, "Draw could not check for an update: the download is larger than 1.0 MB, so Draw stopped.\n\n"
        .. "Nothing was changed.")
    dismiss_top()

    -- Wi-Fi that does not come on, KOReader saying nothing.
    Env.NetworkMgr.wifi = false
    function Env.NetworkMgr.turnOnWifiAndWaitForConnection() return false end
    tap_update()
    T.eq(Env.top().text, "Wi-Fi did not connect, so Draw could not check for an update. Check Wi-Fi and try again.")
    dismiss_top()
    Env.NetworkMgr.wifi = true
    check_unchanged("no Wi-Fi")
    Env.check_errors()
end)

T.case("every failure kind has its own text, without an em dash", function()
    local UpdateUI = require("kobodraw.update_ui")
    local kinds = { "no_tls", "no_ca", "resolve", "connect", "timeout", "lost", "tls", "cert", "hostname", "refused",
        "redirects", "bad_reply", "status", "too_large", "rate_limited", "no_release", "bad_json", "no_zip",
        "no_checksum", "bad_url", "not_plugins", "plugin_missing", "cleanup", "work", "bad_checksum", "write",
        "checksum", "unpack", "content", "version", "swap_aside", "swap_in", "swap_lost", "bug" }
    local seen = {}
    for _, kind in ipairs(kinds) do
        for _, stage in ipairs({ "check", "download" }) do
            local text = UpdateUI.failure_text({ kind = kind, stage = stage, error = "E", status = 500, tag = "v1.0.0",
                path = "/p", old = "/o", found = "v0.1.0", back_error = "B" }, "v1.0.0")
            T.falsy(text:find("unknown failure", 1, true), kind)
            T.falsy(text:find("\226\128\148", 1, true), kind .. ": an em dash")
            seen[text] = true
        end
    end
    local n = 0
    for _ in pairs(seen) do
        n = n + 1
    end
    T.truthy(n >= #kinds, "texts are told apart")
    local lost = UpdateUI.failure_text({ kind = "swap_lost", stage = "swap", error = "EIO", back_error = "EROFS",
        path = PLUGIN, old = WORK .. "/old" }, "v0.10.0")
    T.falsy(lost:find("unchanged", 1, true), "a lost folder is never called unchanged")
    T.truthy(lost:find(WORK .. "/old", 1, true), "it says where the installed plugin is")
    for _, check in ipairs({ { relation = "older", installed = "v1" }, { relation = "same", installed = "v2" },
        { relation = "newer", installed = "v3" }, { relation = "unknown" }, { relation = "unknown", installed = "x" } }) do
        for _, tag in ipairs({ "v2", "v2.0.0-pdf.1" }) do
            check.release = { tag = tag, zip = { size = 2000000 } }
            local text, button = UpdateUI.offer_text(check)
            T.falsy(text:find("\226\128\148", 1, true))
            T.truthy(button ~= "")
        end
    end
    local function too_large(limit)
        return UpdateUI.failure_text({ kind = "too_large", stage = "download", limit = limit }, "v1.0.0")
    end
    T.truthy(too_large(Updater.MAX_SUM_BYTES):find("larger than 4 KB", 1, true), "the checksum file's limit")
    T.truthy(too_large(nil):find("larger than 30.0 MB", 1, true), "the zip's limit when none is given")
    T.eq(UpdateUI.size_text(2000000), "1.9 MB")
    T.eq(UpdateUI.size_text(282119), "276 KB")
end)

os.execute("rm -rf '" .. base .. "'")
os.exit(T.report() and 0 or 1)
