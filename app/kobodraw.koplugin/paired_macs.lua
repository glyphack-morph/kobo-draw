--[[
The Macs this tablet is paired with, one entry per hub certificate:

  fingerprint  the pinned certificate, 64 lowercase hex characters
  token        the token the hub gave at pairing, sent as the first line
  hub          the Mac's name
  host         the hub address used when pairing
  seen         the hub address where this certificate last answered
  frames       false when its hub said in its last welcome that it cannot
               keep places (Excalidraw frames): a hub from before places

A connection accepts a certificate when it belongs to any entry and then
uses that entry's token, so the tablet can switch between Macs through the
hub address history without pairing again.

Every change is handed to save(list) at once, so it persists.
]]

local Tls = require("kobodraw.tls")

local PairedMacs = {}
PairedMacs.__index = PairedMacs

-- A stored entry { fingerprint, token, hub, host } from a pairing, or nil
-- when its fingerprint or token is not valid.
local function make_entry(p)
    local fp = Tls.normalize_fingerprint(p.fingerprint)
    if not fp or type(p.token) ~= "string" or p.token == "" then
        return nil
    end
    return { fingerprint = fp, token = p.token, hub = p.hub, host = p.host }
end

-- list: stored entries; broken ones are left out. save(list) persists the
-- list after every change.
function PairedMacs.new(list, save)
    local self = setmetatable({ list = {}, save = save or function() end }, PairedMacs)
    for __, item in ipairs(type(list) == "table" and list or {}) do
        local entry = type(item) == "table" and make_entry(item)
        if entry then
            entry.seen, entry.frames = item.seen, item.frames
            self.list[#self.list + 1] = entry
        end
    end
    return self
end

function PairedMacs:is_empty()
    return #self.list == 0
end

function PairedMacs:count()
    return #self.list
end

-- The entry whose certificate has this fingerprint, or nil.
function PairedMacs:find(fingerprint)
    local fp = Tls.normalize_fingerprint(fingerprint)
    if not fp then
        return nil
    end
    for __, entry in ipairs(self.list) do
        if entry.fingerprint == fp then
            return entry
        end
    end
    return nil
end

-- The Mac at a hub address: the one whose certificate last answered there,
-- or else the one paired there most recently. nil when there is none.
function PairedMacs:at_host(host)
    if type(host) ~= "string" or host == "" then
        return nil
    end
    for __, entry in ipairs(self.list) do
        if entry.seen == host then
            return entry
        end
    end
    for i = #self.list, 1, -1 do
        if self.list[i].host == host then
            return self.list[i]
        end
    end
    return nil
end

-- Removes the entry with this fingerprint without saving. Returns true when
-- there was one.
function PairedMacs:_drop(fingerprint)
    for i, entry in ipairs(self.list) do
        if entry.fingerprint == fingerprint then
            table.remove(self.list, i)
            return true
        end
    end
    return false
end

-- Makes `host` the address where `fingerprint` last answered, and takes it
-- away from any other entry. Returns true when something changed.
function PairedMacs:_mark(fingerprint, host)
    local changed = false
    for __, entry in ipairs(self.list) do
        local seen = entry.seen
        if entry.fingerprint == fingerprint then
            entry.seen = host
        elseif entry.seen == host then
            entry.seen = nil
        end
        changed = changed or entry.seen ~= seen
    end
    return changed
end

-- Adds a pairing { fingerprint, token, hub, host }, replacing the entry
-- with the same certificate. The certificate just answered at host.
-- Returns the stored entry, or nil when the fingerprint is not valid.
function PairedMacs:add(p)
    local entry = make_entry(p)
    if not entry then
        return nil
    end
    self:_drop(entry.fingerprint)
    self.list[#self.list + 1] = entry
    if type(p.host) == "string" and p.host ~= "" then
        self:_mark(entry.fingerprint, p.host)
    end
    self.save(self.list)
    return entry
end

-- Forgets the Mac with this fingerprint. Returns true when there was one.
function PairedMacs:remove(fingerprint)
    if not self:_drop(fingerprint) then
        return false
    end
    self.save(self.list)
    return true
end

-- Notes that the certificate of `fingerprint` answered at `host`. Saves
-- only when that is news, so a reconnect writes nothing.
function PairedMacs:mark_seen(fingerprint, host)
    local entry = self:find(fingerprint)
    if not entry or type(host) ~= "string" or host == "" then
        return
    end
    if self:_mark(entry.fingerprint, host) then
        self.save(self.list)
    end
end

-- Notes whether the hub of `fingerprint` said in its welcome that it keeps
-- places (frames). Saves only when that is news.
function PairedMacs:set_frames(fingerprint, takes)
    local entry = self:find(fingerprint)
    if entry and entry.frames ~= takes then
        entry.frames = takes
        self.save(self.list)
    end
end

-- False when the paired Mac at `host` said in its last welcome that its hub
-- cannot keep places. True with no Mac paired there, or none heard yet.
function PairedMacs:takes_frames(host)
    local mac = self:at_host(host)
    return not (mac and mac.frames == false)
end

-- The paired Macs to pick from, as a list of { mac, host, current }: host
-- is the address to switch to. The address in use, `current_host`, comes
-- first with current true and the Mac known there, or mac nil when no
-- paired Mac is known there yet (for example a Mac's new address was just
-- typed). Each other Mac follows with the address where it last answered,
-- or else the one it was paired at. A Mac with no known address is left
-- out.
function PairedMacs:choices(current_host)
    local here = self:at_host(current_host)
    local out = {}
    if type(current_host) == "string" and current_host ~= "" then
        out[1] = { mac = here, host = current_host, current = true }
    end
    for __, entry in ipairs(self.list) do
        local host = entry.seen or entry.host
        if entry ~= here and type(host) == "string" and host ~= "" then
            out[#out + 1] = { mac = entry, host = host, current = false }
        end
    end
    return out
end

return PairedMacs
