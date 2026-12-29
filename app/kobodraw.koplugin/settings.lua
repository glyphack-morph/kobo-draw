--[[
Plugin settings: defaults plus a thin wrapper around a LuaSettings file in
KOReader's settings folder (kobodraw.lua).
]]

local PairedMacs = require("kobodraw.paired_macs")
local Protocol = require("kobodraw.protocol")

local Settings = {}
Settings.__index = Settings

Settings.DEFAULTS = {
    hub_host = "",
    hub_port = Protocol.DEFAULT_PORT,
    -- How live ink is refreshed: a2_pen, a2, du or ui. DU is KOReader's own
    -- fast path and the safe default; a2_pen talks to the driver directly.
    refresh_mode = "du",
    -- Send one refresh per this many pen samples. A high value together with
    -- the interval below means refreshes are paced by time.
    refresh_every = 100,
    -- Also send a refresh once this many ms passed since the last one; 0 means
    -- only the sample count decides. 16 ms is about one panel frame.
    refresh_interval_ms = 16,
    cleanup_delay_ms = 600,
    -- How the clean refresh after writing is sent for black ink: "full"
    -- (REAGL as a full update, the sharpest, but black ink blinks),
    -- "gentle" (a partial update that leaves unchanged pixels alone) or
    -- "off". Coloured ink always gets the full one, since colour only
    -- shows with it.
    cleanup_mode = "full",
    eraser_radius = 12,
    eraser_mode = "stroke",
    color = "#1e1e1e",
    width = 1,
    text_size = 28,
    -- Turn a pen stroke into a line, rectangle, ellipse or diamond when the
    -- pen rests still at its end (snap.lua).
    snap_shapes = true,
    -- A long press on a picture in a book shows it in KOReader's image
    -- viewer with Draw buttons above its own (main.lua). Off leaves the
    -- long press to KOReader.
    picture_hold = true,
    -- Page pattern new notes get: "none", "lined", "grid" or "dotted".
    -- Each note keeps its own (paper.lua).
    paper = "none",
    -- How a page canvas (notes beside a page of a book) shows the book:
    -- "page", one page at a time, the page buttons turning to the next
    -- (canvas_pages.lua), or "column", all pages in one column on one
    -- canvas, the page buttons moving by one page (canvas_column.lua).
    page_notes = "column",
    -- When the page of a flowing book (EPUB) under a note is drawn sharp at
    -- another zoom than the reader's: "zoom", after every zoom, "clean", on a
    -- tap on Clean, or "off", never; else it is stretched, which is less work
    -- (PageBackdrop:quick).
    page_text = "zoom",
    -- A sideways pen swipe over a book page in the reader opens the page
    -- canvas (page_notes.lua). Off leaves the pen in the reader to
    -- KOReader: no stylus observer and no swipe zones.
    pen_swipe = true,
    -- The pen writes straight on the book page in the reader, into the
    -- page's note (page_ink.lua, a test version). While on, a pen swipe
    -- opens the canvas only with the pen key that pans held.
    pen_on_page = true,
    -- What the pen does there: "write", or "highlight" the words it goes
    -- over in KOReader (PageInk:highlight).
    page_pen = "write",
    -- "(" and ")" written around words of a book page, there or in the
    -- canvas beside it, make them a KOReader highlight
    -- (Highlights.parentheses).
    paren_highlights = true,
    -- Device pixels drawn per unit of strokeWidth at zoom 1 for shapes,
    -- lines and arrows; arrowheads grow by the same factor (arrowhead.lua).
    width_multiplier = 3,
    -- The same for pen strokes. 4.25 is what Excalidraw draws them with, so
    -- ink looks as heavy on the tablet as on the computer.
    pen_multiplier = 4.25,
    cpu_boost = false,
    -- Send every screen update through KOReader instead of straight to the
    -- MTK display driver: slower and without the waits for running
    -- updates, a way out if the direct updates misbehave on a device.
    koreader_updates = false,
    -- Paint only through KOReader's own BlitBuffer calls, never straight
    -- into buffer memory: slower, a way out if the fast painter misbehaves
    -- on a device (raster.lua, scroll.lua, stretch.lua).
    safe_painting = false,
    -- Open a note with the toolbar shown instead of collapsed to its dot.
    show_toolbar = false,
    -- The toolbar opens from the top right corner instead of the top left
    -- one, for the left hand (toolbar.lua).
    bars_right = false,
    -- Which stylus key pans: "btn331" (BTN_STYLUS, the barrel side button
    -- in the kernel driver; KOReader names it "Eraser") or "btn332"
    -- (BTN_STYLUS2, the eraser in the kernel driver; KOReader names it
    -- "Highlighter"). The other key, and a real tool type 2, erase.
    pan_button = "btn332",
    -- Use KOReader's tracking id instead of pressure to tell touch from
    -- hover, for pens or emulators that report no pressure.
    pen_no_pressure = false,
    -- Write refresh, pen and cleanup details to KOReader's log.
    debug_log = false,
    -- Paint live strokes in pure black whatever the chosen colour. The two
    -- level waveforms (DU, A2) leave dark grey pixels alone, so Excalidraw's
    -- near black #1e1e1e would not show until the clean refresh. The true
    -- colour appears with that refresh and is what the file stores.
    live_black = true,
    -- Ask the driver to dither live refreshes (Y8 to Y1 for DU and A2).
    live_dither = false,
    -- Refresh after a pan or zoom ends: "full" flashes once and wipes the
    -- ghosts the fast waveform leaves while dragging; "partial" is gentler
    -- but can leave faint traces.
    gesture_end_refresh = "full",
    -- Refresh of the rough frames shown while the canvas is dragged or
    -- zoomed: "a2_fast" (a first DU frame, then A2 without the colour
    -- processing, straight to the driver on MTK Kobos; the default since
    -- 0.5.3, after it felt faster than "fast" on a Libra Colour), "fast"
    -- (DU without the colour processing straight to the driver), "du"
    -- (KOReader's DU), or "off" to leave the page still until the drag
    -- ends. Without the direct driver access every mode but "off" sends
    -- KOReader's DU. Frames follow the panel: each goes out once the one
    -- before is shown. Older values are read as their replacements
    -- (Settings.RENAMED).
    drag_refresh = "a2_fast",
    -- Draw a status line of pen samples, contacts, pressure, tool type, pen
    -- keys, refresh mode and sync under the toolbar, and log it.
    pen_diagnostics = false,
    -- How long the display chip stays powered after an update while a note
    -- is open, in ms; 0 leaves the driver default (500) alone.
    display_pwrdown_delay = 5000,
    -- Folder that receives exported .excalidraw files; empty means the
    -- KOReader home folder or /mnt/onboard.
    export_dir = "",
    -- Send the pen position while it floats above the screen, when the hub
    -- asks for it, so the Mac can show where the pen points.
    hover_cursor = true,
    -- Send the notes the Mac lacks when the device goes to sleep, if Wi-Fi
    -- is on and the Mac answers (sleep_send.lua).
    send_before_sleep = false,
    -- Ignore finger drags, pinches and two finger taps on the canvas.
    pan_lock = false,
    -- Show notes with the screen turned on its side.
    landscape = false,
    -- Hub addresses used before, newest first.
    hub_history = nil,
    -- The Macs this tablet is paired with, a list of { fingerprint, token,
    -- hub, host, seen } (see paired_macs.lua).
    pairings = nil,
    -- One pairing { token, fingerprint, hub } stored on its own.
    -- paired_macs moves it into pairings and deletes it.
    pairing = nil,
    last_note = nil,
    -- Share by email (share_ui.lua). Every field is set by hand: the mail
    -- server is never guessed from an address. email_security is "ssl"
    -- (TLS from the start, usually port 465) or "starttls" (usually port
    -- 587); there is no unencrypted choice. An empty email_from sends from
    -- the account. email_to is the recipient the Share dialog starts with.
    email_server = "",
    email_port = 465,
    email_security = "ssl",
    email_account = "",
    email_from = "",
    -- The app password, stored in this settings file on the tablet. Never
    -- shown, logged, reported or sent anywhere but to the mail server.
    email_password = "",
    email_to = "",
}

-- Settings that never leave the tablet in a report (the Speed test report
-- goes to the hub and the log): addresses, pairings, folders and the
-- email account with its password.
Settings.PRIVATE = {
    hub_host = true,
    hub_history = true,
    pairings = true,
    pairing = true,
    last_note = true,
    export_dir = true,
    email_server = true,
    email_port = true,
    email_security = true,
    email_account = true,
    email_from = true,
    email_password = true,
    email_to = true,
}

-- Settings included in tablet reports. Keep privacy filtering here so the
-- speed test and log report cannot drift apart.
function Settings.report_values(settings)
    local keys = {}
    for k in pairs(Settings.DEFAULTS) do
        if not Settings.PRIVATE[k] then
            keys[#keys + 1] = k
        end
    end
    table.sort(keys)
    local values = {}
    for _, k in ipairs(keys) do
        local v = settings:get(k)
        values[#values + 1] = { k, type(v) == "table" and "(table)" or tostring(v) }
    end
    return values
end

-- The number settings and the numbers each takes: whole (no fraction),
-- min (at least), above (more than) and max (at most). Settings.number
-- checks a typed value against them; the settings menu and the email
-- settings refuse anything else and say why (Messages.number_refused),
-- and Settings:get reads a stored value they refuse as not set.
Settings.NUMBERS = {
    hub_port = { whole = true, min = 1, max = 65535 },
    email_port = { whole = true, min = 1, max = 65535 },
    refresh_every = { whole = true, min = 1 },
    refresh_interval_ms = { whole = true, min = 0 },
    cleanup_delay_ms = { whole = true, min = 0 },
    display_pwrdown_delay = { whole = true, min = 0 },
    pen_multiplier = { above = 0 },
    width_multiplier = { above = 0 },
    eraser_radius = { above = 0 },
}

-- Stored values of older versions and what they read as now: the drag
-- refresh "a2" was the A2 of early versions, "a2_pen" the A2 pen mode drag
-- that "a2_fast" replaced.
Settings.RENAMED = {
    drag_refresh = { a2 = "fast", a2_pen = "a2_fast" },
}

-- How many hub addresses the history keeps.
Settings.HUB_HISTORY_SIZE = 8

-- `store` is any object with readSetting, saveSetting and flush (LuaSettings).
function Settings.new(store)
    return setmetatable({ store = store }, Settings)
end

-- Opens the plugin's settings file inside KOReader.
function Settings.open()
    local DataStorage = require("datastorage")
    local LuaSettings = require("luasettings")
    return Settings.new(LuaSettings:open(DataStorage:getSettingsDir() .. "/kobodraw.lua"))
end

-- The number in `value` (typed text, spaces around it allowed, or a
-- number) when the number setting `key` takes it (Settings.NUMBERS), else
-- nil.
function Settings.number(key, value)
    local rule = Settings.NUMBERS[key]
    local n = tonumber(value)
    if not rule or not n or n ~= n or n == math.huge or n == -math.huge
        or (rule.whole and n % 1 ~= 0)
        or (rule.min and n < rule.min)
        or (rule.above and n <= rule.above)
        or (rule.max and n > rule.max) then
        return nil
    end
    return n
end

-- The value of a setting, its default while it is not set. A stored
-- number its rule refuses (Settings.number; saved before the checks, or
-- edited by hand) counts as not set, and is left in the file.
function Settings:get(key)
    local v = self.store:readSetting(key)
    if v ~= nil and Settings.NUMBERS[key] then
        v = Settings.number(key, v)
    end
    if v == nil then
        return Settings.DEFAULTS[key]
    end
    local renamed = Settings.RENAMED[key]
    if renamed and renamed[v] ~= nil then
        return renamed[v]
    end
    return v
end

function Settings:set(key, value)
    self.store:saveSetting(key, value)
    self.store:flush()
end

-- Hub addresses used before, newest first.
function Settings:hub_history()
    return self:get("hub_history") or {}
end

-- The paired Macs as a PairedMacs list that writes every change back to
-- this file. A pairing stored on its own under `pairing` is moved into it,
-- with the hub address in use as the address it was paired at.
function Settings:paired_macs()
    local macs = PairedMacs.new(self:get("pairings"), function(list) self:set("pairings", list) end)
    local old = self:get("pairing")
    if old == nil then
        return macs
    end
    if type(old) == "table" then
        macs:add({ fingerprint = old.fingerprint, token = old.token, hub = old.hub, host = self:get("hub_host") })
    end
    self:set("pairing", nil)
    return macs
end

-- Makes `host` the hub address and moves it to the front of the history.
function Settings:use_hub(host)
    if host == "" then
        self:set("hub_host", host)
        return
    end
    local history = { host }
    for __, old in ipairs(self:hub_history()) do
        if old ~= host and #history < Settings.HUB_HISTORY_SIZE then
            history[#history + 1] = old
        end
    end
    self.store:saveSetting("hub_history", history)
    self:set("hub_host", host)
end

-- Drops every address of the history but the hub address in use. The
-- paired Macs keep the addresses they were last seen at.
function Settings:forget_old_hubs()
    local host = self:get("hub_host")
    self:set("hub_history", host ~= "" and { host } or {})
end

return Settings
