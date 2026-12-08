local T = require("helper")
local Fakes = require("fakes")
local ImageFiles = require("kobodraw.image_files")

T.case("PNG and JPEG bytes are told apart and measured without decoding", function()
    local mime, ext, w, h = ImageFiles.sniff(Fakes.png(640, 480))
    T.eq(mime, "image/png")
    T.eq(ext, "png")
    T.eq(w, 640)
    T.eq(h, 480)
    -- SOI, an APP0 segment of 4 bytes, then SOF0 of 300 by 200.
    local jpeg = "\255\216" .. "\255\224\0\4\0\0" .. "\255\192\0\17\8\0\200\1\44\3" .. string.rep("\0", 12)
    mime, ext, w, h = ImageFiles.sniff(jpeg)
    T.eq(mime, "image/jpeg")
    T.eq(ext, "jpg")
    T.eq(w, 300)
    T.eq(h, 200)
    T.eq(ImageFiles.sniff("GIF89a......"), nil)
    T.eq(ImageFiles.sniff("\255\216\255"), nil)
end)

T.case("pictures keep the hub's limits", function()
    T.truthy(ImageFiles.check(Fakes.png(4096, 4096)))
    local ok, why = ImageFiles.check(Fakes.png(4097, 4096))
    T.eq(ok, nil)
    T.truthy(why:find("pixels"))
    T.eq(ImageFiles.check(Fakes.png(0, 10)), nil)
    T.eq(ImageFiles.check(""), nil)
    T.eq(ImageFiles.check("text"), nil)
end)

T.case("file ids are 40 hex characters", function()
    local id = ImageFiles.new_id(function(n) return string.rep("\171", n) end)
    T.eq(id, string.rep("ab", 20))
    T.truthy(ImageFiles.new_id(nil):match("^%x+$"))
    T.eq(#ImageFiles.new_id(function() return nil end), 40)
end)

T.case("the screen picture is found by its role", function()
    local note = { elements = {
        { id = "a", type = "image", customData = { kobodraw_role = "screen" } },
        { id = "b", type = "image", customData = { kobodraw = true } },
        { id = "c", type = "rectangle", customData = { kobodraw_role = "screen" } },
    } }
    local found = ImageFiles.with_role(note, ImageFiles.SCREEN)
    T.eq(#found, 1)
    T.eq(found[1].id, "a")
    T.truthy(ImageFiles.has_pictures(note))
    local x, y, w, h = ImageFiles.view_box({ x = 10, y = 20, scale = 2 }, 100, 50)
    T.eq(x, 10)
    T.eq(y, 20)
    T.eq(w, 50)
    T.eq(h, 25)
end)
