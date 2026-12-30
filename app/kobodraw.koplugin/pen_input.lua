--[[
The pen as the kernel reports it, for every code that takes the pen from
KOReader's stylus callback: the canvas (canvas_widget.lua) and the ink
written on a book page (page_ink.lua). The one place that decides what a
pen sample is.

Why not the slot alone. KOReader's routeStylusEvents
(frontend/device/input.lua) rewrites slot.tool to the eraser or the
highlighter while a pen key is held and never resets it in its slot
table, drops hover only while slot.tool is the pen, and routes any
contact in its pen slot as the stylus, a finger's too. So:
  - touch or hover: the raw pressure of the slot (0 is hover), or the
    contact id where the pen reports no pressure (the setting Pen without
    pressure, the emulator, or no pressure seen for NO_PRESSURE_SAMPLES
    samples with a contact id: watch);
  - tip or eraser end: the raw ABS_MT_TOOL_TYPE of the slot (tool);
  - a finger in the pen slot is not the pen (is_finger);
  - slot.tool is put back to the pen when no pen key is held
    (repair_tool), so KOReader drops hover again.
The keys are read from KOReader's key states, which it resets on release
(button_mode).

The raw values come from an event adjust hook, installed once (hooks
cannot be removed) by the first listen(); it costs a few comparisons per
raw input event and fills one state shared by everyone (raw).

It is also the one place that tells the palm from a finger (palm).
KOReader has no such rule: without this a hand resting on the page turns
it or selects words.
]]

local Device = require("device")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
require("ffi/linux_input_h")

local C = ffi.C
local EV_ABS = C.EV_ABS
local ABS_MT_SLOT = C.ABS_MT_SLOT
local ABS_MT_PRESSURE = C.ABS_MT_PRESSURE
local ABS_MT_TRACKING_ID = C.ABS_MT_TRACKING_ID
local ABS_MT_TOOL_TYPE = C.ABS_MT_TOOL_TYPE

local PenInput = {}

PenInput.TOOL_FINGER = 0
PenInput.TOOL_PEN = 1
PenInput.TOOL_ERASER = 2
-- Seconds, for telling the palm from a finger (palm): a hand that comes
-- down this soon after the pen was seen is the palm; so is one that comes
-- back this soon after the palm; and a palm that stays this long after the
-- pen left is a finger again.
PenInput.FINGER_BLOCK = 0.3
PenInput.PALM_BACK = 1
PenInput.PALM_REST = 10
-- Samples with a contact id and no pressure after which touch is told
-- from hover by the contact id.
PenInput.NO_PRESSURE_SAMPLES = 40
local MAX_SLOTS = 16

-- slot: the slot the next values are for; per slot pressure, its peak and
-- the real tool type; the highest pressure seen; no_pressure once the
-- pen showed it reports none (watch), and the samples counted for that.
local raw = { slot = 0, pressure = {}, peak = {}, tool = {}, pressure_max = 0, no_pressure = false, id_samples = 0 }
PenInput.raw = raw

-- Starts from nothing (the canvas opens): pressures and their peaks, tool
-- types, the slot. In place, so whoever holds raw keeps it.
function PenInput.reset()
    raw.slot, raw.pressure_max = 0, 0
    raw.tool = {}
    for i = 0, MAX_SLOTS - 1 do
        raw.pressure[i] = 0
        raw.peak[i] = 0
    end
end
PenInput.reset()

local function adjust_hook(__, ev)
    if ev.type ~= EV_ABS then
        return
    end
    local code, value = ev.code, ev.value
    if code == ABS_MT_SLOT then
        raw.slot = value
    elseif code == ABS_MT_PRESSURE then
        local slot = raw.slot
        raw.pressure[slot] = value
        if value > raw.pressure_max then
            raw.pressure_max = value
        end
        if value > (raw.peak[slot] or 0) then
            raw.peak[slot] = value
        end
    elseif code == ABS_MT_TRACKING_ID then
        if value < 0 then
            raw.pressure[raw.slot] = 0
        end
    elseif code == ABS_MT_TOOL_TYPE then
        raw.tool[raw.slot] = value
    end
end

local installed = false

-- Starts receiving raw values from `input` (KOReader's Device.input): the
-- hook, once, and the slot and tool types KOReader already knows, since
-- the kernel only reports a tool type when it changes. KOReader rewrites
-- a pen to 2 or 3 while a pen key is held, so those count as a pen.
function PenInput.listen(input)
    if not installed and input.registerEventAdjustHook then
        input:registerEventAdjustHook(adjust_hook)
        installed = true
    end
    raw.slot = input.cur_slot or raw.slot
    for slot, data in pairs(input.ev_slots or {}) do
        local tool = type(data) == "table" and data.tool or nil
        if tool == 2 or tool == 3 then
            tool = PenInput.TOOL_PEN
        end
        if type(slot) == "number" and tool ~= nil and raw.tool[slot] == nil then
            raw.tool[slot] = tool
        end
    end
end

-- The pen touched the screen: for KOReader's timers (auto suspend, dimming)
-- that is a use of the tablet like a finger's. They hear of input from
-- UIManager, which a pen taken in the stylus callback never reaches.
function PenInput.used()
    UIManager.event_hook:execute("InputEvent")
end

-- True when touch is told from hover by the contact id: the setting Pen
-- without pressure, the emulator, or a pen that showed it has none.
function PenInput.by_id(settings)
    return settings:get("pen_no_pressure") or Device:isEmulator() or raw.no_pressure
end

-- True when the sample in `slot` (slot index `index`) touches the screen.
function PenInput.touches(slot, index, by_id)
    if by_id then
        return slot.id ~= nil and slot.id >= 0
    end
    return (raw.pressure[index] or 0) > 0
end

-- Counts a sample with a contact id from a pen that never reported
-- pressure; true at the sample after which touch is told by the contact
-- id from now on.
function PenInput.watch(slot, index)
    if raw.no_pressure or not slot.id or slot.id < 0 or (raw.peak[index] or 0) > 0 then
        return false
    end
    raw.id_samples = raw.id_samples + 1
    if raw.id_samples < PenInput.NO_PRESSURE_SAMPLES then
        return false
    end
    raw.no_pressure = true
    return true
end

-- The setting Pen without pressure changed: watch again from nothing.
function PenInput.watch_again()
    raw.no_pressure, raw.id_samples = false, 0
end

-- The real tool type of slot `index`, or nil when none was seen.
function PenInput.tool(index)
    return raw.tool[index]
end

-- True when a finger is in slot `index` (KOReader routes its pen slot
-- number, which a finger can take).
function PenInput.is_finger(index)
    return raw.tool[index] == PenInput.TOOL_FINGER
end

-- Puts slot.tool back to the pen when the slot's real tool is the pen and
-- no pen key is held: KOReader leaves it rewritten after a key was held.
function PenInput.repair_tool(slot, index, input)
    if raw.tool[index] == PenInput.TOOL_PEN and not input.stylus_eraser_active and not input.stylus_highlighter_active then
        slot.tool = PenInput.TOOL_PEN
    end
end

-- What the pen in slot `index` asks for by its keys and its real tool
-- type, with the setting Pen key that pans on `pan_button`: "pan",
-- "erase" or nil. Never from slot.tool.
function PenInput.button_mode(pan_button, input, index)
    local pan_held, erase_held
    if pan_button == "btn332" then
        pan_held, erase_held = input.stylus_highlighter_active, input.stylus_eraser_active
    else
        pan_held, erase_held = input.stylus_eraser_active, input.stylus_highlighter_active
    end
    if pan_held then
        return "pan"
    end
    if erase_held or raw.tool[index] == PenInput.TOOL_ERASER then
        return "erase"
    end
    return nil
end

-- When the hand now on the screen came down, and the last gesture of a hand
-- while the pen was there.
local hand = { since = -math.huge, palm = -math.huge }

-- True when a finger that came down before time `t` still rests on the
-- screen, as KOReader's gesture detector knows it.
local function rests_since_before(t)
    local detector = Device.input.gesture_detector
    for __, contact in pairs(detector and detector.active_contacts or {}) do
        local first = contact.initial_tev
        if t and first and first.timev < t then
            return true
        end
    end
    return false
end

-- Asked for every finger gesture, in order: true when it is the palm of the
-- hand that writes, to be ignored. `pen` is { down, last_seen }, last_seen
-- the time of the last pen sample, hovering too; `touch` the gesture when it
-- is a finger coming down. A hand is the palm when the pen was seen while it
-- was on the screen or just before, and stays it until it lifts, whatever
-- part of it touches meanwhile.
function PenInput.palm(pen, now, touch)
    if touch and now - hand.palm > PenInput.PALM_BACK and not rests_since_before(touch.time) then
        hand.since = now
    end
    local away = pen.down and 0 or now - pen.last_seen
    if away < PenInput.FINGER_BLOCK then
        hand.palm = now
    end
    return pen.down or away < PenInput.PALM_REST and pen.last_seen > hand.since - PenInput.FINGER_BLOCK
end

-- Pen pressure of slot `index` as 0..1 from the raw value and the highest
-- value seen so far; 0.5 when the driver never reported pressure.
function PenInput.pressure(index)
    if raw.pressure_max <= 0 then
        return 0.5
    end
    local p = (raw.pressure[index] or 0) / raw.pressure_max
    if p > 1 then p = 1 end
    return p
end

return PenInput
