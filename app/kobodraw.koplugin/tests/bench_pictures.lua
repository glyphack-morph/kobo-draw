--[[
The picture speed test (picturebench_ui.lua) in the simulator, not part of
run.lua. Runs the whole test as the Draw menu does, on a 1264 x 1680
screen like the Kobo Libra Colour's, and prints the report. Usage, from
the plugin folder:

  luajit tests/bench_pictures.lua [--pictures DIR] [--out FILE] [--quick]

--pictures DIR measures the PNG and JPEG files in DIR as "your pictures"
(read where they are, never copied); --out FILE also writes the report
there; --quick runs only the baseline and one picture, to see that it
works. Set
KOBODRAW_LIBBLITBUFFER to a libblitbuffer.so built from
vendor/koreader/base/blitbuffer.c (gcc -O2 -shared -fPIC) to use the C
blitter as the device does; without it the Lua blitter runs, much slower.

What is real here and what stands in (the report's header says it too):

- the canvas, the picture painter (images.lua), KOReader's BlitBuffer and
  the JIT are the real ones; CPU times are this machine's, not a Kobo's;
- PNG files are decoded and encoded by libpng through the FFI, into the
  buffer types MuPDF gives on the device (RGB into BBRGB24, RGBA into
  BBRGB32); the device decodes with MuPDF and encodes with lodepng;
- scaled copies are made by a box filter in Lua (FFI, compiled by the
  JIT) standing in for MuPDF's fz_scale_pixmap: the same kind of work,
  not the same code;
- JPEG is neither encoded nor decoded: the made up JPEG is a header with
  its size and decodes into a grey buffer, so JPEG sizes and decode
  times mean nothing;
- the display is the panel model of tests/panel_model.lua, which knows
  how long each kind of update runs on the Libra Colour, with colour on
  as the owner's tablet has it, so the screens after a change to
  pictures get the colour waveforms GLRC16 and GCC16;
- the clock (KOReader's ui/time and the test's own) is virtual: it moves
  with the real time spent working plus the modelled waits for the panel
  and the scheduled waits, so frame pacing and the finger's speed follow
  both, as on the device. "panel done" is when the model finished the
  last update since the action.
- memory is this LuaJIT process's, not KOReader's.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")

local opts = {}
do
    local i = 1
    while arg and arg[i] do
        local a = arg[i]
        if a == "--pictures" or a == "--out" then
            opts[a:sub(3)] = arg[i + 1]
            i = i + 2
        elseif a == "--quick" then
            opts.quick = true
            i = i + 1
        else
            io.stderr:write("unknown argument ", a, "\n")
            os.exit(2)
        end
    end
end

local EnvModule = dofile(tests_dir .. "/smoke_env.lua")
EnvModule.libblitbuffer = os.getenv("KOBODRAW_LIBBLITBUFFER")
local Env = EnvModule.setup{ w = 1264, h = 1680 }
-- The smoke harness turns the JIT off so renders compare exactly; the
-- device runs with it.
jit.on()

local ffi = require("ffi")
local bit = require("bit")
local Blitbuffer = Env.Blitbuffer

-- The real clock.
ffi.cdef[[
struct kd_bench_timespec { long tv_sec; long tv_nsec; };
int clock_gettime(int clk_id, struct kd_bench_timespec *tp);
]]
local ts = ffi.new("struct kd_bench_timespec")
local CLOCK_MONOTONIC = ffi.os == "OSX" and 6 or 1
local function real_clock()
    ffi.C.clock_gettime(CLOCK_MONOTONIC, ts)
    return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) * 1e-9
end

-- PNG through libpng's simplified API.
ffi.cdef[[
typedef struct kd_png_image {
    void *opaque;
    uint32_t version, width, height, format, flags, colormap_entries, warning_or_error;
    char message[64];
} kd_png_image;
int png_image_begin_read_from_memory(kd_png_image *image, const void *memory, size_t size);
int png_image_finish_read(kd_png_image *image, const void *background, void *buffer, int32_t row_stride,
    void *colormap);
void png_image_free(kd_png_image *image);
int png_image_write_to_memory(kd_png_image *image, void *memory, size_t *memory_bytes, int convert_to_8_bit,
    const void *buffer, int32_t row_stride, const void *colormap);
]]
local png
for _, name in ipairs({ "libpng16.so.16", "png16", "/opt/homebrew/lib/libpng16.dylib", "/usr/local/lib/libpng16.dylib" }) do
    local ok, lib = pcall(ffi.load, name)
    if ok then
        png = lib
        break
    end
end
local PNG_ALPHA, PNG_COLOR = 1, 2

local function png_decode(data)
    local img = ffi.new("kd_png_image")
    img.version = 1
    if png.png_image_begin_read_from_memory(img, data, #data) == 0 then
        return nil
    end
    local color, alpha = bit.band(img.format, PNG_COLOR) ~= 0, bit.band(img.format, PNG_ALPHA) ~= 0
    local bbtype
    if color then
        bbtype = alpha and Blitbuffer.TYPE_BBRGB32 or Blitbuffer.TYPE_BBRGB24
    else
        bbtype = alpha and Blitbuffer.TYPE_BB8A or Blitbuffer.TYPE_BB8
    end
    img.format = (color and PNG_COLOR or 0) + (alpha and PNG_ALPHA or 0)
    local bb = Blitbuffer.new(img.width, img.height, bbtype)
    -- 8 bit components: the row stride in components is the one in bytes.
    if png.png_image_finish_read(img, nil, bb.data, bb.stride, nil) == 0 then
        png.png_image_free(img)
        bb:free()
        return nil
    end
    return bb
end

local function png_encode_file(filename, mem, w, h, n)
    local formats = { [1] = 0, [2] = PNG_ALPHA, [3] = PNG_COLOR, [4] = PNG_COLOR + PNG_ALPHA }
    local img = ffi.new("kd_png_image")
    img.version, img.width, img.height, img.format = 1, w, h, formats[n]
    local size = ffi.new("size_t[1]")
    if png.png_image_write_to_memory(img, nil, size, 0, mem, 0, nil) == 0 then
        return false, ffi.string(img.message)
    end
    local out = ffi.new("uint8_t[?]", size[0])
    if png.png_image_write_to_memory(img, out, size, 0, mem, 0, nil) == 0 then
        return false, ffi.string(img.message)
    end
    local f = io.open(filename, "wb")
    if not f then
        return false, "could not open " .. filename
    end
    f:write(ffi.string(out, size[0]))
    f:close()
    return true
end

-- A box filter: each target pixel is the mean of the source pixels it
-- covers. Stands in for MuPDF's scaler.
local floor, max = math.floor, math.max
local function box_scale(src, w, h)
    local sw, sh = src:getWidth(), src:getHeight()
    local n = src:getBpp() / 8
    local dst = Blitbuffer.new(w, h, src:getType())
    local sp, dp = ffi.cast("uint8_t *", src.data), ffi.cast("uint8_t *", dst.data)
    local ss, ds = tonumber(src.stride), tonumber(dst.stride)
    local x0, x1 = ffi.new("int32_t[?]", w), ffi.new("int32_t[?]", w)
    for x = 0, w - 1 do
        local a = floor(x * sw / w)
        x0[x], x1[x] = a, max(a + 1, floor((x + 1) * sw / w))
    end
    local acc = ffi.new("uint32_t[4]")
    for y = 0, h - 1 do
        local y0 = floor(y * sh / h)
        local y1 = max(y0 + 1, floor((y + 1) * sh / h))
        local o = y * ds
        for x = 0, w - 1 do
            local a, b = x0[x], x1[x]
            acc[0], acc[1], acc[2], acc[3] = 0, 0, 0, 0
            for yy = y0, y1 - 1 do
                local i = yy * ss + a * n
                for _ = a, b - 1 do
                    for c = 0, n - 1 do
                        acc[c] = acc[c] + sp[i + c]
                    end
                    i = i + n
                end
            end
            local count = (y1 - y0) * (b - a)
            for c = 0, n - 1 do
                dp[o + c] = floor(acc[c] / count)
            end
            o = o + n
        end
    end
    return dst
end

-- The virtual clock: the harness's clock, which jumps over waits, moved on
-- by the real time spent working each time anything reads it, so the
-- panel model's updates run while the CPU works, as on the device.
local synced = real_clock()
local function virtual_clock()
    local now = real_clock()
    Env.clock = Env.clock + (now - synced)
    synced = now
    return Env.clock
end
local Time = require("ui/time")
Time.now = virtual_clock
Time.realtime = function() return 1762700000 + virtual_clock() end

local RenderImage = require("ui/renderimage")
local fake_decode = RenderImage.renderImageData
local ImageFiles = require("kobodraw.image_files")
RenderImage.renderImageData = function(self, data, size, ...)
    if png and data:sub(1, 8) == "\137PNG\r\n\26\n" then
        return png_decode(data)
    end
    local mime, _, w, h = ImageFiles.check(data)
    if mime == ImageFiles.JPEG then
        -- TurboJPEG gives the device a 24 bit buffer; here it is grey.
        local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB24)
        bb:fill(Blitbuffer.ColorRGB32(0x80, 0x80, 0x80, 0xFF))
        return bb
    end
    return fake_decode(self, data, size, ...)
end
RenderImage.scaleBlitBuffer = function(_, bb, w, h, free_orig)
    w, h = floor(w), floor(h)
    if bb:getWidth() == w and bb:getHeight() == h then
        return bb
    end
    local scaled = box_scale(bb, w, h)
    if free_orig ~= false then
        bb:free()
    end
    return scaled
end
if png then
    require("ffi/png").encodeToFile = png_encode_file
end

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local PictureBenchUI = require("kobodraw.picturebench_ui")
local Model = dofile(tests_dir .. "/panel_model.lua")

local function machine()
    local p = io.popen("uname -sm 2>/dev/null")
    local text = p and p:read("*l") or "unknown"
    if p then
        p:close()
    end
    return text
end

if opts.quick then
    local PictureBench = require("kobodraw.picturebench")
    PictureBench.COUNTS = { 0, 1 }
    PictureBench.MIXED = {}
end
PictureBenchUI.clock = virtual_clock
PictureBenchUI.measure_panel = false
-- A colour screen with colour on, as the Libra Colour's: coloured content
-- and pictures get the colour waveforms, GLRC16 and GCC16.
Env.Screen.isColorEnabled = function() return true end
if opts.pictures then
    PictureBenchUI.folder = function() return opts.pictures end
end
PictureBenchUI.header = {
    "",
    "SIMULATOR RUN (tests/bench_pictures.lua), not a Kobo. CPU times are those of this machine: " .. machine() .. ".",
    "  blitter: " .. (Env.libblitbuffer and "C (libblitbuffer.so built from KOReader's blitbuffer.c)" or "Lua"),
    png and "  PNG decode and encode: libpng through the FFI (the device decodes with MuPDF, encodes with lodepng)"
        or "  PNG: no libpng found, decode and encode are stand-ins: picture sizes and codec numbers mean nothing",
    "  scaled copies: a box filter in Lua standing in for MuPDF's scaler (same kind of work, not its code)",
    "  JPEG: neither encoded nor decoded, a grey stand-in: JPEG sizes and decode times mean nothing",
    "  display: the panel model of tests/panel_model.lua (Libra Colour update times, colour on, so pictures",
    "  get GLRC16 and GCC16 of about 0.65 s); the clock moves with the real work plus the modelled panel waits;",
    "  panel done: when the model's last update since the action ended; memory: this LuaJIT process's",
}

-- The panel model on each canvas the test opens, and the updates that
-- started over a running one (on the device: redrawn later with a slow
-- waveform).
local model
local collisions, examples = 0, {}
PictureBenchUI.on_session = function(event, session)
    if event == "open" then
        model = Model.attach(Env, session.canvas)
    elseif model then
        local bad = model:collisions()
        collisions = collisions + #bad
        for _, line in ipairs(bad) do
            if #examples < 10 then
                examples[#examples + 1] = session.id .. ": " .. line
            end
        end
        model:detach()
        model = nil
    end
end
-- When the panel model finished every update started since t0.
PictureBenchUI.panel_done = function(t0)
    if not model then
        return nil
    end
    local done
    for _, u in ipairs(model.updates) do
        if u.start >= t0 then
            done = math.max(done or 0, u.finish)
        end
    end
    return done
end
PictureBenchUI.footer = function()
    local lines = { string.format("display stand-in: %d updates started over a running one", collisions) }
    for _, line in ipairs(examples) do
        lines[#lines + 1] = "  " .. line
    end
    return "Simulator", lines
end

local plugin = KoboDraw:new{}
plugin:picture_test()
Env.tick()

-- Runs the UI loop: small steps of the clock, each followed by the real
-- time its work took, until the report shows.
synced = real_clock()
local STEP = 0.002
local from = #Env.widgets + 1
local started = real_clock()
local viewer
while not viewer do
    local top = Env.top()
    if top and top.kind == "confirm" and top.ok_text == "Start" then
        top.ok_callback()
        Env.UIManager:close(top)
    end
    Env.advance(STEP)
    virtual_clock()
    local list = Env.widgets_of("textviewer", from)
    if #list > 0 and Env.shown(list[#list]) then
        viewer = list[#list]
    end
    if real_clock() - started > 3600 then
        error("the picture speed test did not end in an hour")
    end
end

io.write(viewer.text, "\n")
if opts.out then
    local f = assert(io.open(opts.out, "w"))
    f:write(viewer.text, "\n")
    f:close()
end
for _, err in ipairs(Env.errors) do
    io.stderr:write("error: ", tostring(err), "\n")
end
io.stderr:write(string.format("ran %.0f s, %.0f s on the virtual clock (about the time on the device, CPU aside)\n",
    real_clock() - started, Env.clock - 1000))
-- The harness's data folder: the reports and nothing else of the owner's.
os.execute('rm -rf "' .. Env.data_dir .. '"')
