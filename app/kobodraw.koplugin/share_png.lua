--[[
The PNG picture of a share: the shared elements drawn with the canvas's
own renderer into a buffer of their own, cropped to the elements' box with
a margin, on white, without the page pattern, at zoom 1 or smaller (see
Share.layout), pictures included.

Colour order: on a Kobo whose screen takes blue, green, red, KOReader
decodes pictures in that order, while the renderer makes colours in red,
green, blue order. So with bgr set the renderer makes its colours swapped
too, the whole buffer is then in the screen's order, and one pass swaps it
back to red, green, blue before the PNG is written.

The buffer is the screen's type and is freed as soon as the PNG is
written, as are the decoded pictures. A 32 bit buffer goes to the PNG
encoder as it is, without the copy Blitbuffer's writePNG makes.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local ffi = require("ffi")

local Geometry = require("kobodraw.geometry")
local Images = require("kobodraw.images")
local Renderer = require("kobodraw.render")
local Share = require("kobodraw.share")

local SharePng = {}

-- Swaps the first and third byte of every pixel of a 32 bit buffer in
-- place.
function SharePng.swap_red_blue(bb)
    local w, h = bb:getWidth(), bb:getHeight()
    local stride = tonumber(bb.stride)
    local p = ffi.cast("uint8_t *", bb.data)
    local last = (w - 1) * 4
    for y = 0, h - 1 do
        local row = p + y * stride
        for x = 0, last, 4 do
            row[x], row[x + 2] = row[x + 2], row[x]
        end
    end
end

-- Writes bb as a PNG file. A 32 bit buffer laid out plainly (not
-- rotated, not inverted, rows without padding) holds red, green, blue and
-- alpha bytes, which is what the encoder takes, so it is handed over as it
-- is; writePNG would first copy it (16 MB at the size limit). Any other
-- buffer goes through writePNG. Returns true, or false and why not.
function SharePng.write(bb, path)
    local w, h = bb:getWidth(), bb:getHeight()
    if bb:getType() == Blitbuffer.TYPE_BBRGB32 and bb:getRotation() == 0 and bb:getInverse() == 0
        and tonumber(bb.stride) == w * 4 then
        local Png = require("ffi/png")
        return Png.encodeToFile(path, ffi.cast("const uint8_t *", bb.data), w, h, 4)
    end
    return bb:writePNG(path)
end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local data = f:read("*a")
    f:close()
    return data
end

--[[
Renders elements (Share.elements copies, in drawing order) to PNG bytes.
opts:
  elements          the elements
  width_multiplier, pen_multiplier   as the canvas draws them
  file_path(file_id) the path of a picture's bytes, or nil
  dir               a folder for the PNG file while it is written
  bgr               the screen takes blue, green, red (default: ask the
                    device)
  bb_type           buffer type (default: the screen's)
Returns the PNG bytes and the layout { x, y, scale, w, h }, or nil and
why not ("empty" when there is nothing to draw).
]]
function SharePng.render(opts)
    local bgr = opts.bgr
    if bgr == nil then
        bgr = Device:hasBGRFrameBuffer() == true
    end
    local bb_type = opts.bb_type or Device.screen.bb:getType()
    local renderer = Renderer.new{
        width_multiplier = opts.width_multiplier,
        pen_multiplier = opts.pen_multiplier,
        bgr = bgr,
    }
    local box = Share.box(opts.elements, function(el) return renderer:measure_text(el) end)
    if not box then
        return nil, "empty"
    end
    local layout = Share.layout(box)
    local images = Images.new{
        file_path = opts.file_path,
        screen_w = layout.w,
        screen_h = layout.h,
        -- One decoded picture and one scaled copy at a time.
        decoded_budget = 0,
        copy_budget = 0,
    }
    renderer.images = images
    local ok_bb, bb = pcall(Blitbuffer.new, layout.w, layout.h, bb_type)
    if not ok_bb or not bb then
        images:free()
        return nil, "no memory for a picture of " .. layout.w .. " by " .. layout.h .. " pixels"
    end
    local path = opts.dir .. "/.share-" .. tostring(os.time()) .. ".png"
    local ok, err = pcall(function()
        renderer:set_clip(0, 0, layout.w, layout.h)
        renderer:fill(bb, 0, 0, layout.w, layout.h, Renderer.WHITE)
        local view = Geometry.Viewport.new(layout.x, layout.y, layout.scale)
        for _, el in ipairs(opts.elements) do
            renderer:draw_element(bb, el, view)
        end
        images:free()
        if bgr and bb:getType() == Blitbuffer.TYPE_BBRGB32 then
            SharePng.swap_red_blue(bb)
        end
        local wok, werr = SharePng.write(bb, path)
        if wok == false then
            error(werr or "could not write the picture")
        end
    end)
    images:free()
    bb:free()
    local data = ok and read_file(path)
    os.remove(path)
    if not ok then
        return nil, tostring(err)
    end
    if not data or data == "" then
        return nil, "could not write the picture"
    end
    return data, layout
end

return SharePng
