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

T.case("base64 and data URLs match the standard", function()
    T.eq(ImageFiles.base64(""), "")
    T.eq(ImageFiles.base64("f"), "Zg==")
    T.eq(ImageFiles.base64("fo"), "Zm8=")
    T.eq(ImageFiles.base64("foo"), "Zm9v")
    T.eq(ImageFiles.base64("foobar"), "Zm9vYmFy")
    T.eq(ImageFiles.base64("\255\254\253\0"), "//79AA==")
    T.eq(ImageFiles.data_url("image/png", "foo"), "data:image/png;base64,Zm9v")
end)

-- The plain Lua encoder the plugin used before, kept as the reference.
local function reference_base64(data)
    local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local out = {}
    for i = 1, #data, 3 do
        local a, b, c = data:byte(i, i + 2)
        local v = a * 65536 + (b or 0) * 256 + (c or 0)
        local q = {}
        for k = 3, 0, -1 do
            local idx = math.floor(v / 64 ^ k) % 64
            q[#q + 1] = B64:sub(idx + 1, idx + 1)
        end
        if not b then
            q[3], q[4] = "=", "="
        elseif not c then
            q[4] = "="
        end
        out[#out + 1] = table.concat(q)
    end
    return table.concat(out)
end

T.case("base64 matches the reference for every length and byte", function()
    math.randomseed(7)
    for len = 0, 200 do
        local bytes = {}
        for i = 1, len do
            bytes[i] = string.char(math.random(0, 255))
        end
        local data = table.concat(bytes)
        T.eq(ImageFiles.base64(data), reference_base64(data))
    end
    local all = {}
    for i = 0, 255 do
        all[#all + 1] = string.char(i)
    end
    local data = table.concat(all)
    T.eq(ImageFiles.base64(data), reference_base64(data))
end)

T.case("base64 cut into e-mail lines ends every line with CRLF", function()
    T.eq(ImageFiles.base64("", 76), "")
    T.eq(ImageFiles.base64("foo", 76), "Zm9v\r\n")
    T.eq(ImageFiles.base64("foobar", 4), "Zm9v\r\nYmFy\r\n")
    T.eq(ImageFiles.base64("fooba", 4), "Zm9v\r\nYmE=\r\n")
    math.randomseed(11)
    for _, len in ipairs({ 1, 56, 57, 58, 113, 114, 115, 1000 }) do
        local bytes = {}
        for i = 1, len do
            bytes[i] = string.char(math.random(0, 255))
        end
        local data = table.concat(bytes)
        local plain = ImageFiles.base64(data)
        local wrapped = ImageFiles.base64(data, 76)
        T.eq(wrapped:sub(-2), "\r\n")
        local lines = {}
        for l in wrapped:gmatch("(.-)\r\n") do
            T.truthy(#l <= 76 and #l > 0)
            lines[#lines + 1] = l
        end
        for i = 1, #lines - 1 do
            T.eq(#lines[i], 76)
        end
        T.eq(table.concat(lines), plain)
    end
    T.falsy(pcall(ImageFiles.base64, "abc", 75))
end)
