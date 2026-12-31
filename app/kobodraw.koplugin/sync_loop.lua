--[[
When the sync client (sync.lua) runs in KOReader's main loop. This is the one
place that decides it.

While a canvas is open it is connected and shares every change as it is made
(run, from Canvas:attach_sync).

Without one there is one rule: when the notes here and on the Mac may differ
and Wi-Fi is on, they are compared and what differs goes over, in the
background, and the connection is closed again (soon, SyncClient:agree). They
may differ when
  - the pen wrote on a page in the reader, or a note was saved otherwise
    (SyncClient:send_saved),
  - a canvas closed,
  - Wi-Fi came on, which after sleep is also how changes made on the Mac
    meanwhile come,
  - a book opened.
With no Wi-Fi or a Mac that does not answer it looks again after AGAIN, then
at the next of these. Nothing here turns Wi-Fi on. The connection is not kept while the
owner reads: KOReader turns Wi-Fi off by itself only when it is quiet.
]]

local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")

local SyncLoop = {}

-- Seconds from the last change to the comparison, so a line of writing goes
-- as one.
SyncLoop.WAIT = 3
-- Seconds from a comparison that failed, or had no Wi-Fi, to the next.
SyncLoop.AGAIN = { 10, 30, 90 }

local running

-- Whether the main loop runs the client on every pass, for which it wakes 20
-- times a second: only while a connection is open or being opened, and when
-- an attempt is due at once (on_due), until the next look.
local function each_pass(on)
    UIManager:removeZMQ(running)
    if on then
        UIManager:insertZMQ(running)
    end
end

-- Once a second while the client runs: looks for Wi-Fi and makes the attempts
-- to connect that waited for their time.
local function look()
    running:waitEvent()
    if running.enabled then
        each_pass(running:has_socket())
        UIManager:scheduleIn(running.ONLINE_CHECK_INTERVAL, look)
    else
        SyncLoop.halt()
    end
end

-- Runs the client until halt, or until it was stopped.
function SyncLoop.run(sync)
    running = sync
    sync.on_due = function() each_pass(true) end
    each_pass(true)
    UIManager:unschedule(look)
    UIManager:scheduleIn(sync.ONLINE_CHECK_INTERVAL, look)
end

function SyncLoop.halt()
    if running then
        each_pass(false)
        UIManager:unschedule(look)
        running.on_due = nil
    end
end

-- The plugin's shared state (main.lua): settings, sync, pair_run.
local shared
-- Comparisons that failed since the last change.
local failed = 0
local try

local function again()
    failed = failed + 1
    if SyncLoop.AGAIN[failed] then
        UIManager:scheduleIn(SyncLoop.AGAIN[failed], try)
    end
end

local function agree(sync)
    sync:agree(function(result)
        SyncLoop.halt()
        if not result.ok or result.left then
            again()
        end
    end)
    SyncLoop.run(sync)
end

function try()
    local sync, settings = shared.sync, shared.settings
    -- An open note agrees by itself, and goes on when it closes (leave).
    if sync.enabled then
        return
    end
    -- KOReader does not always say when Wi-Fi that was gone is back.
    if not NetworkMgr:isConnected() then
        return again()
    end
    if shared.pair_run or sync.busy() then
        return SyncLoop.soon()
    end
    sync:set_address(settings:get("hub_host"), settings:get("hub_port"))
    if not sync:blocked_reason() and sync:resolve_host() then
        agree(sync)
    end
end

-- The notes here and on the Mac may differ: compares them in WAIT seconds.
function SyncLoop.soon()
    failed = 0
    UIManager:unschedule(try)
    UIManager:scheduleIn(SyncLoop.WAIT, try)
end

-- The canvas closed: compares on the connection it had, so the strokes sent on
-- it last are known to have come, or soon when it had none.
function SyncLoop.leave(sync)
    if sync:is_ready() then
        failed = 0
        agree(sync)
    else
        SyncLoop.halt()
        sync:stop()
        sync.on_unsent()
    end
end

function SyncLoop.attach(s)
    shared = s
end

return SyncLoop
