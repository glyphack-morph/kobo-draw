--[[
Draw > Update: the dialogs around updater.lua. Runs only when the owner
taps it; nothing checks at plugin start or in the background.

The steps: make sure Wi-Fi is on (the same waiting window with Cancel as
Share by email), show "Checking GitHub..." and ask GitHub for the latest
release, then a question with both version numbers: Update when the
release is newer; Install again when it is the same (to repair a damaged
installation); and when the installed one is newer or has no version (a
development build) it says so, and installs only when that button is
tapped. Then "Downloading..." with the size and how far it got, then
"Checking and installing...", and at the end KOReader's own question to
restart (Restart now or Restart later). An open note is saved and closed
before that question. Any failure ends in one message that says what went
wrong and whether the installed plugin changed (it never does, except in
the one case the message spells out).

Every dialog is modal, so it shows above an open note, which is modal too.
The network steps block the screen, every one with a timeout, as Share by
email does.
]]

local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local Canvas = require("kobodraw.canvas_widget")
local ShareUI = require("kobodraw.share_ui")
local Updater = require("kobodraw.updater")

local UpdateUI = {}

-- Seconds between two updates of the download message at least, and the
-- step in percent.
UpdateUI.PROGRESS_SECONDS = 1
UpdateUI.PROGRESS_STEP = 10

local function tell(text)
    UIManager:show(InfoMessage:new{ text = text })
end

-- A size as KB or MB.
function UpdateUI.size_text(bytes)
    bytes = tonumber(bytes)
    if not bytes then
        return _("size unknown")
    end
    if bytes < 1024 * 1024 then
        return T(_("%1 KB"), math.max(1, math.ceil(bytes / 1024)))
    end
    return T(_("%1 MB"), string.format("%.1f", bytes / (1024 * 1024)))
end

-- What the update works with on the tablet: KOReader's file system,
-- unzip and SHA-256, the plugin folder, and LuaSocket and LuaSec from
-- opts.net.
function UpdateUI.context(opts)
    local lfs = require("libs/libkoreader-lfs")
    return {
        net = opts.net,
        fs = Updater.real_fs(),
        sha256 = function() return require("ffi/sha2").sha256() end,
        unpack = function(zip, dest) return Updater.unpack_zip(zip, dest) end,
        plugin_dir = opts.plugin_dir or require("kobodraw.plugin_dir"),
        cwd = lfs.currentdir(),
    }
end

--[[
A message that stays while the screen waits and can change its text:
show(text) replaces it and paints it at once, close() takes it away.
]]
local function status()
    local s = {}
    function s.show(text)
        if s.info then
            UIManager:close(s.info)
        end
        s.info = InfoMessage:new{ text = text, dismissable = false }
        UIManager:show(s.info)
        UIManager:forceRePaint()
    end
    function s.close()
        if s.info then
            UIManager:close(s.info)
            s.info = nil
        end
    end
    return s
end

-- Runs work() while `msg` shows; an error in it comes back as a failure
-- of kind bug, so the screen always comes back with a message.
local function blocking(msg, work)
    local ok, result = xpcall(work, debug.traceback)
    msg.close()
    collectgarbage()
    if not ok then
        logger.err("kobodraw: the update failed:", result)
        return { ok = false, kind = "bug", error = tostring(result):match("^[^\n]*") }
    end
    return result
end

local NOTHING_CHANGED = _("Nothing was changed.")
local UNCHANGED = _("The installed Draw is unchanged.")

-- Texts of the failures, by kind. Each gets the failure and returns the
-- text; check failures start with "Draw could not check for an update",
-- install failures with "Draw was not updated".
local REASONS = {
    no_tls = function()
        return _("this KOReader has no TLS support (LuaSec), so Draw cannot reach GitHub safely. Update KOReader.")
    end,
    no_ca = function()
        return _("this KOReader has no list of trusted certificates (data/ca-bundle.crt in KOReader's folder), so GitHub's certificate cannot be checked and Draw did not connect.")
    end,
    resolve = function(r)
        return T(_("GitHub's address was not found (%1). Check that the Wi-Fi reaches the internet."), r.error)
    end,
    connect = function(r)
        return T(_("no connection to GitHub (%1)."), r.error)
    end,
    timeout = function(r)
        return T(_("GitHub did not answer in time (%1)."), r.error)
    end,
    lost = function(r)
        return T(_("the connection to GitHub broke (%1)."), r.error)
    end,
    tls = function(r)
        return T(_("the secure connection to GitHub failed (%1)."), r.error)
    end,
    cert = function(r)
        return T(_("the server's certificate could not be verified (%1), so Draw stopped before sending anything. A Wi-Fi that intercepts secure connections, or a wrong date on the tablet, can cause this."), r.error)
    end,
    hostname = function(r)
        return T(_("the server's certificate is not for the name Draw asked for (%1), so Draw stopped before sending anything."), r.error)
    end,
    refused = function(r)
        return T(_("the download was sent elsewhere than GitHub (%1), so Draw stopped."), r.error)
    end,
    redirects = function(r)
        return T(_("GitHub sent the download on too often (%1), so Draw stopped."), r.error)
    end,
    bad_reply = function(r)
        return T(_("GitHub's answer could not be read (%1)."), r.error)
    end,
    status = function(r)
        return T(_("GitHub answered with an error (HTTP %1). Try again later."), r.status)
    end,
    too_large = function(r)
        return T(_("the download is larger than %1, so Draw stopped."), UpdateUI.size_text(r.limit or Updater.MAX_ZIP_BYTES))
    end,
    sink = function(r)
        return T(_("the download could not be saved (%1)."), r.error)
    end,
    rate_limited = function(r)
        local minutes = r.wait and math.max(1, math.ceil(r.wait / 60))
        if minutes then
            return T(_("GitHub answers at most 60 update checks an hour from one network without a GitHub account, and they are used up. Try again in about %1 minutes."), minutes)
        end
        return _("GitHub answers at most 60 update checks an hour from one network without a GitHub account, and they are used up. Try again within the hour.")
    end,
    no_release = function()
        return _("there is no release on GitHub yet.")
    end,
    bad_json = function(r)
        return T(_("GitHub's answer about the latest release could not be read (%1)."), r.error)
    end,
    no_tag = function(r)
        return T(_("GitHub's answer about the latest release could not be read (%1)."), r.error)
    end,
    no_zip = function(r)
        return T(_("the latest release, %1, has no %2."), r.tag, Updater.ZIP)
    end,
    no_checksum = function(r)
        return T(_("the latest release, %1, has no checksum file (%2), so its download could not be checked."), r.tag, Updater.SUM)
    end,
    bad_url = function(r)
        return T(_("a file of the latest release, %1, is not on GitHub (%2), so Draw stopped."), r.tag, r.error)
    end,
    not_plugins = function(r)
        return T(_("Draw cannot update itself here: %1."), r.error)
    end,
    plugin_missing = function(r)
        return T(_("Draw's folder %1 is missing. An earlier update left the installed version in %2: copy it back to %1 over USB."), r.path, r.old)
    end,
    cleanup = function(r)
        return T(_("the files of an earlier update in %1 could not be deleted (%2)."), r.path, r.error)
    end,
    work = function(r)
        return T(_("the work folder %1 could not be made (%2). Is the storage full?"), r.path, r.error)
    end,
    bad_checksum = function()
        return T(_("the checksum file of the release (%1) holds no checksum."), Updater.SUM)
    end,
    write = function(r)
        return T(_("the download could not be saved (%1). Is the storage full?"), r.error)
    end,
    checksum = function()
        return _("the download does not match its checksum: it is damaged or incomplete. Try again.")
    end,
    unpack = function(r)
        return T(_("the download could not be unpacked (%1)."), r.error)
    end,
    content = function(r)
        return T(_("the download is not the Draw plugin as expected (%1)."), r.error)
    end,
    version = function(r)
        return T(_("the download says it is %1, not the release's %2."), r.found, r.tag)
    end,
    swap_aside = function(r)
        return T(_("the installed plugin could not be moved aside (%1)."), r.error)
    end,
    swap_in = function(r)
        return T(_("the new plugin could not be put in place (%1), so the installed one was put back."), r.error)
    end,
    swap_lost = function(r)
        return T(_("the new plugin could not be put in place (%1) and the installed one could not be put back (%2). Draw's folder %3 is missing now; the installed version is in %4. Copy that folder back to %3 over USB before KOReader restarts, or Draw is gone after the restart."),
            r.error, r.back_error, r.path, r.old)
    end,
    bug = function(r)
        return T(_("an error in Draw: %1"), r.error)
    end,
}

-- Kinds after which the installed plugin is not as it was, or never was.
local NO_FOOTER = { swap_lost = true, plugin_missing = true }

-- The message for a failure of check() (stage check) or of install() of
-- the release with `tag`.
function UpdateUI.failure_text(r, tag)
    r.tag = r.tag or tag
    local reason = REASONS[r.kind]
    local text = reason and reason(r) or T(_("an unknown failure (%1)."), tostring(r.kind))
    if r.stage == "check" or r.kind == "not_plugins" then
        return T(_("Draw could not check for an update: %1"), text) .. "\n\n" .. NOTHING_CHANGED
    end
    local head = tag and T(_("Draw was not updated to %1: %2"), tag, text) or T(_("Draw was not updated: %1"), text)
    if NO_FOOTER[r.kind] then
        return head
    end
    return head .. "\n\n" .. UNCHANGED
end

-- The question after a check, with both version numbers: the text and
-- the label of the button that installs.
function UpdateUI.offer_text(check)
    local release = check.release
    local tag = release.tag
    local size = UpdateUI.size_text(release.zip.size)
    if check.relation == "older" then
        return T(_("A new version of Draw is out.\n\nInstalled: %1\nLatest: %2 (%3)\n\nUpdate downloads it from GitHub, checks it and replaces the plugin. KOReader then needs a restart."),
            check.installed, tag, size), _("Update")
    elseif check.relation == "same" then
        return T(_("You have the latest version of Draw.\n\nInstalled: %1\nLatest: %2\n\nInstall again only to repair a damaged installation."),
            check.installed, tag), _("Install again")
    elseif check.relation == "newer" then
        return T(_("The installed Draw is newer than the latest release.\n\nInstalled: %1\nLatest: %2\n\nInstall %2 only to go back to it."),
            check.installed, tag), T(_("Install %1"), tag)
    elseif check.installed == nil then
        return T(_("This Draw is a development build without a version number, so it cannot be compared with the latest release.\n\nInstalled: development build\nLatest: %1 (%2)\n\nInstall %1 only to replace this build with it."),
            tag, size), T(_("Install %1"), tag)
    end
    return T(_("These versions cannot be compared.\n\nInstalled: %1\nLatest: %2 (%3)\n\nInstall %2 only to replace the installed one with it."),
        check.installed, tag, size), T(_("Install %1"), tag)
end

-- The question to restart, after an update went in.
function UpdateUI.restart_text(tag)
    return T(_("Draw %1 is installed. Restart KOReader to use it.\n\nUntil the restart the old version keeps running, so restart before you go on drawing."), tag)
end

-- Saves and closes an open note, then asks to restart with KOReader's own
-- question (Restart now, Restart later). When the note cannot be saved
-- it stays open and nothing is asked.
function UpdateUI.ask_restart(tag)
    local open = Canvas.current()
    if open then
        if not open:save_now() then
            tell(T(_("Draw %1 is installed, but the open note could not be saved. Close the note, then restart KOReader."), tag))
            return
        end
        UIManager:close(open)
    end
    if UIManager.askForRestart then
        UIManager:askForRestart(UpdateUI.restart_text(tag))
    else
        tell(UpdateUI.restart_text(tag))
    end
end

-- Downloads and installs the release, then asks to restart.
function UpdateUI.install(ctx, release)
    local msg = status()
    local tag = release.tag
    local total = release.zip.size
    local downloading = T(_("Downloading Draw %1 (%2) from GitHub…"), tag, UpdateUI.size_text(total))
    local shown_at, shown_percent = -math.huge, 0
    local clock = ctx.clock or (ctx.net and ctx.net.socket and ctx.net.socket.gettime) or os.time
    ctx.on_stage = function(stage)
        if stage == "download" then
            msg.show(downloading)
        elseif stage == "unpack" then
            msg.show(T(_("Checking and installing Draw %1…"), tag))
        end
    end
    local function progress(bytes, size)
        size = size or total
        if not (size and size > 0) then
            return
        end
        local percent = math.floor(math.min(bytes, size) * 100 / size)
        local now = clock()
        if percent - shown_percent >= UpdateUI.PROGRESS_STEP and now - shown_at >= UpdateUI.PROGRESS_SECONDS then
            shown_at, shown_percent = now, percent
            msg.show(downloading .. "\n" .. string.format("%d%%", percent))
        end
    end
    msg.show(T(_("Getting the checksum of Draw %1 from GitHub…"), tag))
    local result = blocking(msg, function() return Updater.install(ctx, release, progress) end)
    ctx.on_stage = nil
    if not result.ok then
        logger.warn("kobodraw: update to", tag, "failed:", result.kind, result.stage, result.error)
        tell(UpdateUI.failure_text(result, tag))
        return
    end
    logger.info("kobodraw: updated to", tag)
    if result.leftover then
        logger.warn("kobodraw: the update's work folder stays until the next update:", result.leftover, result.cleanup_error)
    end
    UpdateUI.ask_restart(tag)
end

-- Checks for the latest release and asks what to do.
function UpdateUI.check(ctx)
    local msg = status()
    msg.show(_("Checking GitHub for the latest version of Draw…"))
    local result = blocking(msg, function() return Updater.check(ctx) end)
    if not result.ok then
        result.stage = result.stage or "check"
        logger.warn("kobodraw: update check failed:", result.kind, result.error)
        tell(UpdateUI.failure_text(result))
        return
    end
    local text, ok_text = UpdateUI.offer_text(result)
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = ok_text,
        cancel_text = result.relation == "same" and _("Close") or _("Cancel"),
        ok_callback = function()
            -- After the question has closed.
            UIManager:nextTick(function() UpdateUI.install(ctx, result.release) end)
        end,
    })
end

-- Draw > Update. opts: net ({ socket, ssl }), plugin_dir (default the
-- folder this plugin was loaded from).
function UpdateUI.start(opts)
    local ctx = UpdateUI.context(opts)
    ShareUI.when_connected(_("Waiting for Wi-Fi to check for an update…"), function()
        UpdateUI.check(ctx)
    end, {
        no_wifi = _("Wi-Fi did not connect, so Draw could not check for an update. Check Wi-Fi and try again."),
        busy = _("Wi-Fi is still connecting from an earlier request. Try again in a moment."),
    })
end

return UpdateUI
