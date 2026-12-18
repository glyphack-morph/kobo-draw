--[[
A guard against a KOReader crash: a tap on a button that was never
painted. Installed once when the plugin loads, in the reader and in the
file manager.

KOReader hands a whole batch of input to the widgets before it paints
again (uimanager.lua, handleInput). When one gesture of a batch opens a
dialog (lifting the pen after holding and dragging over words opens the
highlight dialog, one word opens the dictionary, a tap on a link opens the
link dialog) and a later tap of the same batch comes before the paint,
the dialog's buttons have no place on screen yet: their touch area is
their size at the screen's top left corner (Button and IconButton take
it in init, the place only comes with the first paint). A tap there
reaches the button, whose flash then indexes the missing place, and
KOReader stops ("button.lua:415: attempt to index field 'dimen'" on
2026.07; IconButton fails in uimanager.lua's widgetInvert).

KOReader 2026.07.1 and .2 have it (both builds are the same commit);
nightlies from 2026-11-09 (koreader PR #16327) skip the flash of a Button
and still run its callback, and IconButton still fails there. Here a tap
on a Button or IconButton that was never painted is taken and dropped:
the button was not on screen where the finger was, so neither the flash
nor its action is what the owner asked for. The next paint puts the
buttons in place and taps work as before.
]]

local UnpaintedTaps = {}

local installed = false

-- The part of each kind of button that gets its place on screen only when
-- KOReader paints it: a Button's frame, an IconButton's image.
local function frame(button) return button[1] end
local function image(button) return button.image end

local function guard(class, method, shown)
    local tap = class[method]
    class[method] = function(self, ...)
        local part = shown(self)
        if not (part and part.dimen) then
            return true
        end
        return tap(self, ...)
    end
end

function UnpaintedTaps.install()
    if installed then
        return
    end
    installed = true
    guard(require("ui/widget/button"), "onTapSelectButton", frame)
    guard(require("ui/widget/iconbutton"), "onTapIconButton", image)
end

return UnpaintedTaps
