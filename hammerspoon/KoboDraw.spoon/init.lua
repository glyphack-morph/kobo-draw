-- KoboDraw: starts the kobo-draw hub, draws its live pen strokes as a
-- transparent, click-through overlay on one screen, and opens a chooser
-- with every action on one hotkey. Notes and elements arrive as Excalidraw
-- documents and elements.
--
-- Usage, with this folder at ~/.hammerspoon/Spoons/KoboDraw.spoon:
--   hs.loadSpoon("KoboDraw")
--   spoon.KoboDraw:run({
--       hotkey = { { "cmd", "ctrl", "alt" }, "p" },
--       hub = {},
--   })
--
-- The parts live in the same folder as this file:
--   json      JSON decoder
--   note      the elements of the shown note
--   shapes    Excalidraw elements as hs.canvas elements
--   frame     the rectangle the tablet screen maps onto
--   overlay   the windows on screen
--   renderer  copies the note into the canvases
--   connection the websocket to the hub
--   session   one running overlay and the hub's messages
--   pairing   the prompt for a tablet that asks to pair
--   switches  the saved Mac switches for the tablet mouse and screen pictures
--   token     the local token every request to the hub carries
--   api       requests to the hub's /api routes
--   hub       the hub process and the ready block
--   chooser   the list of actions

local PARTS_DIR = (debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or ".") .. "/"
local parts = {}

-- Loads a file from this folder once and returns what it returns.
-- The file gets this function as its argument, to load the parts it needs.
local function import(name)
    if parts[name] == nil then
        parts[name] = assert(loadfile(PARTS_DIR .. name .. ".lua"))(import)
    end
    return parts[name]
end

local Chooser = import("chooser")
local Hub = import("hub")
local HubApi = import("api")
local JsonReader = import("json")
local Session = import("session")
local Switches = import("switches")
local Util = import("util")

local obj = {}
obj.__index = obj
obj.name = "KoboDraw"
obj.version = "1.0"

local OVERLAY_DEFAULTS = {
    url = nil,
    screen = nil,
    alpha = 1.0,
    mapping = "fit",
    strokeScale = 1.0,
    colorOverride = nil,
    background = nil,
    level = "screenSaver",
    onStatus = nil,
}

local DEFAULT_HOTKEY = { { "cmd", "ctrl", "alt" }, "p" }

local session = nil
local chooser = nil
local chooserHotkey = nil
-- The overlay options of the last api.start.
local overlayOpts = nil

-- How long the alert that says the hub's info cannot be read stays, in
-- seconds.
local INFO_ALERT_SECONDS = 10

-- The actions the chooser runs, all on the running overlay session.
local api = {}

-- Internals for testing from the console: _debug.session is the running
-- session, so session:receive('{"t":"hover","x":100,"y":100}') feeds a
-- message. decode is the JSON decoder, chooser returns the chooser, api
-- holds the actions and import loads a part (the tests stub parts with it).
obj._debug = { session = nil, decode = JsonReader.decode, api = api, import = import }

------------------------------------------------------------------------------
-- Overlay
------------------------------------------------------------------------------

-- Creates the overlay and connects to the hub. Calling it again restarts
-- with the new options.
function api.start(opts)
    api.stop()
    overlayOpts = opts
    session = Session.new(Util.merged(OVERLAY_DEFAULTS, opts), Hub.token)
    obj._debug.session = session
    session:start()
end

function api.stop()
    if not session then return end
    session:stop()
    session = nil
    obj._debug.session = nil
end

function api.toggle()
    if not session then return end
    session:toggle()
end

-- Empties the overlay. New strokes and the next full note draw again.
function api.clear()
    if not session then return end
    session:clear()
end

-- Moves the overlay and its frame to the next screen. The frame keeps its
-- relative position and size.
function api.nextScreen()
    if not session then return end
    session:nextScreen()
end

-- Shows or hides the frame outline with its move and resize handles. The
-- tablet maps onto the frame either way.
function api.showFrame(visible)
    if not session then return end
    session:showFrame(visible == true)
end

-- Puts the frame back to its default, a tablet shaped rectangle centred on
-- the overlay screen, and saves it.
function api.resetFrame()
    if not session then return end
    session:resetFrame()
end

-- Asks the hub to have the tablet stream pen hover positions, or to stop.
function api.setHover(on)
    if not session then return false end
    return session:setHover(on)
end

-- Captures the screen area under the frame and sends it to the tablet as
-- the background of the shown note.
function api.sendScreen()
    if not session then return end
    session:sendScreen(nil, false)
end

function api.clearBackground()
    if not session then return end
    session:clearBackground()
end

-- Asks the hub to show whatever note the tablet shows.
function api.follow()
    if not session then return end
    session:follow()
end

local UNKNOWN_ADDRESS = "the hub's address is not known; see the alert at the start"

-- The address of the hub's live page, without the token, or nil when the
-- hub's address is not known.
local function liveUrl()
    local base = Util.liveBase(session and session.settings.url or OVERLAY_DEFAULTS.url)
    return base and base .. "/"
end

function api.liveUrl()
    return liveUrl() or UNKNOWN_ADDRESS
end

-- Opens the live page in the default browser with the local token after
-- the #, which the page saves and removes from the address bar. The part
-- after the # is never sent to the server. Without a readable token the
-- page opens plain and asks for the token itself.
function api.openLivePage()
    if not liveUrl() then
        hs.alert.show("kobodraw: " .. UNKNOWN_ADDRESS)
        return
    end
    local token, err = Hub.token:read()
    if not token then
        Util.log(err .. "; opening the live page without it")
        hs.urlevent.openURL(api.liveUrl())
        return
    end
    hs.urlevent.openURL(api.liveUrl() .. "#t=" .. token)
end

-- Opens the report folder from the resolved hub info in Finder.
function api.openReports()
    local ok, err = Hub.openReports()
    if not ok then hs.alert.show("kobodraw: " .. tostring(err)) end
end

function api.status()
    if not session then return { running = false } end
    return session:status()
end

-- One line summary of the status for an alert.
local function statusLine()
    local st = api.status()
    if not st.running then return "kobodraw: not started" end
    local r = st.frame.rect
    return string.format("kobodraw: %s, note %s, %d elements, frame %dx%d",
        st.connection, tostring(st.name or st.note or "none"), st.elements, math.floor(r.w + 0.5), math.floor(r.h + 0.5))
end

-- Shows the one line summary and prints the full status in the console.
function api.showStatus()
    hs.alert.show(statusLine())
    print(hs.inspect(api.status()))
end

------------------------------------------------------------------------------
-- Mac switches, saved with hs.settings
------------------------------------------------------------------------------

-- True while pen taps and pen scrolls from the tablet act as the Mac's
-- mouse. Off unless it was turned on.
function api.mouseAllowed()
    return Switches.mouse:isOn()
end

function api.allowMouse(on)
    Switches.mouse:set(on)
end

-- True while the tablet may ask for a picture of the screen inside the
-- frame. Off unless it was turned on.
function api.screenAllowed()
    return Switches.screen:isOn()
end

function api.allowScreen(on)
    Switches.screen:set(on)
end

------------------------------------------------------------------------------
-- Paired tablets
------------------------------------------------------------------------------

local function hubApi()
    return HubApi.new(Util.httpBase(session and session.settings.url or OVERLAY_DEFAULTS.url), Hub.token)
end

-- Asks the hub for the paired tablets. callback gets the list, each entry
-- { id, name, added, connected } with added in unix seconds, or nil and the
-- reason.
function api.listTablets(callback)
    hubApi():tablets(callback)
end

-- Makes the hub forget a tablet and close its connections. callback gets
-- true, or false and the reason.
function api.forgetTablet(id, callback)
    hubApi():forgetTablet(id, callback)
end

-- Opens pairing on the hub for a few minutes. callback gets the seconds it
-- stays open, or nil and the reason.
function api.armPairing(callback)
    hubApi():armPairing(callback)
end

------------------------------------------------------------------------------
-- Hub process
------------------------------------------------------------------------------

Hub.overlayStatus = function()
    return session and session.connection.status or "not started"
end

api.restartHub = Hub.restart

-- Restart hub found new addresses: the overlay connects to the new one,
-- unless its url was given in the overlay options.
Hub.infoChanged = function(info)
    OVERLAY_DEFAULTS.url = info.ws
    if session and session.settings.url ~= Util.merged(OVERLAY_DEFAULTS, overlayOpts).url then
        Util.log("the hub's address changed; the overlay connects to " .. info.ws)
        api.start(overlayOpts)
    end
end

------------------------------------------------------------------------------
-- Chooser
------------------------------------------------------------------------------

local function getChooser()
    if not chooser then chooser = Chooser.new(api) end
    return chooser
end

obj._debug.chooser = getChooser

-- Binds the hotkey that opens or closes the chooser, replacing the previous
-- binding.
local function bindChooser(mods, key)
    if chooserHotkey then chooserHotkey:delete() end
    chooserHotkey = hs.hotkey.bind(mods, key, function() getChooser():toggle() end)
end

------------------------------------------------------------------------------
-- Run
------------------------------------------------------------------------------

-- Starts the hub, starts the overlay hidden, binds the chooser hotkey and,
-- once the hub answers, prints in the console where everything is. Calling it again
-- restarts the overlay with the new options.
--
-- opts, all optional:
--   hotkey   { mods, key } that opens and closes the chooser.
--            Default { { "cmd", "ctrl", "alt" }, "p" }.
--   hub      a table of hub options, plus bin and log. Every other key is
--            passed to kobodraw-hub as a flag. false leaves the hub alone.
--   overlay  options for the overlay: url, screen, alpha, mapping,
--            strokeScale, colorOverride, background, level, onStatus.
--
-- When the hub's info cannot be read (the hub binary is missing or too
-- old, or an option is wrong), an alert says what to do and only the
-- chooser hotkey is bound; with hub = false the overlay still starts when
-- overlay.url is given.
function obj:run(opts)
    opts = opts or {}
    local hotkey = opts.hotkey or DEFAULT_HOTKEY
    bindChooser(hotkey[1], hotkey[2])
    local _, err = Hub.start(opts.hub)
    local info = Hub.info()
    local url = info and info.ws or (opts.hub == false and opts.overlay and opts.overlay.url)
    if not url then
        hs.alert.show("kobodraw: " .. err, INFO_ALERT_SECONDS)
        return self
    end
    OVERLAY_DEFAULTS.url = url
    api.start(opts.overlay)
    if info then Hub.announce() end
    return self
end

return obj
