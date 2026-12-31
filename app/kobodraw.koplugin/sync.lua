--[[
TLS client that streams note changes to the hub as newline delimited JSON.

It is driven by waitEvent, which UIManager calls on every pass of its main
loop while there is a connection, and once a second while there is none
(sync_loop.lua). waitEvent never blocks: the
socket uses timeout 0, the TCP connect and the TLS handshake are polled, and
partial writes keep their offset. Other code only appends messages to a Lua
queue, so the stylus callback never touches the socket.

The tablet and the hub first agree on every note, then share the changes.

Agree (_compare), at every welcome: the hub lists each note with its
updated time and the fingerprint of its elements (Note:sum), and
Protocol.notes_to_resend says which are not the same on both sides. Those
go whole; the hub merges each and answers with its merged copy when that
is not what the tablet sent, and the tablet folds it in
(Note:apply_remote).

Share: from then on only lines with the changes go, each with all the hub
needs to end with the same note: begin, pts and end for a stroke, add,
update and delete (Ink.change_messages), rename, and touch for the note's
updated time. No whole note goes on a timer. One goes only when the hub is
not known to hold the note as it is (`agreed`): a new one, or one changed
in a way no line tells (send_saved). Should a line ever be lost, the next
welcome finds the difference.

There is one way to agree, whoever asks. An open note does it in the main
loop and stays connected to share. Without one the client agrees and closes
the connection, a round: agree(), in the main loop too, whenever something
may differ (sync_loop.lua), and sync(), the same passes run to their end
while the screen waits, for Sync notes now, Send to Mac, the sending before
sleep and the one for other plugins.

The hub's certificate must belong to one of the paired Macs, and the first
line carries the token that Mac gave at pairing. When that fails (an
unknown certificate, or the hub denied the token) the client stops
connecting and reports the state blocked with a reason, until the hub
address or the paired Macs change, or the user asks for one more try.

With every attempt at the saved address (after a note opens, Wi-Fi comes
up or a connection failed) the client also asks the network which hubs
are there (discovery.lua), in case the Mac's address changed. A hub that answers with the certificate of
the Mac in use from another address is only a hint, since anyone can send
such an answer: the next attempt goes there, pinned to that Mac's
certificate alone, and only when the TLS handshake there succeeds does the
new address replace the saved one. A hint that fails in any way is
dropped like any failed attempt: the saved address stays and nothing
blocks.

Dependencies are passed in (LuaSocket, LuaSec, clock, Wi-Fi check, store),
so the client also runs under plain luajit for protocol tests.
]]

local Book = require("kobodraw.book")
local Discovery = require("kobodraw.discovery")
local FileSync = require("kobodraw.file_sync")
local Ink = require("kobodraw.ink")
local PairedMacs = require("kobodraw.paired_macs")
local Protocol = require("kobodraw.protocol")
local Tls = require("kobodraw.tls")
local codec = require("kobodraw.jsoncodec")

local SyncClient = {}
SyncClient.__index = SyncClient

-- The view line of a note: where it is scrolled to and its zoom.
local function view_message(note)
    local sx, sy, zoom = note.view:scroll()
    return { t = "view", note = note.id, scrollX = sx, scrollY = sy, zoom = zoom }
end

SyncClient.MAX_OUT = 16 * 1024 * 1024
-- The next whole note is only added while no more bytes than this wait for
-- the socket, so many notes never pile up in memory.
SyncClient.WHOLE_ROOM = 64 * 1024
-- A round compares the notes at most this often: a note that never comes
-- out the same must not keep it going.
SyncClient.MAX_COMPARES = 3
-- Seconds a round sleeps after a pass in which nothing moved.
SyncClient.PAUSE = 0.005
SyncClient.ONLINE_CHECK_INTERVAL = 1
-- Seconds each blocking step of a background fetch may take, and the whole
-- image download.
SyncClient.FETCH_TIMEOUT = 10
SyncClient.FETCH_TOTAL = 30
-- Bytes asked for per read while downloading an image.
SyncClient.IMAGE_PIECE = 64 * 1024
-- The largest background image accepted, in bytes.
SyncClient.MAX_IMAGE = 32 * 1024 * 1024
-- Stops the user may lift for one more try: the certificate at the hub
-- address belongs to no paired Mac.
SyncClient.RETRYABLE = { cert_changed = true, unknown_mac = true }

-- opts: socket (LuaSocket module), ssl (LuaSec module, nil when missing),
-- macs (PairedMacs, shared with the menu), now() seconds, is_online()
-- boolean, store (for welcome resends), live_note(id) returning the open
-- note or nil, busy() true while the pen is down, on_status(status)
-- optional, log optional.
-- on_due() is set by who runs waitEvent (sync_loop.lua) and hears that the
-- next pass would connect at once. on_unsent(), optional, hears of a change
-- while not connected.
-- on_background(msg) is set by the open canvas and receives background lines.
-- on_clip(msg) is set by the open canvas and receives the hub's answers to
-- clip requests (clip_saved lines).
-- on_remote(msg) is set by the open canvas and receives changes to its note
-- that were made on the computer: add, update and delete lines, and a note
-- line holding the hub's merged copy. Changes to notes that are not open
-- go to their files (Store:apply_remote). Notes deleted on the computer go
-- to Recently deleted (store.deleted, deleted_notes.lua), but never one
-- live_note gives.
-- finder (a Discovery.Finder) optional: asks the network for hubs.
-- on_address(host) optional: a hub address found on the network worked;
-- the caller saves it. Called only while the pen is away.
function SyncClient.new(opts)
    local self = setmetatable({
        net = { socket = opts.socket, ssl = opts.ssl },
        macs = opts.macs or PairedMacs.new({}),
        -- The paired Mac of the open connection.
        mac = nil,
        now = opts.now,
        is_online = opts.is_online or function() return true end,
        store = opts.store,
        live_note = opts.live_note or function() return nil end,
        busy = opts.busy or function() return false end,
        on_status = opts.on_status,
        on_due = nil,
        on_unsent = opts.on_unsent or function() end,
        on_background = nil,
        on_clip = nil,
        on_remote = nil,
        -- Lines with changes from the hub that arrived while the pen was
        -- near, kept until it is away.
        inbox = {},
        -- Changes from the hub to notes that are not open, by note id, and
        -- the ids in the order they came (_store_changes).
        stored = {},
        stored_order = {},
        -- The welcome whose notes were not compared yet: that waits until
        -- the pen is away (_compare).
        welcome = nil,
        -- By id, the notes the hub holds as the tablet does but for lines
        -- on their way: found the same by the comparison or sent whole in
        -- this connection. The value is the note's updated time last told
        -- (note_changed), or true.
        agreed = {},
        log = opts.log or function() end,
        host = nil,
        port = Protocol.DEFAULT_PORT,
        enabled = false,
        -- True while something else uses the hub (pairing): no connection.
        held = false,
        -- off, offline, connecting, waiting, ready or blocked.
        state = "off",
        -- Why the client stopped connecting while blocked: not_paired (no
        -- paired Mac at all), no_tls, cert_changed (a paired Mac is known
        -- at this address but answered with another certificate),
        -- unknown_mac (no paired Mac is known at this address) or denied.
        block = nil,
        -- True after the last attempt found nobody answering (no TCP
        -- connection, or it timed out) and no other address is left to try.
        unreachable = false,
        -- The connection being opened, then the open Link.
        connector = nil,
        link = nil,
        attempt = 0,
        next_try = 0,
        online_checked = -math.huge,
        online = false,
        reader = Protocol.LineReader.new(),
        ip = nil,
        queue = {},
        -- Encoded lines waiting for the socket.
        out = Tls.Outbox.new(),
        batcher = Protocol.StrokeBatcher.new(),
        stroke_source = nil,
        view_throttle = Protocol.Throttle.new(Protocol.VIEW_INTERVAL),
        resend = {},
        -- What sync() and agree() keep of the round under way, nil outside one:
        -- notes, by id how far each is (due, out, ack, merged, deleted,
        -- unreadable or gone); gone, the summaries of the notes deleted on
        -- the Mac; failure { kind, error }, which ends it.
        round = nil,
        active_id = nil,
        -- State and queued count last handed to on_status.
        reported_state = nil,
        reported_queued = nil,
        -- True while the hub wants pen hover positions.
        hover_wanted = false,
        -- True while the hub said in its welcome that it saves clips.
        hub_clips = false,
        -- The number of the last clip request sent.
        clip_req = 0,
        finder = opts.finder,
        on_address = opts.on_address,
        -- The search of the network in progress (a handle with cancel).
        finding = nil,
        -- An address the network suggested for the Mac in use, not tried
        -- yet: { ip, fingerprint }.
        hint = nil,
        -- The hint the connection being opened goes to, or nil for the
        -- saved address.
        via_hint = nil,
        -- Where the Mac of the last connection answered, to save once the
        -- pen is away: { fingerprint, host, moved }, moved true when it was
        -- a hint, so host is the new hub address too.
        seen_due = nil,
    }, SyncClient)
    -- Moves the bytes of pictures (file_sync.lua).
    self.files = FileSync.new(self)
    return self
end

function SyncClient:set_address(host, port)
    port = tonumber(port) or Protocol.DEFAULT_PORT
    if host == self.host and port == self.port then
        return
    end
    self.host = host
    self.ip = nil
    self.port = port
    self:_forget_find()
    -- A new address chosen while an old one waits to be saved wins.
    self.seen_due = nil
    self:_close_if_open("address changed")
    self:_unblock()
    self:_reset_backoff()
end

-- The list of paired Macs changed: drops the connection and any stop, so
-- the next connection uses the new list.
function SyncClient:pairings_changed()
    self:_forget_find()
    self:_close_if_open("paired Macs changed")
    self:_unblock()
    self:_reset_backoff()
end

-- Tries again right away. A stop caused by a certificate that belongs to
-- no paired Mac is lifted for one more try; other stops stay.
function SyncClient:retry()
    if SyncClient.RETRYABLE[self.block] then
        self:_unblock()
    end
    self:connect_now()
end

-- Turns the host name into an IP address once. Name lookups block, so this
-- only runs when the canvas opens or the network comes up, never on a
-- reconnect. Returns true when an address is known.
function SyncClient:resolve_host()
    if self.ip then
        return true
    end
    if not self.host or self.host == "" then
        return false
    end
    local ip, err = Tls.resolve(self.net.socket, self.host)
    if not ip then
        self.log("sync: cannot resolve", self.host, err)
        return false
    end
    self.ip = ip
    return true
end

-- Drops the connection and connects again right away, for example after
-- the device wakes up and the old socket may be dead.
function SyncClient:reconnect()
    self:_close_if_open("reconnect")
    self:connect_now()
end

-- The network went away: close the socket and wait for connect_now.
function SyncClient:mark_offline()
    self:_close_if_open("network down")
    self.online = false
    self.online_checked = self.now()
end

-- Starts connecting from the next waitEvent pass, to stay connected: a round
-- of agree() under way goes on as the comparison of the note that opened.
function SyncClient:start()
    if self:_agreeing() then
        self.round = nil
    end
    self.enabled = true
    self.next_try = 0
    if self.state == "off" then
        self:_set_state(self.block and "blocked" or "offline")
    end
end

function SyncClient:stop()
    self.enabled = false
    self:_store_changes()
    self:_forget_find()
    if self.seen_due and not self.busy() then
        self:_save_seen()
    end
    self.batcher:cancel()
    self.active_id, self.screen = nil, nil
    self:_close_if_open("stopped")
    self:_set_state("off")
end

-- Closes the connection and opens none until release, while something else
-- talks to the hub.
function SyncClient:hold()
    self.held = true
    self:_forget_find()
    self:_close_if_open("held")
end

-- Lets the client connect again, right away.
function SyncClient:release()
    self.held = false
    self:_reset_backoff()
end

-- True while a connection is open or being opened.
function SyncClient:has_socket()
    return self.link ~= nil or self.connector ~= nil
end

-- Drops the connection, when one is open or being opened.
function SyncClient:_close_if_open(reason)
    if self:has_socket() then
        self:_disconnect(reason)
    end
end

-- Lets the next waitEvent pass connect at once.
function SyncClient:_reset_backoff()
    self.attempt = 0
    self.next_try = 0
    if self.on_due then
        self.on_due()
    end
end

-- Retries right away, forgetting the backoff. While connected it says hello
-- again: the hub answers with a new welcome, and the notes are compared
-- anew.
function SyncClient:connect_now()
    self:_reset_backoff()
    self.online_checked = -math.huge
    if self.state == "ready" then
        self:send(Protocol.hello(self.mac.token))
    end
end

function SyncClient:is_ready()
    return self.state == "ready"
end

-- Why the client cannot connect, or nil: the reason it stopped
-- (cert_changed, unknown_mac, denied), or what it lacks to start
-- (not_paired, no_tls).
function SyncClient:blocked_reason()
    return self.block or SyncClient.missing(self.macs, self.net)
end

-- True when the hub is ready and saves clips: a hub from before clips
-- never answers a clip request.
function SyncClient:takes_clips()
    return self.state == "ready" and self.hub_clips
end

-- False when the hub at the hub address said in its last welcome that it
-- cannot keep places, so a new place would stop the note syncing.
function SyncClient:takes_frames()
    return self.macs:takes_frames(self.host)
end

-- True when the hub is ready and asked for pen hover positions.
function SyncClient:wants_hover()
    return self.state == "ready" and self.hover_wanted
end

-- Status for the toolbar: state is off, offline, connecting, waiting,
-- ready or blocked; queued counts messages not yet written to the socket;
-- reason says why while blocked; unreachable is true while offline after
-- an attempt that found nobody answering.
function SyncClient:status()
    return { state = self.state, queued = #self.queue + self.out:count(), reason = self.block,
        unreachable = self.state == "offline" and self.unreachable }
end

function SyncClient:_set_state(state)
    self.state = state
    self:_notify()
end

-- Reports the status to on_status when the state or the queued count
-- differs from the last report.
function SyncClient:_notify()
    local on_status = self.on_status
    if not on_status then
        return
    end
    local state, queued = self.state, #self.queue + self.out:count()
    if state == self.reported_state and queued == self.reported_queued then
        return
    end
    self.reported_state, self.reported_queued = state, queued
    on_status(self:status())
end

-- Queueing. Messages only queue while the hub is ready; otherwise the
-- comparison after the next welcome finds what changed.

function SyncClient:send(msg)
    if self.state ~= "ready" then
        return false
    end
    self.queue[#self.queue + 1] = msg
    return true
end

-- Queues a line encoded already, newline included, such as one holding a
-- large whole number the JSON encoder would round.
function SyncClient:send_raw(line)
    return self:send({ raw = line })
end

function SyncClient:send_all(msgs)
    for _, m in ipairs(msgs) do
        self:send(m)
    end
end

-- Asks the hub to save the elements with the given ids of the open note
-- `note` as files on the Mac. Returns the request's number, which the
-- hub's clip_saved answer carries, or nil when the hub is not ready. The
-- hub applies lines in the order they come, so the changes queued before
-- the request reach it first. The one thing that can still be missing is
-- the note itself after a reconnect, while it waits to be sent whole; it
-- then goes out now, ahead of the request.
function SyncClient:send_clip(note, ids)
    if self.state ~= "ready" then
        return nil
    end
    if not self.agreed[note.id] then
        self:_send_whole(note)
    end
    self.clip_req = self.clip_req + 1
    self:send({ t = "clip", note = note.id, req = self.clip_req, ids = codec.array(ids) })
    return self.clip_req
end

-- Starts streaming a stroke whose samples are written into `source`, a
-- PointBuffer; el as for StrokeBatcher:start. Only stores references;
-- nothing is sent here.
function SyncClient:stroke_begin(note_id, el, source)
    self.stroke_source = source
    self.batcher:start(note_id, el, self.now())
end

-- Closes the stroke, finished at `updated` (unix ms), and queues its
-- remaining points and end.
function SyncClient:stroke_end(updated)
    local source = self.stroke_source
    self.stroke_source = nil
    if not source then
        return
    end
    self:send_all(self.batcher:finish(source, updated))
end

-- Drops the stroke being streamed. When the hub already heard of it, the
-- hub is told to delete it.
function SyncClient:stroke_cancel()
    local batcher = self.batcher
    local begun = self.stroke_source ~= nil and batcher.open and batcher.begun
    self.stroke_source = nil
    batcher:cancel()
    if begun then
        self:send({ t = "delete", note = batcher.note_id, ids = { batcher.el.id }, at = batcher.el.updated + 1 })
    end
end

-- The tablet now shows this note: says so, after the note itself when the
-- hub is not known to hold it as it is. Before the comparison (_compare)
-- that is not known yet, and it looks at this note too.
function SyncClient:note_opened(note)
    self.active_id = note.id
    if self.state ~= "ready" then
        return
    end
    if not (self.welcome or self.agreed[note.id]) then
        self:_send_whole(note)
    end
    self:send({ t = "active", note = note.id })
end

-- The note `id` changed in a way no line tells the hub, on disk outside a
-- canvas (the picture of its page) or in memory: it goes to the hub whole
-- once the pen is away. Not connected, the comparison at the next welcome
-- sends it (on_unsent asks for one).
function SyncClient:send_saved(id)
    self.agreed[id] = nil
    if self.state == "ready" then
        self:_resend_once(id)
    else
        self.on_unsent()
    end
end

function SyncClient:_resend_once(id)
    for _, r in ipairs(self.resend) do
        if r == id then
            return
        end
    end
    self.resend[#self.resend + 1] = id
end

-- The lines of a change to `note` are queued: tells the hub the note's new
-- updated time, unless it knows it. A note not agreed on goes whole, with
-- its time.
function SyncClient:note_changed(note)
    local told = self.agreed[note.id]
    if told and told ~= note.updated then
        self:send({ t = "touch", note = note.id, updated = note.updated })
        self.agreed[note.id] = note.updated
    end
end

-- `note` has a new name, saved already.
function SyncClient:note_renamed(note)
    if self.agreed[note.id] then
        self:send({ t = "rename", note = note.id, name = note.name })
        self:note_changed(note)
    else
        self:send_saved(note.id)
    end
end

function SyncClient:send_view(note, final)
    if self.state ~= "ready" then
        return
    end
    local now = self.now()
    if not final and not self.view_throttle:allow(now) then
        return
    end
    if final then
        self.view_throttle:reset()
    end
    self:send(view_message(note))
end

-- Stores the tablet's screen size in pixels and tells the hub, now and
-- after every reconnect.
function SyncClient:set_screen(w, h)
    self.screen = { t = "screen", w = w, h = h }
    self:send(self.screen)
end

-- Queues a snapshot line of a note.
function SyncClient:_send_whole(note)
    self.queue[#self.queue + 1] = { t = "note", note = note:to_table() }
    self.agreed[note.id] = note.updated
    local round = self.round
    if round then
        round.hello_due = true
        if round.notes[note.id] == "due" then
            round.notes[note.id] = "out"
        end
    end
end

-- Main loop hook.

-- Called by UIManager on every loop pass. Never blocks and returns nil,
-- which tells UIManager there is no input event.
function SyncClient:waitEvent()
    if not self.enabled or self.held or not self.host or self.host == "" then
        return nil
    end
    local now = self.now()
    if self.state == "offline" then
        self:_maybe_connect(now)
    elseif self.state == "connecting" then
        self:_poll_connect(now)
    end
    if self.seen_due and not self.busy() then
        self:_save_seen()
    end
    if self.link and (self.state == "waiting" or self.state == "ready") then
        self:_read()
    end
    if #self.inbox > 0 and not self.busy() then
        self:_drain_inbox()
    end
    if #self.stored_order > 0 and not self.busy() then
        self:_store_changes()
    end
    if self.welcome and not self.busy() then
        self:_compare()
    end
    if self.state == "ready" then
        self:_produce(now)
    end
    if self.link and (self.state == "waiting" or self.state == "ready") then
        self:_encode_queue()
        self:_flush()
    end
    self.files:step(now)
    self:_notify()
    if self:_agreeing() and (self:_round_over() or self:_round_stuck(now, Tls.TIMEOUT)) then
        local round = self.round
        self.round = nil
        self:stop()
        round.on_over(self:_round_result(round))
    end
    return nil
end

-- Why no connection can be made at all, or nil: not_paired without any
-- paired Mac in macs, no_tls when net has no LuaSec.
function SyncClient.missing(macs, net)
    if macs:is_empty() then
        return "not_paired"
    end
    if not net.ssl then
        return "no_tls"
    end
    return nil
end

-- Why a certificate that belongs to no paired Mac stops connecting:
-- cert_changed when a paired Mac is known at host, unknown_mac otherwise.
function SyncClient.unknown_certificate(macs, host)
    if macs:at_host(host) then
        return "cert_changed"
    end
    return "unknown_mac"
end

function SyncClient:_maybe_connect(now)
    if now < self.next_try then
        return
    end
    if now - self.online_checked >= SyncClient.ONLINE_CHECK_INTERVAL then
        self.online_checked = now
        self.online = self.is_online()
    end
    if not self.online or not self.ip then
        return
    end
    local hint = self.hint
    local missing = SyncClient.missing(self.macs, self.net)
    if missing then
        self:_block(missing)
        return
    end
    if hint then
        self.hint = nil
        self.via_hint = hint
        self.log("sync: trying the address the network suggested:", hint.ip, self.port)
        self.connector = Tls.Connector.new{
            net = self.net,
            ip = hint.ip,
            port = self.port,
            pins = SyncClient.only_mac(self.macs, hint.fingerprint),
        }
    else
        self:_maybe_find()
        self.via_hint = nil
        self.connector = Tls.Connector.new{
            net = self.net,
            ip = self.ip,
            port = self.port,
            pins = self.macs,
        }
    end
    self.unreachable = false
    self:_set_state("connecting")
    self:_poll_connect(now)
end

-- Pins that accept only the certificate `fingerprint` of the paired Macs.
function SyncClient.only_mac(macs, fingerprint)
    return {
        find = function(__, fp)
            if Tls.normalize_fingerprint(fp) ~= fingerprint then
                return nil
            end
            return macs:find(fp)
        end,
    }
end

-- Starts asking the network for the Mac, along with an attempt at the
-- saved address, unless a search runs already. Nothing without a finder.
function SyncClient:_maybe_find()
    -- The search needs the main loop, which sync() holds. agree() waits for
    -- one search (_fail).
    if not self.finder or self.finding or self.round and not (self:_agreeing() and self.attempt == 0) then
        return
    end
    local handle
    handle = self.finder:find(self.port, function(result)
        if self.finding == handle then
            self.finding = nil
            self:_on_found(result)
        end
    end)
    self.finding = handle
end

-- Stops the search in progress and forgets any hint.
function SyncClient:_forget_find()
    local finding = self.finding
    self.finding = nil
    self.hint = nil
    if finding then
        finding.cancel()
    end
end

-- The network answered. A hub with the certificate of the Mac in use at
-- another address becomes the next attempt, at once when the client
-- waits between attempts. Connecting, stopping, holding and blocking all
-- cancel the search, so this only runs while the client still tries.
function SyncClient:_on_found(result)
    local hub, mac = Discovery.pick_reconnect(result.hubs or {}, self.macs, self.host, self.ip)
    if not hub then
        return
    end
    self.log("sync: the network says", tostring(mac.hub), "answers at", hub.ip)
    self.hint = { ip = hub.ip, fingerprint = mac.fingerprint }
    if self.state == "offline" then
        self.next_try = 0
    end
end

-- Advances the TCP connect and the TLS handshake. A certificate that
-- belongs to no paired Mac stops all connecting; any other failure backs
-- off and tries again.
function SyncClient:_poll_connect(now)
    local connector = self.connector
    local stage = connector:step(now)
    if stage == "open" then
        self.connector = nil
        self.link = connector:take()
        self:_on_connected()
        return
    end
    if stage ~= "failed" then
        return
    end
    self.connector = nil
    local hint = self.via_hint
    self.via_hint = nil
    if hint then
        -- Only a hint: whatever went wrong there, the saved address stays
        -- and nothing stops connecting.
        self.log("sync: the suggested address", hint.ip, "failed")
        self:_fail(now, connector.failure)
        return
    end
    if connector.failure.kind == "pin" then
        self:_block(SyncClient.unknown_certificate(self.macs, self.host))
        return
    end
    self:_fail(now, connector.failure)
end

function SyncClient:_on_connected()
    self.attempt = 0
    self.mac = self.link.match
    if self.round then
        self.round.mac = self.mac
    end
    local hint = self.via_hint
    self.via_hint = nil
    self:_forget_find()
    if hint then
        -- The Mac answered there with its pinned certificate: that is its
        -- address now.
        self.host, self.ip = hint.ip, hint.ip
        self.log("sync: the Mac moved to", self.host)
    end
    -- Saving writes files, so it waits until the pen is away (waitEvent).
    self.seen_due = { fingerprint = self.mac.fingerprint, host = self.host, moved = hint ~= nil }
    self.reader:reset()
    self.out = Tls.Outbox.new()
    self.queue = {}
    self.queue[1] = Protocol.hello(self.mac.token)
    self.log("sync: connected to", self.host, self.port, self.mac.hub)
    self:_set_state("waiting")
end

-- Saves where the Mac of the last connection answered, and the new hub
-- address when the network found it.
function SyncClient:_save_seen()
    local due = self.seen_due
    self.seen_due = nil
    if due.moved and self.on_address then
        self.on_address(due.host)
    end
    self.macs:mark_seen(due.fingerprint, due.host)
end

-- An attempt failed, with the Connector's failure { kind, error }. Of kind
-- connect nobody answered at the address (the TCP connect failed or timed
-- out): unreachable, but only when no address the network suggested is left
-- to try.
function SyncClient:_fail(now, failure)
    self.log("sync: connect failed:", failure.kind, failure.error)
    self:_close_socket()
    self.attempt = self.attempt + 1
    self.next_try = now + Protocol.backoff(self.attempt)
    -- A hint that came while this attempt ran is tried at once.
    if self.hint then
        self.next_try = now
    elseif not (self:_agreeing() and self.finding) then
        self:_end_round(failure.kind, failure.error)
    end
    self.unreachable = failure.kind == "connect" and not self.hint
    self:_set_state("offline")
end

function SyncClient:_close_socket()
    if self.connector then
        self.connector:close()
        self.connector = nil
    end
    if self.link then
        self.link:close()
        self.link = nil
    end
end

-- Closes the connection and forgets everything that belonged to it.
function SyncClient:_drop()
    self:_close_socket()
    -- A hint belongs to the attempts that failed before; after a drop the
    -- next attempt asks the network again.
    self.hint = nil
    self.mac = nil
    self.queue = {}
    self.out = Tls.Outbox.new()
    self.resend = {}
    self.inbox = {}
    self.agreed = {}
    self.welcome = nil
    self.hover_wanted = false
    self.hub_clips = false
    self.files:reset()
end

function SyncClient:_disconnect(reason)
    self.log("sync: disconnected:", reason)
    local round = self.round
    if round and not round.fresh and not round.failure then
        -- The connection was open before the round and may have been dead
        -- for long (the Mac slept): the round opens a new one, once.
        round.fresh, round.asked = true, true
        self:_drop()
        self:_reset_backoff()
        self:_set_state("offline")
        self:_maybe_connect(self.now())
        return
    end
    self:_end_round("lost", reason)
    self:_drop()
    self.attempt = self.attempt + 1
    self.next_try = self.now() + Protocol.backoff(self.attempt)
    self:_set_state(self.enabled and "offline" or "off")
end

-- Closes the connection and stops connecting until the address or the
-- paired Macs change, or retry is asked for. Retrying on its own would
-- only fail again, and the hub refuses an address for a minute after 5
-- failures.
function SyncClient:_block(reason)
    self.log("sync: stopped connecting:", reason)
    self:_end_round(reason)
    self:_drop()
    self:_forget_find()
    self.block = reason
    self:_set_state(self.enabled and "blocked" or "off")
end

function SyncClient:_unblock()
    if not self.block then
        return
    end
    self.block = nil
    if self.state == "blocked" then
        self:_set_state("offline")
    end
end

-- Reads and handles the lines the hub sent, until the connection changes.
function SyncClient:_read()
    local link = self.link
    local kind, err = Tls.read_lines(link, self.reader, 16, 65536, function(line)
        self:_handle_line(line)
        return self.link ~= link
    end)
    if kind == "bad_line" then
        self:_disconnect(err)
        return
    end
    if kind then
        self:_disconnect("receive: " .. tostring(err))
    end
end

-- Kinds of lines that change a note.
local NOTE_CHANGES = { note = true, add = true, update = true, delete = true }

-- Kinds of lines that wait while the pen is near: note changes, since
-- decoding and applying them can take a while, what may say that a note
-- was deleted (deleted_entries), and background pictures, since their
-- download holds the screen.
local HELD_WHILE_BUSY = { note = true, add = true, update = true, delete = true, deleted = true, ack = true,
    background = true }

-- The notes a line of the hub says were deleted on the Mac, as
-- DeletedNotes:take wants them, or nil: those of a deleted line, or the one
-- of an ack the hub found nothing new in, which stays deleted there.
local function deleted_entries(msg)
    if msg.t == "deleted" then
        return msg.notes
    end
    if msg.t == "ack" and msg.deleted then
        return { { id = msg.note, updated = msg.updated, at = msg.deleted } }
    end
    return nil
end

-- The kind of a line the hub wrote, read from its start without decoding.
local function line_kind(line)
    return line:match('^{"t":"([%a_]+)"')
end

function SyncClient:_drain_inbox()
    local lines = self.inbox
    self.inbox = {}
    for _, line in ipairs(lines) do
        self:_apply_line(line)
    end
end

-- Writes the changes kept for notes that are not open into their files,
-- one load and save per note (Store:apply_remote). A note that opened
-- meanwhile gets them as an open note does.
function SyncClient:_store_changes()
    local order = self.stored_order
    if #order == 0 then
        return
    end
    local stored = self.stored
    self.stored, self.stored_order = {}, {}
    for _, id in ipairs(order) do
        if self.on_remote and self.live_note(id) then
            for _, msg in ipairs(stored[id]) do
                self.on_remote(msg)
            end
        else
            self.store:apply_remote(id, stored[id])
        end
    end
end

function SyncClient:_handle_line(line)
    if HELD_WHILE_BUSY[line_kind(line)] and (#self.inbox > 0 or self.busy()) then
        self.inbox[#self.inbox + 1] = line
        return
    end
    self:_apply_line(line)
end

-- Hands a change made on the computer to the open note (live_note: in a
-- book canvas any note held), or keeps it for the note's file.
function SyncClient:_on_note_change(msg)
    local id = msg.note
    if msg.t == "note" then
        id = type(msg.note) == "table" and type(msg.note.kobodraw) == "table" and msg.note.kobodraw.id
    end
    if not Ink.valid_file_id(id) then
        return
    end
    if self.live_note(id) then
        if self.on_remote then
            self.on_remote(msg)
        end
    elseif self.store then
        -- Kept for one write per note once the lines at hand are read
        -- (_store_changes).
        local list = self.stored[id]
        if not list then
            list = {}
            self.stored[id] = list
            self.stored_order[#self.stored_order + 1] = id
        end
        list[#list + 1] = msg
    end
    -- Fetch the bytes of pictures the change brought that the tablet lacks.
    if msg.t == "note" then
        self:_note_answered(id, "merged")
        self.files:want(id, FileSync.document_files(msg.note))
    elseif type(msg.el) == "table" and msg.el.type == "image" then
        self.files:want(id, { msg.el.fileId })
    end
end

function SyncClient:_apply_line(line)
    local msg = codec.decode(line)
    if type(msg) ~= "table" then
        return
    end
    if msg.t == "ack" then
        self:_note_answered(msg.note, msg.deleted and "deleted" or "ack")
    end
    if msg.t == "welcome" then
        self:_on_welcome(msg)
    elseif msg.t == "denied" then
        self:_on_denied(self.mac, msg.reason)
    elseif msg.t == "hover_on" then
        self.hover_wanted = msg.on == true
    elseif msg.t == "background" then
        if self.on_background then
            self.on_background(msg)
        end
    elseif msg.t == "clip_saved" then
        if self.on_clip then
            self.on_clip(msg)
        end
    elseif NOTE_CHANGES[msg.t] then
        self:_on_note_change(msg)
    elseif msg.t == "need_file" or msg.t == "file" then
        self.files:on_line(msg)
    elseif deleted_entries(msg) and self.store and self.store.deleted then
        -- A change made on the Mac before goes along.
        self:_store_changes()
        self:_count_gone(self.store.deleted:take(deleted_entries(msg), self.mac.fingerprint, self.live_note))
    end
end

-- Compares the notes with those of the welcome: takes the notes deleted on
-- the Mac away (DeletedNotes:on_welcome), then lists those to send whole.
-- Runs once the pen is away and after the changes the hub sent before the
-- welcome, which it counted. While the index lacks notes it reads one of
-- them in each pass (Store:read_next), so the pen never waits for more. A
-- note in memory is compared as it is there.
function SyncClient:_compare()
    local msg, store = self.welcome, self.store
    if store and store:read_next() then
        return
    end
    self.welcome = nil
    self:_store_changes()
    if store and store.deleted then
        self:_count_gone(store.deleted:on_welcome(msg, self.mac.fingerprint, self.live_note))
    end
    local locals = store and store:list() or {}
    local active = self.active_id and self.live_note(self.active_id)
    -- A new note may not be on disk yet.
    local listed = not active
    for _, s in ipairs(locals) do
        listed = listed or s.id == active.id
    end
    if not listed then
        locals[#locals + 1] = { id = active.id }
    end
    for i, s in ipairs(locals) do
        local live = self.live_note(s.id)
        if live then
            s = live:summary()
            -- One the hub answered in this round is agreed on, also with
            -- a hub that gives no sums.
            s.live, locals[i] = not self:_was_answered(s.id), s
        end
        self.files:want(s.id, s.files)
    end
    self.resend, self.agreed = Protocol.notes_to_resend(locals, msg.known, self.active_id)
    if self.round then
        self:_round_compared(self.round)
    end
end

-- The hub no longer knows the token of `mac`: forgets that pairing and
-- stops connecting.
function SyncClient:_on_denied(mac, reason)
    self.log("sync: the hub denied the token:", tostring(reason))
    if mac then
        self.macs:remove(mac.fingerprint)
    end
    self:_block("denied")
end

function SyncClient:_on_welcome(msg)
    self.welcome = msg
    self.agreed = {}
    self.hover_wanted = msg.hover == true
    self.hub_clips = msg.clips == true
    self.macs:set_frames(self.mac.fingerprint, msg.frames == true)
    local round = self.round
    if round then
        round.asked, round.sums, round.answers = false, msg.sums == true, round.answers + 1
    end
    self:_set_state("ready")
    self.files:on_welcome(msg.need, msg.files)
    if self.screen then
        self:send(self.screen)
    end
    if self.active_id then
        self:send({ t = "active", note = self.active_id })
        local live = self.live_note(self.active_id)
        if live then
            self:send(view_message(live))
        end
    end
end

-- Encodes queued messages into one outgoing chunk. A message that cannot be
-- encoded (for example one holding NaN) is dropped and logged.
function SyncClient:_encode_queue()
    if #self.queue == 0 then
        return
    end
    local parts = {}
    for _, msg in ipairs(self.queue) do
        local ok, line = true, msg.raw
        if not line then
            ok, line = pcall(Protocol.encode_line, msg)
        end
        if ok then
            parts[#parts + 1] = line
        else
            self.log("sync: dropped a message that cannot be encoded:", tostring(msg.t), line)
        end
    end
    self.queue = {}
    self.out:push(table.concat(parts))
    if self.out.bytes > SyncClient.MAX_OUT then
        self:_disconnect("send buffer full")
    end
end

-- Adds due stroke batches and, while the pen is away and the socket keeps
-- up, the next note to send whole.
function SyncClient:_produce(now)
    local source = self.stroke_source
    if source then
        local msg = self.batcher:poll(now, source)
        if msg then
            self.queue[#self.queue + 1] = msg
        end
    end
    if self.out.bytes <= SyncClient.WHOLE_ROOM and not self.busy() then
        self:_send_next_whole()
    end
end

-- Sends the next note of the resend list whole: from memory when it is
-- there, else as it loads from its file, never the bytes of the file: one
-- that does not load stays here, and the hub refuses a note with an element
-- twice, which loading mends. One that went meanwhile (note_opened,
-- send_clip) is skipped.
function SyncClient:_send_next_whole()
    local id = table.remove(self.resend, 1)
    if not id or self.agreed[id] then
        return
    end
    local note, kind, __ = self.live_note(id), nil, nil
    if not note then
        note, __, kind = self.store:load(id)
    end
    if note then
        self:_send_whole(note)
    elseif self.round then
        self.round.notes[id] = kind == "missing" and "gone" or "unreadable"
    end
end

-- Writes as much of the pending chunks as the socket takes without waiting.
function SyncClient:_flush()
    if not self.link then
        return
    end
    local err = self.out:flush(self.link)
    if err then
        self:_disconnect("send: " .. tostring(err))
    end
end

-- A round: agreeing on every note, in the main loop (agree) or while the
-- screen waits (sync).

-- True while the round under way is one of agree().
function SyncClient:_agreeing()
    return self.round ~= nil and self.round.on_over ~= nil
end

-- Ends the round, if one runs, with its first failure.
function SyncClient:_end_round(kind, err)
    local round = self.round
    if round and not round.failure then
        round.failure = { kind = kind, error = err }
    end
end

-- The hub answered for a note of the round that went whole: how is ack,
-- merged or deleted (it stays deleted there).
function SyncClient:_note_answered(id, how)
    local round = self.round
    if round and round.notes[id] == "out" then
        round.notes[id], round.answers = how, round.answers + 1
    end
end

function SyncClient:_was_answered(id)
    local how = self.round and self.round.notes[id]
    return how == "ack" or how == "merged"
end

-- Notes (their summaries) went to Recently deleted.
function SyncClient:_count_gone(summaries)
    for _, s in ipairs(self.round and summaries or {}) do
        self.round.gone[#self.round.gone + 1] = s
    end
end

-- The notes were compared: adds those asked for by id, and says how many go
-- the first time. What the last comparison still finds is left to the next
-- sync (left).
function SyncClient:_round_compared(round)
    round.compares = round.compares + 1
    for _, id in ipairs(round.ids) do
        self.agreed[id] = nil
        self:_resend_once(id)
    end
    round.ids = {}
    -- One an earlier welcome listed may be the same by now.
    for id, how in pairs(round.notes) do
        if how == "due" then
            round.notes[id] = nil
        end
    end
    for _, id in ipairs(self.resend) do
        round.notes[id] = round.notes[id] or "due"
    end
    if round.compares == 1 and round.on_count then
        round.on_count(#self.resend, self.mac)
    elseif round.compares >= SyncClient.MAX_COMPARES then
        round.left = self.resend[1] ~= nil
        self.resend = {}
    end
end

-- True when the round failed or both sides agree: the last welcome was
-- compared, nothing is left to send or to write, and the pictures are done.
-- The hub handles the lines of a connection in order, so after whole notes
-- the round says hello once more: that welcome comes after the answers to
-- all of them, and says which pictures the hub lacks now. Only then the
-- pictures go (FileSync:step).
function SyncClient:_round_over()
    local round = self.round
    if round.failure then
        return true
    end
    if round.asked or self.welcome or self.resend[1] or self.queue[1] or self.out.bytes > 0 or self.inbox[1]
            or self.stored_order[1] then
        return false
    end
    if round.hello_due then
        round.hello_due, round.asked = false, true
        self:connect_now()
        return false
    end
    round.agreed = true
    return self.files:pending() == 0
end

-- Runs the passes of the round. open_timeout bounds the time without any
-- progress before the first welcome, FETCH_TOTAL that after it.
function SyncClient:_run_round(open_timeout)
    local round = self.round
    self:retry()
    if self.block then
        return self:_end_round(self.block)
    end
    if not self:resolve_host() then
        return self:_end_round("connect", "host not found")
    end
    round.mac = self.mac
    while not self:_round_over() do
        if self.now() >= round.stop then
            return self:_end_round("time")
        end
        self:waitEvent()
        if self.state == "offline" and not self.hint then
            -- No attempt was made: the network is down.
            self:_end_round("connect", "no network")
        end
        if not self:_round_stuck(self.now(), open_timeout) then
            self.net.socket.sleep(SyncClient.PAUSE)
        end
    end
end

-- Ends the round when it did not get on for too long, and says so.
function SyncClient:_round_stuck(now, open_timeout)
    local round, connector = self.round, self.connector
    -- What changes when the round gets on. Other lines of the hub, such as
    -- changes being made on the Mac, do not count: they may never end.
    round.longest = math.max(round.longest, self.reader.size)
    local seen = table.concat({ self.state, connector and connector.stage or "", self.out.bytes, round.answers,
        round.longest, self.files:pending() }, " ")
    -- The screen waits for a pen that is near, the main loop goes on under it.
    if seen ~= round.seen or self.welcome and not self.busy() or round.on_over and self.busy() then
        round.seen, round.since = seen, now
        return false
    elseif now - round.since < (round.sums == nil and open_timeout or SyncClient.FETCH_TOTAL) then
        return false
    end
    local kind, err = connector and connector.stage == "connect" and "connect" or "lost", "no answer in time"
    self:_end_round(kind, err)
    if connector then
        self:_fail(now, { kind = kind, error = err })
    else
        self:_disconnect(err)
    end
    return true
end

-- What sync returns, from its round.
function SyncClient:_round_result(round, ids)
    local n = { due = 0, out = 0, ack = 0, merged = 0, deleted = 0, unreadable = 0, gone = 0 }
    for _, how in pairs(round.notes) do
        n[how] = n[how] + 1
    end
    local left = n.due + n.out
    local failure = round.failure
    if not failure and left > 0 then
        failure = { kind = "lost", error = "the hub did not take " .. left .. (left == 1 and " note" or " notes") }
    end
    local ids_sent = ids ~= nil
    for _, id in ipairs(ids or {}) do
        ids_sent = ids_sent and self:_was_answered(id)
    end
    return { ok = not failure, kind = failure and failure.kind, error = failure and failure.error, mac = round.mac,
        total = left + n.ack + n.merged, sent = n.ack + n.merged, merged = n.merged, unreadable = n.unreadable,
        deleted = #Book.entries(round.gone, {}), pictures = round.pictures, ids_sent = ids_sent, sums = round.sums,
        left = round.left }
end

-- A new round. asked: a hello has no welcome yet. hello_due: a whole note
-- went since the last hello. agreed: only pictures are left. answers counts
-- welcomes and answered notes, longest is the most of an unfinished line that
-- came. fresh: the connection is not one that was ready before the round
-- (_disconnect). seen, since: how far it was, and since when (_round_stuck).
function SyncClient:_new_round(opts)
    return { notes = {}, gone = {}, ids = {}, pictures = 0, compares = 0, answers = 0, longest = 0,
        on_count = opts.on_count, on_over = opts.on_over, stop = self.now() + (opts.limit or math.huge),
        asked = true, hello_due = false, agreed = false, fresh = self.state ~= "ready" }
end

-- Agrees with the hub on every note in the main loop: the passes of waitEvent,
-- which the caller has it run, go on until that is done or failed. Then the
-- connection is closed and on_over(result) called, with what sync returns.
-- One attempt, and one more at an address the network suggests. A connection
-- that is open is used, so what was sent on it last is known to have come.
-- Not when an open note uses the client.
function SyncClient:agree(on_over)
    self.batcher:cancel()
    self.active_id, self.screen = nil, nil
    self:start()
    self.round = self:_new_round({ on_over = on_over })
    if self.welcome then
        -- Not compared yet, for the pen.
        self.round.asked = false
    else
        self:connect_now()
    end
end

-- Agrees with the hub on every note and returns once that is done or
-- failed: the passes of waitEvent, run here while the screen waits. With a
-- note open it uses the client's connection, which stays; otherwise it opens
-- one and closes it at the end. One attempt, no retries. While the pen is
-- near the notes wait for it, as ever.
-- opts, all optional: open_timeout, the seconds without any progress before
-- the first welcome (connecting, the TLS handshake and the answer to hello
-- each); limit, the seconds for the whole round; ids, the notes that go
-- whole though they are the same; on_count(total, mac), called once the
-- notes are compared, with how many go.
-- Returns { ok = true, mac, total, sent, merged, unreadable, deleted,
-- pictures, ids_sent, sums, left }, or the same with ok = false, kind and
-- error.
-- mac is the paired Mac that answered. sent counts the notes the hub
-- answered, merged those that came back with changes made on the Mac, total
-- also those that did not go. unreadable counts notes whose files broke
-- after they were listed, and deleted the ones deleted on the Mac, as the
-- notes list does (a book as one); total has neither. pictures counts the
-- pictures that went. ids_sent: every note of ids was answered. sums: the
-- hub compares fingerprints; one that does not cannot say that it holds
-- changes made on the Mac. left: notes went on changing meanwhile. kind is not_paired, no_tls, connect (nobody
-- answered), tls, cert_changed, unknown_mac, denied, lost (the connection
-- broke, a picture did not go, or the hub does not answer) or time (limit).
function SyncClient:sync(opts)
    opts = opts or {}
    local round = self:_new_round(opts)
    -- One of agree() ends here: this one does its work.
    local was_on = self.enabled and not self:_agreeing()
    self.round = round
    -- What waited to go whole (send_saved) goes after the comparison, with
    -- the notes asked for.
    local ids = self.resend
    for _, id in ipairs(opts.ids or {}) do
        ids[#ids + 1] = id
    end
    round.ids, self.resend = ids, {}
    if not was_on then
        -- The Mac may have another address by now.
        self.ip = nil
        self:start()
    end
    local ok, result = pcall(function()
        self:_run_round(opts.open_timeout or Tls.TIMEOUT)
        return self:_round_result(round, opts.ids)
    end)
    self.round = nil
    if not was_on then
        self:stop()
    end
    if not ok then
        error(result, 0)
    end
    return result
end

-- Short blocking connections.

-- Reads one line with the blocking socket. Returns the decoded message, or
-- nil and a failure { kind, error }: lost when nothing came, bad_reply when
-- the line is not a JSON object.
local function read_message(link)
    local line, err = link:receive("*l")
    if not line then
        return nil, { kind = "lost", error = tostring(err) }
    end
    local msg = codec.decode(line)
    if type(msg) ~= "table" then
        return nil, { kind = "bad_reply", error = line:sub(1, 200) }
    end
    return msg
end

-- Reads exactly size bytes in pieces, so the socket timeout bounds each
-- piece and the clock { now, deadline } bounds the whole read. Bytes that
-- came with the header line are still in the socket's buffer and come
-- first.
local function read_exact(link, size, clock)
    local parts, got = {}, 0
    while got < size do
        if clock.now() > clock.deadline then
            return nil, string.format("got %d of %d bytes in time", got, size)
        end
        local data, err, partial = link:receive(math.min(size - got, SyncClient.IMAGE_PIECE))
        local piece = data or partial
        if piece and piece ~= "" then
            parts[#parts + 1] = piece
            got = got + #piece
        end
        if not data then
            return nil, string.format("got %d of %d bytes: %s", got, size, tostring(err))
        end
    end
    return table.concat(parts)
end

-- Sends the request line on a pinned connection and reads the image the
-- hub answers with: one header line, then exactly size raw bytes. clock is
-- { now, deadline } for the whole download. Returns { data, type, rev, w,
-- h }, or nil and a failure { kind, error } where kind is missing (the hub
-- holds no image), denied, lost (the connection broke or timed out) or
-- bad_reply.
function SyncClient.read_image(link, request_line, clock)
    local ok, serr = link:send(request_line)
    if not ok then
        return nil, { kind = "lost", error = tostring(serr) }
    end
    local head, hfailure = read_message(link)
    if not head then
        return nil, hfailure
    end
    if head.t == "denied" then
        return nil, { kind = "denied", error = tostring(head.reason) }
    end
    if head.t ~= "image" then
        return nil, { kind = "bad_reply", error = "unexpected " .. tostring(head.t) }
    end
    if head.error ~= nil then
        return nil, { kind = "missing", error = tostring(head.error) }
    end
    local size = tonumber(head.size)
    if not size or size <= 0 or size > SyncClient.MAX_IMAGE or size % 1 ~= 0 then
        return nil, { kind = "bad_reply", error = "bad size " .. tostring(head.size) }
    end
    local data, rerr = read_exact(link, size, clock)
    if not data then
        return nil, { kind = "lost", error = rerr }
    end
    return { data = data, type = head.type, rev = tonumber(head.rev), w = tonumber(head.w), h = tonumber(head.h) }
end

-- Fetches the background image of a note on a short connection of its own,
-- which blocks while it runs. rev may be a large whole number such as Unix
-- milliseconds. Returns { data, type, rev, w, h }, or nil and a failure
-- { kind, error }. kind is not_paired, no_tls, connect, tls, cert_changed,
-- unknown_mac, denied, missing, lost or bad_reply. An unknown certificate
-- or a denied token also stops the stroke connection.
function SyncClient:fetch_background(note_id, rev, timeout)
    local missing = SyncClient.missing(self.macs, self.net)
    if missing then
        return nil, { kind = missing }
    end
    if not self.ip then
        return nil, { kind = "connect", error = "no address" }
    end
    local link, failure = Tls.open(self.net, self.ip, self.port, self.macs,
        timeout or SyncClient.FETCH_TIMEOUT)
    if not link then
        if failure.kind ~= "pin" then
            return nil, failure
        end
        local reason = SyncClient.unknown_certificate(self.macs, self.host)
        self:_block(reason)
        return nil, { kind = reason, error = failure.error }
    end
    local mac = link.match
    self.macs:mark_seen(mac.fingerprint, self.host)
    local request = Protocol.get_background_line(note_id, rev, mac.token)
    if not request then
        link:close()
        return nil, { kind = "bad_reply", error = "background rev is not a whole number: " .. tostring(rev) }
    end
    local clock = { now = self.now, deadline = self.now() + SyncClient.FETCH_TOTAL }
    local image, ifailure = SyncClient.read_image(link, request, clock)
    link:close()
    if not image and ifailure.kind == "denied" then
        self:_on_denied(mac, ifailure.error)
    end
    return image, ifailure
end

-- Opens a blocking connection to a paired Mac, says hello with its token
-- and reads the welcome. opts: net { socket, ssl }, host, port, macs
-- (PairedMacs), timeout. Returns the open Link, the paired Mac that
-- answered and the welcome, or nil and a failed result { ok = false, kind,
-- error, mac } as test_connection describes. A denied token is removed
-- from macs. Nothing is sent before the certificate is checked.
local function open_session(opts)
    local macs = opts.macs
    local missing = SyncClient.missing(macs, opts.net)
    if missing then
        return nil, { ok = false, kind = missing }
    end
    local port = tonumber(opts.port) or Protocol.DEFAULT_PORT
    local link, failure = Tls.open(opts.net, opts.host, port, macs, opts.timeout or 3)
    if not link then
        local kind = failure.kind
        if kind == "pin" then
            kind = SyncClient.unknown_certificate(macs, opts.host)
        end
        return nil, { ok = false, kind = kind, error = failure.error }
    end
    local mac = link.match
    macs:mark_seen(mac.fingerprint, opts.host)
    local ok, serr = link:send(Protocol.encode_line(Protocol.hello(mac.token)))
    if not ok then
        link:close()
        return nil, { ok = false, kind = "lost", error = tostring(serr), mac = mac }
    end
    local msg, mfailure = read_message(link)
    if not msg then
        link:close()
        return nil, { ok = false, kind = mfailure.kind, error = mfailure.error, mac = mac }
    end
    if msg.t == "denied" then
        link:close()
        macs:remove(mac.fingerprint)
        return nil, { ok = false, kind = "denied", error = tostring(msg.reason), mac = mac }
    end
    if msg.t ~= "welcome" then
        link:close()
        return nil, { ok = false, kind = "bad_reply", error = "unexpected " .. tostring(msg.t), mac = mac }
    end
    macs:set_frames(mac.fingerprint, msg.frames == true)
    return link, mac, msg
end

-- Blocking check used by the settings menu: opens a connection to a paired
-- Mac, sends hello with its token and waits for welcome. opts: net {
-- socket, ssl }, host, port, macs (PairedMacs), timeout. Returns { ok =
-- true, notes, proto, mac } or { ok = false, kind, error, mac } where kind
-- is not_paired, no_tls, connect, tls, cert_changed, unknown_mac, denied,
-- lost or bad_reply. mac is the paired Mac that answered. A denied token
-- is removed from macs.
function SyncClient.test_connection(opts)
    local link, mac, welcome = open_session(opts)
    if not link then
        return mac
    end
    link:close()
    return { ok = true, notes = type(welcome.known) == "table" and #welcome.known or 0, proto = welcome.proto, mac = mac }
end

-- Largest report text the hub takes, in bytes.
SyncClient.MAX_REPORT = 1024 * 1024

-- Sends a plain text report (such as the speed test's) to a paired Mac on
-- a short blocking connection of its own; the hub saves it as a file.
-- opts: net, host, port, macs, timeout as for test_connection; now()
-- seconds; kind ("speed"); text. Returns { ok = true, mac, path, file } or
-- { ok = false, kind, error, mac } with the kinds of test_connection, plus
-- "too_large" and "unsupported" (a hub without reports).
function SyncClient.send_report(opts)
    local text = opts.text or ""
    if #text > SyncClient.MAX_REPORT then
        return { ok = false, kind = "too_large", error = #text .. " bytes" }
    end
    local link, mac, welcome = open_session(opts)
    if not link then
        return mac
    end
    if welcome.reports ~= true then
        link:close()
        return { ok = false, kind = "unsupported", error = "this hub does not take reports", mac = mac }
    end
    link:settimeout(SyncClient.FETCH_TIMEOUT)
    local ok, serr = link:send(Protocol.encode_line({ t = "report", kind = opts.kind or "speed", text = text }))
    if not ok then
        link:close()
        return { ok = false, kind = "lost", error = tostring(serr), mac = mac }
    end
    local deadline = opts.now() + SyncClient.FETCH_TOTAL
    while opts.now() <= deadline do
        local msg, failure = read_message(link)
        if not msg then
            link:close()
            return { ok = false, kind = failure.kind, error = failure.error, mac = mac }
        end
        if msg.t == "denied" then
            link:close()
            opts.macs:remove(mac.fingerprint)
            return { ok = false, kind = "denied", error = tostring(msg.reason), mac = mac }
        end
        if msg.t == "report_saved" then
            link:close()
            if msg.error then
                return { ok = false, kind = "bad_reply", error = tostring(msg.error), mac = mac }
            end
            return { ok = true, mac = mac, path = msg.path, file = msg.file }
        end
    end
    link:close()
    return { ok = false, kind = "lost", error = "no answer in time", mac = mac }
end

return SyncClient
