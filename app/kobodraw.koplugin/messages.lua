--[[
Texts the user sees about the hub connection: why the tablet stopped
connecting, how a pairing ended, what Test connection found, why a Mac
screen picture did not load, and how Sync notes now went.
]]

local _ = require("gettext")
local T = require("ffi/util").template

local Messages = {}

-- Why the stroke connection stopped, by the sync client's block reason.
-- host is the hub address in use.
local BLOCK = {
    not_paired = function()
        return _("This tablet is not paired with a Mac. Open the Draw menu and tap Pair with Mac.")
    end,
    unknown_mac = function(host)
        return T(_("This tablet is not paired with the Mac at %1. Open the Draw menu and tap Pair with Mac."), host)
    end,
    no_tls = function()
        return _("This KOReader has no TLS support (LuaSec is missing), so the tablet cannot talk to the hub. Update KOReader.")
    end,
    cert_changed = function(host)
        return T(_("The certificate of the Mac at %1 changed, so the tablet stopped connecting. This happens when the hub's data folder was reset, or when another computer answers at this address. Pair with the Mac again, or tap the sync cell to try once more."), host)
    end,
    denied = function()
        return _("This Mac forgot this tablet. Pair again.")
    end,
}

-- True for a reason that stops all connecting until the tablet pairs again
-- or the problem is fixed.
function Messages.is_block(reason)
    return BLOCK[reason] ~= nil
end

function Messages.block(reason, host)
    local text = BLOCK[reason]
    if text then
        return text(host or _("this address"))
    end
    return T(_("The tablet stopped connecting: %1"), tostring(reason))
end

-- A wait in seconds as words: seconds below two minutes, minutes above.
local function duration(seconds)
    seconds = math.max(1, math.ceil(tonumber(seconds) or 60))
    if seconds >= 120 then
        return T(_("%1 minutes"), math.ceil(seconds / 60))
    end
    return T(_("%1 seconds"), seconds)
end

-- How a pairing that did not end in paired went, by the result's reason.
local PAIR_FAILED = {
    declined = function()
        return _("Pairing was declined on the Mac.")
    end,
    wrong_code = function()
        return _("The Mac says the code did not match. Pair again and type the code exactly as the tablet shows it.")
    end,
    timeout = function()
        return _("Nobody typed the code on the Mac in time. Pair again.")
    end,
    busy = function()
        return _("The Mac is pairing with another tablet right now. Try again in a minute.")
    end,
    wait = function(result)
        return T(_("The Mac only asks once a minute. Try again in %1."), duration(result.seconds))
    end,
    not_armed = function()
        return _("The Mac is not ready to pair. On the Mac, choose Pair a tablet in the KoboDraw chooser or run kobodraw-hub pair, then tap Pair with Mac again.")
    end,
    closed = function(result)
        return T(_("Pairing is closed on the Mac after three tries that did not work. It opens again in %1, or when the hub restarts."), duration(result.seconds))
    end,
    mismatch = function()
        return _("The code did not match. Pair again and type the code exactly as the tablet shows it. If it keeps failing, type the Mac's address under Hub address instead of letting the tablet find the Mac.")
    end,
    connect = function(result)
        return T(_("Could not reach the hub.\n%1"), tostring(result.error))
    end,
    lost = function()
        return _("The hub closed the connection before pairing finished.")
    end,
    no_answer = function()
        return _("The hub stopped answering. Pair again.")
    end,
    bad_reply = function()
        return _("The hub sent something the tablet does not understand. Check that the hub and the plugin are up to date.")
    end,
}

-- The message for a finished pairing: { ok, pairing } or { ok = false,
-- reason, seconds, error }.
function Messages.pair_result(result)
    if result.ok then
        local hub = result.pairing.hub
        if hub then
            return T(_("Paired with %1."), hub)
        end
        return _("Paired with the Mac.")
    end
    local text = PAIR_FAILED[result.reason]
    if text then
        return text(result)
    end
    return T(_("Pairing failed: %1"), tostring(result.reason))
end

-- What to do when no Mac answers the search of the network.
local function no_mac_answered()
    return _("No Mac answered on this network. Check that the Mac is awake, that the hub runs on it (a hub from before this version does not answer) and that both are on the same Wi-Fi. Some routers keep such questions from reaching a Mac on a cable; then type the address.")
end

-- One hub found on the network, as a line to pick: its name, address and
-- whether this tablet is paired with it. hub is { ip, name }.
function Messages.hub_choice(hub, paired)
    local name = hub.name or _("A Mac")
    if paired then
        return T(_("%1 at %2 (paired)"), name, hub.ip)
    end
    return T(_("%1 at %2 (not paired)"), name, hub.ip)
end

-- Why Find the Mac on this network found nothing. result is the search
-- result { hubs, error }.
function Messages.find_none(result)
    if result.error then
        return T(_("The tablet could not ask the network. Check that Wi-Fi is on.\n%1"), tostring(result.error))
    end
    return no_mac_answered()
end

-- Why Pair with Mac could not start: `failure` says what was wrong with
-- the address set, followed by why the network gave no Mac to pair with.
function Messages.pair_none(failure, result)
    local why
    if result.error then
        why = T(_("The tablet could not ask the network for a Mac either.\n%1"), tostring(result.error))
    elseif #result.hubs > 0 then
        why = _("No Mac on this network has pairing open. Open pairing on the Mac first: choose Pair a tablet in the KoboDraw chooser, or run kobodraw-hub pair. Then tap Pair with Mac again.")
    else
        why = no_mac_answered() .. "\n" .. _("Open pairing on the Mac first: choose Pair a tablet in the KoboDraw chooser, or run kobodraw-hub pair. Then tap Pair with Mac again.")
    end
    return failure .. "\n\n" .. why
end

-- The message for Test connection. `where` is { host, port }; result.mac
-- is the paired Mac that answered, when one did.
function Messages.test_result(result, where)
    if result.ok then
        local hub = result.mac and result.mac.hub
        return T(_("Connected to %1 at %2:%3.\nIt holds %4 notes."),
            hub or _("the hub"), where.host, where.port, result.notes)
    end
    if BLOCK[result.kind] then
        return Messages.block(result.kind, where.host)
    end
    if result.kind == "tls" then
        return T(_("The hub at %1:%2 did not finish a secure connection. Check that the hub is up to date.\n%3"),
            where.host, where.port, tostring(result.error))
    end
    if result.kind == "bad_reply" then
        return T(_("The hub at %1:%2 answered something the tablet does not understand. Check that the hub and the plugin are up to date.\n%3"),
            where.host, where.port, tostring(result.error))
    end
    return T(_("Could not reach the hub at %1:%2.\n%3"), where.host, where.port, tostring(result.error))
end

-- Why a Mac screen picture did not load, from a fetch failure { kind,
-- error } that is not a blocked state.
function Messages.background_failure(failure)
    if failure.kind == "missing" then
        return _("The Mac has no screen picture for this note.")
    end
    return _("Could not load the Mac screen.")
end

-- The name of the Mac a sync talks to: the one that answered, else the one
-- expected at the address (`where.hub`), else a generic name.
local function mac_name(result, where)
    return (result and result.mac and result.mac.hub) or where.hub or _("the Mac")
end

-- Shown while Sync notes now opens its connection. `where` is { host,
-- hub }, hub being the name of the Mac expected there, or nil.
function Messages.sync_connecting(where)
    return T(_("Connecting to %1 at %2..."), mac_name(nil, where), where.host)
end

-- Shown while Sync notes now sends `total` notes to the Mac named `hub`.
function Messages.sync_sending(total, hub)
    if total == 1 then
        return T(_("Sending 1 note to %1..."), hub or _("the Mac"))
    end
    return T(_("Sending %1 notes to %2..."), total, hub or _("the Mac"))
end

-- Wi-Fi was turned on for Sync notes now but did not connect.
function Messages.sync_no_wifi()
    return _("Wi-Fi did not connect, so no notes were sent. Check Wi-Fi and try again.")
end

-- How many notes came back from the hub with changes made on the Mac.
local function merged_text(result)
    if result.merged == 1 and result.sent == 1 then
        return "\n" .. _("It came back with changes made on the Mac, which are now on the tablet too.")
    end
    if (result.merged or 0) > 0 then
        return "\n" .. T(_("%1 of them came back with changes made on the Mac, which are now on the tablet too."), result.merged)
    end
    return ""
end

-- The message for Sync notes now. `where` is { host, port, hub }; result
-- is what SyncClient.push_notes returned. note_name names the one note
-- that was sent from the notes list, or is nil when every note the hub
-- lacked was sent.
function Messages.sync_result(result, where, note_name)
    local name = mac_name(result, where)
    if result.ok then
        if note_name and result.sent == 1 then
            return T(_("Sent \"%1\" to %2 at %3."), note_name, name, where.host) .. merged_text(result)
        end
        if result.sent == 0 then
            return T(_("%1 at %2 already has every note from this tablet. Nothing was sent."), name, where.host)
        end
        if result.sent == 1 then
            return T(_("Sent 1 note to %1 at %2."), name, where.host) .. merged_text(result)
        end
        return T(_("Sent %1 notes to %2 at %3."), result.sent, name, where.host) .. merged_text(result)
    end
    if BLOCK[result.kind] then
        return Messages.block(result.kind, where.host)
    end
    if result.kind == "connect" then
        return T(_("Could not reach %1 at %2:%3. Check that the Mac is awake, that the hub runs on it and that both are on the same Wi-Fi.\n%4"),
            name, where.host, where.port, tostring(result.error))
    end
    if (result.sent or 0) > 0 then
        return T(_("The connection to %1 broke after %2 of %3 notes. Tap Sync notes now again to send the rest.\n%4"),
            name, result.sent, result.total, tostring(result.error))
    end
    if result.kind == "lost" then
        return T(_("%1 at %2 stopped answering, so no notes were sent. Try again; if it keeps failing, restart the hub.\n%3"),
            name, where.host, tostring(result.error))
    end
    return Messages.test_result(result, where)
end

return Messages
