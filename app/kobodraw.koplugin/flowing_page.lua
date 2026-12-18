--[[
A page of a flowing book (EPUB, FB2, HTML and the rest KOReader opens with
crengine) for notes beside a page: what page_backdrop.lua, page_notes.lua
and page_overlay.lua need of crengine, and nothing else of it.

The page is the view. crengine lays the book out into pages the size of
the reader's view, the whole screen (ReaderRolling sets it to
Screen:getSize(), readerrolling.lua line 1108), so a page note of a
flowing book is that size in note units: note units are crengine's window
pixels on that page, the page at x 0..w, y 0..h, the footer and margins
included.

Drawing page n. crengine draws only the page it is on: draw() goes there
with the raw document's gotoPage, draws with drawCurrentPage into the
caller's buffer of the view's size (it lays the view out to the buffer's
size, base/cre.cpp drawCurrentPage, so a buffer of another size would
move the text) and goes back with gotoPos to the position it was at. This
is what CreDocument:drawCurrentView does for the reader, without its call
cache and its shared buffer, with the same night mode, smooth scaling and
dithering. Checked against a real KOReader (tests/real/epub.lua): the
page is the reader's own page pixel for pixel, and the reader's page,
position, ReaderRolling, ReaderView and the call cache are as before.
About 3 ms in colour on this machine.

Layout. Page n is only the same page while the layout is the same: a
new font size, margins, line spacing, rotation and the like move every
word. layout() names the layout: crengine's extended rendering hash (the
one ReaderRolling compares to see whether the book must be laid out
again, readerrolling.lua line 1040; it covers the fonts, sizes, margins,
spacing, styles, hyphenation and the view's size), the page count and the
view's size, which the hash should cover but which cost nothing to add. A
note is drawn over a page only when its layout is the one shown. When in
doubt they differ: a hash that changed for nothing makes the old notes
"another layout" (they stay, listed, and come back when it does), never
ink over other text.

While KOReader is still laying the book out again after a change (partial
rerendering, on by default: the hash is a temporary one and the page
numbers are not final until it reloads the book, readerrolling.lua
handleRenderingDelayed and _stepRerenderingAutomation) and in the modes
this version does not support (scroll mode, two pages side by side),
unready() says why and nothing of the page notes shows or opens.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")

local FlowingPage = {}

-- True for a document crengine lays out.
function FlowingPage.is(document)
    return document ~= nil and document.provider == "crengine"
end

-- The size of every page in note units: the view's.
function FlowingPage.size()
    local screen = Device.screen
    return { w = screen:getWidth(), h = screen:getHeight() }
end

-- The name of the layout the book is shown with now; nil for a book with
-- fixed pages.
function FlowingPage.layout(document)
    if not FlowingPage.is(document) then
        return nil
    end
    local size = FlowingPage.size()
    return string.format("%s %d %dx%d", tostring(document:getDocumentRenderingHash(true)),
        document:getPageCount(), size.w, size.h)
end

-- Why page notes cannot show in this reader of a flowing book now: nil
-- when they can, "mode" in scroll mode or with two pages side by side,
-- "rendering" while KOReader is still laying the book out again.
function FlowingPage.unready(ui)
    local document = ui.document
    if ui.view.view_mode ~= "page" or document:getVisiblePageCount() ~= 1 then
        return "mode"
    end
    if (ui.rolling and ui.rolling.rendering_state ~= nil) or document:isRerenderingDelayed() then
        return "rendering"
    end
    return nil
end

-- Draws page n into bb, a buffer of the view's size, 32 bit for colour
-- or 8 bit for grey, and puts crengine back where it was.
function FlowingPage.draw(document, n, bb)
    local cre = document._document
    local pos = cre:getCurrentPos()
    cre:gotoPage(n)
    local ok, err = pcall(cre.drawCurrentPage, cre, bb, bb:getType() == Blitbuffer.TYPE_BBRGB32,
        Device.screen.night_mode and document._nightmode_images, document._smooth_scaling, Device.screen.sw_dithering)
    cre:gotoPos(pos)
    if not ok then
        error(err, 0)
    end
end

-- A new buffer of the view's size with page n in it, of `kind`: the
-- buffer type of a canvas buffer, 32 bit or else 8 bit.
function FlowingPage.bitmap(document, n, kind)
    local size = FlowingPage.size()
    local bb = Blitbuffer.new(size.w, size.h,
        kind == Blitbuffer.TYPE_BBRGB32 and Blitbuffer.TYPE_BBRGB32 or Blitbuffer.TYPE_BB8)
    local ok, err = pcall(FlowingPage.draw, document, n, bb)
    if not ok then
        bb:free()
        error(err, 0)
    end
    return bb
end

-- Writes the picture of page n, in grey, to `path` through a temporary
-- file. Returns true, or false and why not.
function FlowingPage.write_picture(document, n, path)
    local ok, bb = pcall(FlowingPage.bitmap, document, n, Blitbuffer.TYPE_BB8)
    if not ok then
        return false, bb
    end
    local tmp = path .. ".tmp"
    local written, err = pcall(bb.writePNG, bb, tmp)
    bb:free()
    if written and err ~= false then
        written, err = os.rename(tmp, path)
    end
    if not written then
        os.remove(tmp)
        return false, err
    end
    return true
end

return FlowingPage
