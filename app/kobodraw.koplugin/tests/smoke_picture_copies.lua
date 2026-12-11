--[[
Smoke test of stored copies (stored_copy.lua): loads the real main.lua and
canvas_widget.lua over the stand-ins of tests/smoke_env.lua. A picture
larger than the 600 x 800 screen is added to a note; its stored copy is
made once the pen is away and the screen is quiet, never while the pen is
near; the note opened again draws from the copy without decoding the
picture; the copy is not one of the note's pictures for export; it goes
when its picture leaves the note and when the note is deleted. Run on its
own:

  luajit tests/smoke_picture_copies.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_picture_copies.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local CanvasPictures = require("kobodraw.canvas_pictures")
local Fakes = require("fakes")
local StoredCopy = require("kobodraw.stored_copy")
local codec = require("kobodraw.jsoncodec")

local plugin = KoboDraw:new{}
local store = plugin.shared.store

local function exists(path)
    local f = io.open(path, "rb")
    if f then
        f:close()
    end
    return f ~= nil
end

local function close()
    local c = Canvas.current()
    if c then
        c:onClose()
        Env.tick()
    end
end

local note_id, file_id, small_id, copy_path

T.case("a picture larger than the screen gets its stored copy once the pen is away", function()
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    note_id = c.note.id
    -- 1600 x 1000 on the 600 x 800 screen: the copy is 800 x 500.
    local el = assert(c:add_image(Fakes.png(1600, 1000)))
    local small = assert(c:add_image(Fakes.png(400, 300)))
    file_id, small_id = el.fileId, small.fileId
    copy_path = store:copy_path(note_id, file_id)
    T.eq(c:copies_pending(), 1, "only the large picture")
    -- The pen on the screen: nothing is made however long it stays.
    Env.pen_down(300, 700, 1000)
    for _ = 1, 10 do
        Env.advance(0.3)
        Env.pen_move(300, 700, 1000)
    end
    T.truthy(c:pen_near())
    T.eq(c:copies_pending(), 1)
    T.falsy(exists(copy_path))
    Env.pen_up(300, 700)
    Env.advance(4)
    Env.check_errors()
    T.eq(c:copies_pending(), 0)
    T.truthy(exists(copy_path))
    T.falsy(exists(copy_path .. ".tmp"))
    T.truthy(StoredCopy.looks_made(copy_path, 1600, 1000, 600, 800, CanvasPictures.pixel_order()))
    T.falsy(exists(store:copy_path(note_id, small_id)), "no copy of a picture that fits")
    -- The copy stands in for the picture at once.
    local entry = c.images.decoded[file_id]
    T.eq(entry.bb:getWidth(), 800)
    T.eq(entry.bb:getHeight(), 500)
    close()
end)

T.case("the note opened again draws the large picture from its copy, without a decode", function()
    local before = Env.decoded or 0
    plugin:open_note(note_id)
    Env.tick()
    Env.advance(3)
    Env.check_errors()
    local c = Canvas.current()
    -- Only the small picture is decoded.
    T.eq((Env.decoded or 0) - before, 1)
    T.eq(c.images.decoded[file_id].bb:getWidth(), 800)
    T.falsy(c.images.decoded[file_id].wants_copy)
    T.eq(c:copies_pending(), 0)
    -- Zoomed in to 2x the picture is larger than its 800 x 500 copy,
    -- which is enlarged, not scaled.
    local el
    for _, e in ipairs(c.note.elements) do
        if e.fileId == file_id then
            el = e
        end
    end
    T.truthy(el)
    local n = Env.scalings(c, function()
        c.view.scale = 2
        c:redraw_all()
        Env.tick()
    end)
    T.eq(n, 2, "both pictures, once each")
    local copy = c.images.copies[el.id]
    T.truthy(copy and copy.enlarged, "enlarged from the copy")
    T.eq((Env.decoded or 0) - before, 1, "still no decode")
    Env.check_errors()
    close()
end)

T.case("the copy is not one of the note's pictures", function()
    local doc = codec.decode(store:export_document(note_id))
    local n = 0
    for id in pairs(doc.files) do
        n = n + 1
        T.truthy(id == file_id or id == small_id, id)
    end
    T.eq(n, 2)
    T.same(store:missing_files(note_id, { file_id, small_id }), {})
    local data = store:read_file(note_id, file_id)
    T.eq(data, Fakes.png(1600, 1000))
end)

T.case("a broken copy is ignored: the picture is decoded and the copy made again", function()
    local f = assert(io.open(copy_path, "rb"))
    local good = f:read("*a")
    f:close()
    f = assert(io.open(copy_path, "wb"))
    f:write(good:sub(1, #good - 100))
    f:close()
    local before = Env.decoded or 0
    plugin:open_note(note_id)
    Env.tick()
    T.eq((Env.decoded or 0) - before, 2, "both pictures decoded")
    Env.advance(3)
    Env.check_errors()
    f = assert(io.open(copy_path, "rb"))
    T.eq(#f:read("*a"), #good)
    f:close()
    close()
end)

T.case("the copy goes when its picture leaves the note, and with the note", function()
    local note = assert(store:load(note_id))
    local kept = {}
    for _, e in ipairs(note.elements) do
        if e.fileId ~= file_id then
            kept[#kept + 1] = e
        end
    end
    note.elements = kept
    note.files[file_id] = nil
    store:save(note)
    plugin:open_note(note_id)
    Env.tick()
    T.falsy(exists(copy_path))
    T.falsy(store:has_file(note_id, file_id))
    close()
    -- Back with its picture and copy, then the note deleted.
    store:write_file(note_id, file_id, Fakes.png(1600, 1000))
    local fh = assert(io.open(copy_path, "wb"))
    fh:write("KDPC")
    fh:close()
    store:delete(note_id)
    T.falsy(exists(copy_path))
    T.falsy(exists(store:files_dir(note_id)))
end)

Env.done = true
os.exit(T.report() and 0 or 1)
