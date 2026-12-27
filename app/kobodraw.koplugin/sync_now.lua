--[[
Sync notes now: makes the notes the same on the tablet and on a paired Mac
without opening a note, on a short connection of its own
(SyncClient.push_notes) with the same pinned certificate and token as the
stroke connection. Each note that is not the same on both sides goes to
the Mac and comes back with the Mac's changes, when it has any.

With more than one paired Mac it first asks which one to send to, and the
Mac picked becomes the hub address in use, as picking it under Hub address
does. When the Mac does not answer, the same question comes up, so another
Mac, one found on the network or a typed address can be tried at once.
Wi-Fi is only turned on by the tap that started it, as the sync cell on
the canvas does, under the same waiting dialog with Cancel as Share by
email. The screen waits while the notes go, with a message that says to
which Mac and how many.

run_quiet is the same sending without a tap, before the device sleeps and
for other plugins (KoboDraw:send_quietly in main.lua): it shows and asks
nothing.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local T = require("ffi/util").template
local _ = require("gettext")

local Messages = require("kobodraw.messages")
local Protocol = require("kobodraw.protocol")
local ShareUI = require("kobodraw.share_ui")
local SyncClient = require("kobodraw.sync")
local Reports = require("kobodraw.reports")

local SyncNow = {}
SyncNow.__index = SyncNow

-- Seconds each step of opening the connection may take.
SyncNow.OPEN_TIMEOUT = 5
-- The same for run_quiet, where nobody is told why the screen waits.
SyncNow.QUIET_OPEN_TIMEOUT = 2
-- Seconds the pages of the open book that still wait for their picture may
-- take before the notes are sent (prepare): after a tap, and for run_quiet.
SyncNow.PREPARE = 10
SyncNow.QUIET_PREPARE = 2
-- Seconds all the notes may take before the device sleeps. The newest go
-- first; the rest goes at the next sleep.
SyncNow.SLEEP_LIMIT = 10

-- The reason run_quiet gives for the kinds of SyncClient.push_notes; the
-- others are "failed".
local QUIET_REASONS = { not_paired = "not_paired", unknown_mac = "not_paired", denied = "not_paired",
    connect = "no_answer" }

local function tell(text)
    UIManager:show(InfoMessage:new{ text = text, modal = true })
end

local function now_s()
    return time.to_s(time.now())
end

-- opts: shared (the plugin's shared state: settings, store, sync, net,
-- macs, pair_run), use_hub(host) switches the hub address in use,
-- find_mac(after) and type_address(after) are the Hub address menu's
-- Find the Mac on this network and Type an address, which call after()
-- once the address in use changed. prepare(budget) finishes what still
-- waits to be written of the open book's notes, so it goes along.
function SyncNow.new(opts)
    return setmetatable({ prepare = opts.prepare, shared = opts.shared, use_hub = opts.use_hub, find_mac = opts.find_mac,
        type_address = opts.type_address }, SyncNow)
end

-- The one question "which Mac": shows the paired Macs by name and address,
-- the one in use first and marked (or the address in use when no paired
-- Mac is known there), then Find the Mac on this network and Type an
-- address, and returns true. Picking a Mac makes its address the hub
-- address in use and then calls after(); the other two call after() once
-- they changed the address. Unless `always`, it returns false and shows
-- nothing with one paired Mac or none.
function SyncNow:pick_mac(title, after, always)
    local s = self.shared
    local choices = s.macs:choices(s.settings:get("hub_host"))
    if not always and (s.macs:count() < 2 or #choices < 2) then
        return false
    end
    local dialog
    local buttons = {}
    for __, c in ipairs(choices) do
        local label
        if not c.mac then
            label = T(_("%1, the address in use"), c.host)
        else
            label = T("%1 (%2)", c.mac.hub or _("Mac"), c.host)
            if c.current then
                label = T(_("%1, in use"), label)
            end
        end
        buttons[#buttons + 1] = {
            {
                text = label,
                callback = function()
                    UIManager:close(dialog)
                    if c.host ~= s.settings:get("hub_host") then
                        self.use_hub(c.host)
                    end
                    after()
                end,
            },
        }
    end
    local function then_close(fn)
        return function()
            UIManager:close(dialog)
            fn(after)
        end
    end
    buttons[#buttons + 1] = {
        { text = _("Find the Mac on this network"), callback = then_close(self.find_mac) },
    }
    buttons[#buttons + 1] = {
        { text = _("Type an address"), callback = then_close(self.type_address) },
    }
    buttons[#buttons + 1] = {
        { text = _("Cancel"), callback = function() UIManager:close(dialog) end },
    }
    -- Modal, so it shows above the canvas when asked from there (a long
    -- press on the sync cell, or a tap on it that found no Mac) instead
    -- of under it.
    dialog = ButtonDialog:new{ title = title, title_align = "center", modal = true, buttons = buttons }
    UIManager:show(dialog)
    return true
end

-- Asks "which Mac" after the Mac in use did not answer, with its name
-- and address in the title, even with a single paired Mac.
function SyncNow:ask_where(after)
    local s = self.shared
    local host = s.settings:get("hub_host")
    local mac = s.macs:at_host(host)
    self:pick_mac(Messages.sync_where({ host = host, hub = mac and mac.hub }), after, true)
end

-- Where to send, as { host, port, hub }: the hub address in use and the
-- name of the paired Mac known there. With no address set and a single
-- paired Mac, that Mac's address becomes the one in use. nil when there is
-- no address.
function SyncNow:target()
    local s = self.shared
    local settings = s.settings
    local host = settings:get("hub_host")
    if not host or host == "" then
        local only = s.macs:count() == 1 and s.macs:choices(nil)[1]
        if only then
            host = only.host
            self.use_hub(host)
        end
    end
    if not host or host == "" then
        return nil
    end
    local mac = s.macs:at_host(host)
    return {
        host = host,
        port = tonumber(settings:get("hub_port")) or Protocol.DEFAULT_PORT,
        hub = mac and mac.hub,
    }
end

-- target, telling the user to set an address first when there is none.
function SyncNow:told_target()
    local where = self:target()
    if not where then
        tell(_("Set the hub address first."))
    end
    return where
end

-- Runs fn once Wi-Fi is connected. When it is off, the tap that got here
-- turns it on under ShareUI.when_connected's waiting dialog with Cancel:
-- it keeps the pen off an open note, so the screen never starts waiting
-- for the notes in the middle of a stroke, and it says when Wi-Fi is busy
-- or does not come on.
function SyncNow:when_connected(where, fn)
    ShareUI.when_connected(Messages.sync_waiting(where), fn, { no_wifi = Messages.sync_no_wifi() })
end

-- Sends notes and says how it went. opts: ids (the notes to send, nil for
-- every note that is not the same on both sides), note_name (names
-- the one note sent from the notes list), on_done(result) optional.
-- Not being paired and missing TLS support are told before Wi-Fi is
-- turned on.
function SyncNow:run(opts)
    opts = opts or {}
    local s = self.shared
    if s.pair_run then
        tell(_("Pairing is in progress. Try again when it has finished."))
        return
    end
    local missing = SyncClient.missing(s.macs, s.net)
    if missing then
        tell(Messages.block(missing))
        return
    end
    local function go()
        self:go(opts)
    end
    local title = opts.note_name and _("Send this note to which Mac?") or _("Send notes to which Mac?")
    if not self:pick_mac(title, go) then
        go()
    end
end

-- Sends to the hub address in use, once Wi-Fi is on. opts as for run.
function SyncNow:go(opts)
    local where = self:told_target()
    if where then
        self:when_connected(where, function() self:send(where, opts) end)
    end
end

-- Sends every note that is not the same on both sides to the hub address
-- in use, without a dialog, message or question, and only when Wi-Fi is
-- connected already. Returns { ok = true, sent } or { ok = false,
-- reason, sent } with the reason not_paired, no_answer (also without Wi-Fi
-- or an address), busy (pairing) or failed. Unlike Sync notes now it sends
-- no saved reports. opts: limit and on_count as for
-- SyncClient.push_notes, only_new (true: no connection when nothing
-- changed since that Mac had every note).
function SyncNow:run_quiet(opts)
    opts = opts or {}
    local s = self.shared
    if s.pair_run then
        return { ok = false, reason = "busy", sent = 0 }
    end
    local missing = SyncClient.missing(s.macs, s.net)
    local result = { ok = false, kind = missing or "connect" }
    local where = not missing and NetworkMgr:isConnected() and self:target()
    if where then
        self.prepare(SyncNow.QUIET_PREPARE)
    end
    if where and opts.only_new and self:has_all(where) then
        result = { ok = true }
    elseif where then
        result = self:push(where, SyncNow.QUIET_OPEN_TIMEOUT, nil, opts.on_count, opts.limit)
    end
    return { ok = result.ok, sent = result.sent or 0,
        reason = not result.ok and (QUIET_REASONS[result.kind] or "failed") or nil }
end

-- The notes of the tablet with the times that say which are newer, as one
-- string to compare.
local function state_of(store)
    local parts = {}
    for __, note in ipairs(store:list()) do
        parts[#parts + 1] = note.id .. " " .. tostring(note.updated)
    end
    return table.concat(parts, "\n")
end

-- True when no note changed since the Mac at `where` had every one, as
-- the last push of all notes in this session found (push). False when
-- that is not known, as after KOReader starts.
function SyncNow:has_all(where)
    local all = self.shared.had_all
    return all ~= nil and all.mac == self.shared.macs:at_host(where.host) and all.state == state_of(self.shared.store)
end

-- Shows a message in place of `info` (closing it when given) and paints
-- it at once, since the screen waits right after.
local function show_now(info, text)
    if info then
        UIManager:close(info)
    end
    info = InfoMessage:new{ text = text, modal = true }
    UIManager:show(info)
    UIManager:forceRePaint()
    return info
end

-- Opens the connection and sends the notes, the stroke connection held
-- closed meanwhile. timeout is for each step of opening; ids, on_count and
-- limit as for SyncClient.push_notes, whose result it returns.
function SyncNow:push(where, timeout, ids, on_count, limit)
    local s = self.shared
    s.sync:hold()
    local ok, result = pcall(SyncClient.push_notes, {
        net = s.net,
        host = where.host,
        port = where.port,
        macs = s.macs,
        timeout = timeout,
        store = s.store,
        now = now_s,
        ids = ids,
        on_count = on_count,
        limit = limit,
    })
    s.sync:release()
    if not ok then
        logger.err("kobodraw: sync now failed:", result)
        result = { ok = false, kind = "lost", error = tostring(result), sent = 0 }
    end
    logger.info("kobodraw: sync now:", result.ok and "sent" or result.kind, result.sent, result.total, result.error)
    if result.kind == "denied" then
        s.sync:pairings_changed()
    end
    if result.ok and not ids then
        s.had_all = { mac = result.mac, state = state_of(s.store) }
    end
    return result
end

-- Sends the notes (push) with messages about it and tells the result.
function SyncNow:send(where, opts)
    local s = self.shared
    local info = show_now(nil, Messages.sync_connecting(where))
    self.prepare(SyncNow.PREPARE)
    local result = self:push(where, SyncNow.OPEN_TIMEOUT, opts.ids, function(total, mac)
        if total > 0 then
            info = show_now(info, Messages.sync_sending(total, mac.hub))
        end
    end)
    UIManager:close(info)
    if result.kind == "connect" then
        -- Nobody answered: ask where to send instead. Nothing was sent, so
        -- every note still waits for the next sync.
        self:ask_where(function() self:go(opts) end)
    else
        local message = Messages.sync_result(result, where, opts.note_name)
        if result.ok and not opts.ids then
            s.sync:hold()
            local reports_ok, sent = pcall(Reports.send_pending, s, where)
            s.sync:release()
            if not reports_ok then
                logger.err("kobodraw: could not send waiting reports:", sent)
            elseif sent > 0 then
                message = message .. string.format("\n%d report%s sent to the Mac.", sent, sent == 1 and "" or "s")
            end
        end
        tell(message)
    end
    if opts.on_done then
        opts.on_done(result)
    end
end

-- Sends saved reports and the current KOReader log after the same Mac and
-- Wi-Fi questions as Sync notes now. The log stays on the tablet if its
-- transfer fails, ready for the next successful sync.
function SyncNow:send_logs()
    local s = self.shared
    if s.pair_run then
        tell(_("Pairing is in progress. Try again when it has finished."))
        return
    end
    local missing = SyncClient.missing(s.macs, s.net)
    if missing then
        tell(Messages.block(missing))
        return
    end
    local function go(log_path)
        local where = self:told_target()
        if not where then return end
        self:when_connected(where, function()
            local path, save_error = log_path, nil
            if not path then path, save_error = Reports.save(Reports.log_text(900 * 1024, s.settings), "log") end
            s.sync:hold()
            local pending_ok, sent, failed, failures = pcall(Reports.send_pending, s, where, path)
            if not pending_ok then
                s.sync:release()
                tell("Could not send saved reports: " .. tostring(sent))
                return
            end
            local log_ok, log_line, log_result
            if path then
                local call_ok, sent_ok, sent_line, result = pcall(Reports.send_saved, s, where, path)
                if call_ok then
                    log_ok, log_line, log_result = sent_ok, sent_line, result
                else
                    log_ok, log_line = false, "Could not send the log: " .. tostring(sent_ok)
                end
            else
                log_ok, log_line = false, "Could not save the log on the tablet: " .. tostring(save_error)
            end
            s.sync:release()
            if log_ok then Reports.prune_logs() end
            if log_result and log_result.kind == "connect" then
                self:ask_where(function() go(path) end)
                return
            end
            local lines = {}
            if sent > 0 then lines[#lines + 1] = string.format("%d pending report%s sent to the Mac.", sent, sent == 1 and "" or "s") end
            if failed > 0 then lines[#lines + 1] = string.format("%d pending report%s could not be sent.", failed, failed == 1 and "" or "s") end
            if log_ok then
                lines[#lines + 1] = "Log sent to the Mac: " .. tostring(log_result.path or log_result.file)
            else
                lines[#lines + 1] = log_line
                if path then lines[#lines + 1] = "Saved on the tablet: " .. path end
            end
            if #failures > 0 then lines[#lines + 1] = failures[1] end
            tell(table.concat(lines, "\n"))
        end)
    end
    if not self:pick_mac(_("Send logs to which Mac?"), go) then go() end
end

return SyncNow
