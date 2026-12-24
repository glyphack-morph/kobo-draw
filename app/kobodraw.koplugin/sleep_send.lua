--[[
Runs the setting "Send notes before sleep" (KoboDraw:send_before_sleep in
main.lua) when the device goes to sleep. Installed once when the plugin
loads, for the reader and the file manager together.

KOReader sleeps through UIManager.event_handlers.Suspend, which shows the
sleep screen, turns Wi-Fi off and then sends the Suspend event, so by that
event it is too late to send. This module puts its own handler in front of
it, sends, and then calls the one it replaced. Other plugins may do the
same before or after this one, so the replaced handler is never put back:
that would cut out one added later.

The device always sleeps: the replaced handler is called once for every
sleep, after a fault too.

The screen waits while the notes go, and a press of the power button
meanwhile is only read afterwards: by a device that sleeps already, which
it would wake up. So after a wait the owner can notice, KOReader's loop
gets one short turn first, and a press read there means "sleep", which
happens next anyway. With the cover closed there is no turn: KOReader
ignores the button then, and must read an opened cover after the sleep
began, to wake up.
]]

local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")

local SleepSend = {}

-- Seconds: a wait shorter than this needs no turn of the loop, how long
-- that turn is, and how long a button still held down after it is waited
-- for (its release would wake the device).
SleepSend.NOTICED = 0.3
SleepSend.TURN = 0.3
SleepSend.RELEASE = 10

-- The handler replaced, and what sends for the newest plugin instance.
local replaced, send
-- The message on the screen, whether a sleep waits for the loop's turn,
-- and whether it waits for the button to be let go.
local message, waiting, held

local function say(text)
    message = InfoMessage:new{ text = text, modal = true, dismissable = false }
    UIManager:show(message)
    UIManager:forceRePaint()
end

local function sleep()
    local shown = message
    message, waiting, held = nil, false, false
    if shown then
        -- Not painted again here: the sleep screen comes next.
        pcall(UIManager.close, UIManager, shown)
    end
    replaced()
end

local function after_turn()
    -- KOReader turns the device off when the button is held for 2 seconds:
    -- pressed during the wait, it means sleep and not that.
    if UIManager.poweroff_action and UIManager:unschedule(UIManager.poweroff_action) then
        held = true
        UIManager:scheduleIn(SleepSend.RELEASE, sleep)
    else
        sleep()
    end
end

local function on_suspend()
    if waiting then
        if held then
            UIManager:unschedule(sleep)
            sleep()
        end
        return
    end
    -- Asleep already (a charger, or the cover of a sleeping device):
    -- KOReader only goes back to sleep.
    if Device.screen_saver_mode then
        replaced()
        return
    end
    local from = time.now()
    local ok, err = pcall(send, say)
    if not ok then
        logger.err("kobodraw: sending the notes before sleep failed:", err)
    end
    if Device.is_cover_closed or time.to_s(time.now() - from) < SleepSend.NOTICED then
        sleep()
    else
        waiting = true
        UIManager:scheduleIn(SleepSend.TURN, after_turn)
    end
end

-- send_notes(say) sends what is to be sent, if anything; say(text) shows a
-- message until the device sleeps. Each new plugin instance hands in its
-- own, and the newest one is called.
function SleepSend.install(send_notes)
    send = send_notes
    if replaced or not UIManager.event_handlers.Suspend then
        return
    end
    replaced = UIManager.event_handlers.Suspend
    UIManager.event_handlers.Suspend = on_suspend
end

return SleepSend
