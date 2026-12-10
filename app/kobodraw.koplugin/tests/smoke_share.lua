--[[
Smoke test of Share by email: loads the real main.lua and canvas_widget.lua
over the stand-ins of tests/smoke_env.lua and sends through a scripted SMTP
server (tests/fake_smtp.lua) behind fake LuaSocket and LuaSec. PNGs are
written by tests/png_writer.lua, a real (uncompressed) PNG encoder, and
the received message is read back with Python's email package
(tests/check_mime.py).

Covers the three ways in (the side bar's Share, the selection's menu, a
long press in the notes list), pictures unlocked in the shared file, that
every dialog shows above the note and only the top widget is ever
pressed, that "Sending..." is painted before the picture is made and the
server is reached, the email settings panel when email is not set up,
Wi-Fi turned on first under a dialog that keeps the pen off the note (and
Cancel, and Wi-Fi that does not come on), failure messages (a refused
login, too large, an error while preparing), Send test email, that the
password shows nowhere, and the picture itself: bounds, scale and pixel
caps, drawing order, colour order on a screen that takes red, green, blue
and one that takes blue, green, red, and the PNG written without a copy of
the buffer. Run on its own:

  luajit tests/smoke_share.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_share.lua")

-- Real PNGs from here on. Each records what was on top when it was
-- written.
local PngWriter = require("png_writer")
local written = PngWriter.install(function(entry)
    local top = Env.top()
    entry.top_text = top and top.text
end)

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Excalidraw = require("kobodraw.excalidraw")
local FakeSmtp = require("fake_smtp")
local Share = require("kobodraw.share")
local SharePng = require("kobodraw.share_png")
local Smtp = require("kobodraw.smtp")
local codec = require("kobodraw.jsoncodec")
local ffi = require("ffi")

local plugin = KoboDraw:new{}
local shared = plugin.shared
local UIManager = Env.UIManager

-- The fake TLS layer checks nothing; any readable file stands in for the
-- CA bundle.
Smtp.CA_PATHS = { tests_dir .. "/png_writer.lua" }

local ACCOUNT = "tablet@example.com"
local PASSWORD = "Sentinel-App-Pw-7731"

local function set_email(values)
    local s = shared.settings
    local all = {
        email_server = "smtp.example.com", email_port = 465, email_security = "ssl",
        email_account = ACCOUNT, email_from = "", email_password = PASSWORD, email_to = "me@example.com",
    }
    for k, v in pairs(values or {}) do
        all[k] = v
    end
    for k, v in pairs(all) do
        s:set(k, v)
    end
end

-- A fake server that records what was on top and how often the screen
-- was painted when the tablet connected.
local function new_server(opts)
    opts = opts or {}
    opts.user = opts.user or ACCOUNT
    opts.password = opts.password or PASSWORD
    local server
    opts.on_connect = function()
        local top = Env.top()
        server.top_at_connect = top
        server.repaints_at_connect = UIManager.repaints
        local c = Canvas.current()
        server.pen_down_at_connect = c and c.pen.down or false
    end
    server = FakeSmtp.new(opts)
    shared.net = server.net
    return server
end

-- The button labelled `text` on the top widget, which is the only widget
-- ever pressed. A ConfirmBox's ok and cancel count as buttons.
local function press_top(text)
    local top = Env.top()
    assert(top, "nothing is shown")
    if top.kind == "confirm" then
        if (top.ok_text or "OK") == text then
            if top.ok_callback then top.ok_callback() end
            UIManager:close(top)
            Env.tick()
            return top
        elseif (top.cancel_text or "Cancel") == text then
            if top.cancel_callback then top.cancel_callback() end
            UIManager:close(top)
            Env.tick()
            return top
        end
    end
    for _, row in ipairs(top.buttons or {}) do
        for _, b in ipairs(row) do
            if b.text == text then
                b.callback()
                Env.tick()
                return top
            end
        end
    end
    local texts = {}
    for _, row in ipairs(top.buttons or {}) do
        for _, b in ipairs(row) do
            texts[#texts + 1] = b.text
        end
    end
    error("no button " .. text .. " on top (" .. tostring(top.kind) .. ": " .. table.concat(texts, ", ") .. ")", 2)
end

-- A tap outside the top dialog, as KOReader's ButtonDialog takes it
-- (onTapClose, onClose): its tap_close_callback, then it closes.
local function tap_outside_top()
    local top = Env.top()
    if top.tap_close_callback then
        top.tap_close_callback()
    end
    UIManager:close(top)
    Env.tick()
end

-- Fails unless the canvas lies under the top widget.
local function above_canvas(c, label)
    local stack = UIManager._window_stack
    local at
    for i, entry in ipairs(stack) do
        if entry.widget == c then
            at = i
        end
    end
    T.truthy(at and at < #stack, label .. ": not above the note")
end

local function write(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

local function read(path)
    local f = assert(io.open(path, "rb"))
    local data = f:read("*a")
    f:close()
    return data
end

-- Reads the received message with Python: its report and the bytes of
-- its attachments.
local function parse(message)
    local dir = os.tmpname()
    os.remove(dir)
    os.execute("mkdir -p '" .. dir .. "'")
    write(dir .. "/message.eml", message)
    local proc = io.popen("python3 -I '" .. tests_dir .. "/check_mime.py' '" .. dir .. "/message.eml' --dump '" .. dir .. "' 2>&1")
    local out = proc:read("*a")
    proc:close()
    local report = codec.decode(out)
    assert(type(report) == "table", "check_mime.py (needs python3) gave no report: " .. out)
    report.files = {}
    for i = 1, #report.attachments do
        report.files[i] = read(dir .. "/" .. i)
    end
    os.execute("rm -rf '" .. dir .. "'")
    return report
end

-- Nothing the plugin showed holds the password.
local function password_nowhere()
    for _, w in ipairs(Env.widgets) do
        for _, key in ipairs({ "text", "title", "description", "input", "typed" }) do
            local v = w[key]
            if type(v) == "string" and w.text_type ~= "password" then
                T.falsy(v:find(PASSWORD, 1, true), "the password shows in a " .. tostring(w.kind) .. " " .. key)
            end
        end
        for _, row in ipairs(w.buttons or {}) do
            for _, b in ipairs(row) do
                T.falsy(tostring(b.text):find(PASSWORD, 1, true), "the password shows on a button")
            end
        end
    end
end

-- Taps a side bar cell with a finger, opening the side bar first.
local function tap_side(c, id)
    if not c.state.side_open then
        c:on_button("side")
        Env.tick()
    end
    local r = c.toolbar:side_cell_rect(id)
    assert(r, "no side bar cell " .. id)
    Env.advance(0.5)
    c:onTouch()
    c:onTap(nil, { pos = { x = 30, y = r[2] + r[4] / 2 } })
    Env.tick()
end

local function pen_tap(x, y)
    Env.pen_down(x, y, 1000)
    Env.advance(0.05)
    Env.pen_up(x, y)
    Env.tick()
end

local function hold_select(c, x, y)
    Env.pen_down(x, y, 1000)
    Env.advance(0.7)
    Env.pen_up(x, y)
    Env.advance(1.5)
    T.truthy(c.selection, "the hold selected")
end

-- Checks a received share: the subject, the two attachments and their
-- contents. Returns the decoded document and PNG.
local function check_share(server, note, subject, element_count)
    T.truthy(server.message, "the server got a message")
    local r = parse(server.message)
    T.same(r.defects, {})
    T.eq(r.subject, subject)
    T.eq(r.from, ACCOUNT)
    local base = Share.mail_name(note.name)
    T.eq(#r.attachments, 2)
    T.eq(r.attachments[1].filename, base .. ".png")
    T.eq(r.attachments[1].content_type, "image/png")
    T.eq(r.attachments[2].filename, base .. ".excalidraw")
    T.eq(r.attachments[2].content_type, "application/vnd.excalidraw+json")
    T.truthy(r.body:find("sent from Draw on the Kobo", 1, true), r.body)
    local png = PngWriter.decode(r.files[1])
    T.truthy(png.w > 0 and png.h > 0)
    T.eq(r.files[1], written[#written].png, "the PNG is the one rendered")
    local doc = codec.decode(r.files[2])
    T.eq(doc.type, "excalidraw")
    T.eq(doc.source, "kobo-draw")
    T.eq(doc.kobodraw, nil)
    T.eq(#doc.elements, element_count)
    return doc, png
end

T.case("Share on the side bar sends the whole note with its latest strokes", function()
    set_email()
    Env.NetworkMgr.wifi = true
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    Env.stroke({ 150, 300, 190, 320, 230, 340 })
    Env.stroke({ 300, 400, 340, 420, 380, 400 })
    -- A name in other scripts goes into the subject and the file names
    -- as it is.
    c.note.name = "Caf\195\169 \232\138\177\229\155\173"
    T.eq(Share.mail_name(c.note.name), c.note.name)
    local server = new_server()
    tap_side(c, "share")
    local dialog = Env.top()
    T.eq(dialog.kind, "input")
    T.eq(dialog.title, "Share by email")
    T.eq(dialog.input, "me@example.com")
    T.truthy(dialog.modal, "the dialog is modal")
    above_canvas(c, "the To dialog")
    dialog.typed = "me@example.com, you@example.org"
    local repaints = UIManager.repaints
    local pngs = #written
    press_top("Send")
    -- "Sending..." was on top and painted before the picture was made and
    -- before the server was reached.
    T.eq(#written, pngs + 1, "one picture made")
    T.eq(written[#written].top_text, "Sending to me@example.com, you@example.org…")
    T.truthy(server.top_at_connect and server.top_at_connect.text == "Sending to me@example.com, you@example.org…")
    T.truthy(server.repaints_at_connect > repaints, "the message was painted first")
    T.same(server.rcpts, { "me@example.com", "you@example.org" })
    check_share(server, c.note, c.note.name, 2)
    local result = Env.top()
    T.eq(result.kind, "info")
    T.eq(result.text, "Sent to me@example.com, you@example.org.")
    above_canvas(c, "the result")
    -- The address typed was for this email only.
    T.eq(shared.settings:get("email_to"), "me@example.com")
    Env.advance(5)
    T.eq(Env.top(), c, "the result went away by itself")
    password_nowhere()
    Env.check_errors()
end)

T.case("Share by email in the selection's menu sends only the selection", function()
    local c = Canvas.current()
    local server = new_server()
    hold_select(c, 190, 320)
    local b = { c:selection_button() }
    pen_tap(b[1] + b[3] / 2, b[2] + b[4] / 2)
    local menu = Env.top()
    T.eq(menu.kind, "buttons")
    T.truthy(menu.modal)
    T.eq(menu.buttons[1][1].text, "Send to computer")
    T.eq(menu.buttons[2][1].text, "Share by email")
    press_top("Share by email")
    T.eq(Env.top().kind, "input")
    T.eq(Env.top().title, "Share the selection by email")
    above_canvas(c, "the To dialog of a selection")
    press_top("Send")
    local doc = check_share(server, c.note, c.note.name .. " (selection)", 1)
    T.eq(doc.elements[1].id, c.selection:elements()[1].id)
    T.truthy(c.selection, "the selection stays")
    UIManager:close(Env.top())
    Env.tick()
    c:deselect()
    Env.check_errors()
end)

T.case("a lasso selection shares too", function()
    local c = Canvas.current()
    local server = new_server()
    c:on_button("select")
    Env.stroke({ 120, 280, 260, 280, 260, 360, 120, 360, 120, 280 })
    T.truthy(c.selection, "the lasso selected")
    c:on_button("pen")
    local b = { c:selection_button() }
    pen_tap(b[1] + b[3] / 2, b[2] + b[4] / 2)
    press_top("Share by email")
    press_top("Send")
    check_share(server, c.note, c.note.name .. " (selection)", #c.selection:elements())
    UIManager:close(Env.top())
    Env.tick()
    c:deselect()
    Env.check_errors()
end)

T.case("a lassoed picture is shared unlocked; the note keeps it locked", function()
    local c = Canvas.current()
    local server = new_server()
    local Blitbuffer = Env.Blitbuffer
    local bb = Blitbuffer.new(40, 30, Blitbuffer.TYPE_BBRGB32)
    bb:fill(Blitbuffer.ColorRGB32(0x30, 0x60, 0x90, 0xFF))
    local x1, y1 = c.view:to_canvas(400, 500)
    local x2, y2 = c.view:to_canvas(500, 575)
    local pic = assert(c:add_image_bb(bb, { box = { x1, y1, x2, y2 } }))
    bb:free()
    Env.advance(2)
    c:on_button("select")
    Env.stroke({ 390, 490, 510, 490, 510, 585, 390, 585, 390, 490 })
    c:on_button("pen")
    T.truthy(c.selection, "the lasso selected")
    T.eq(c.selection:elements()[1], c.note.by_id[pic.id])
    local b = { c:selection_button() }
    pen_tap(b[1] + b[3] / 2, b[2] + b[4] / 2)
    press_top("Share by email")
    press_top("Send")
    local doc = check_share(server, c.note, c.note.name .. " (selection)", 1)
    T.eq(doc.elements[1].type, "image")
    T.eq(doc.elements[1].locked, false, "unlocked in the shared file")
    T.truthy(doc.files[pic.fileId], "with its bytes")
    T.eq(c.note.by_id[pic.id].locked, true, "locked in the note")
    UIManager:close(Env.top())
    Env.tick()
    c:deselect()
    Env.check_errors()
end)

T.case("a long press in the notes list shares the stored note", function()
    local c = Canvas.current()
    local note_name, count = c.note.name, #c.note.elements
    local server = new_server()
    tap_side(c, "notes")
    T.falsy(Canvas.current(), "the note closed for the list")
    Env.hold_item(note_name)
    local actions = Env.top()
    T.eq(actions.kind, "buttons")
    press_top("Share by email")
    T.eq(Env.top().kind, "input")
    press_top("Send")
    local stored = shared.store:load(shared.settings:get("last_note"))
    check_share(server, stored, note_name, count)
    T.eq(Env.top().text, "Sent to me@example.com.")
    UIManager:close(Env.top())
    Env.tick()
    Env.check_errors()
end)

T.case("without email set up the settings open above the note, the password masked", function()
    set_email({ email_server = "", email_password = "" })
    plugin:open_last()
    Env.tick()
    local c = Canvas.current()
    local server = new_server()
    tap_side(c, "share")
    local ask = Env.top()
    T.eq(ask.kind, "confirm")
    T.truthy(ask.text:find("not set up", 1, true), ask.text)
    above_canvas(c, "the question")
    press_top("Email settings")
    local panel = Env.top()
    T.eq(panel.kind, "buttons")
    T.eq(panel.title, "Email settings")
    T.truthy(panel.modal)
    press_top("Mail server: not set")
    local input = Env.top()
    T.eq(input.kind, "input")
    T.truthy(input.modal)
    input.typed = "  smtp.example.com "
    press_top("Save")
    T.eq(shared.settings:get("email_server"), "smtp.example.com")
    T.eq(Env.top().title, "Email settings", "back at the panel")
    press_top("Port: 465")
    Env.top().typed = "99999"
    press_top("Save")
    T.eq(Env.top().kind, "info", "a port out of range is refused")
    UIManager:close(Env.top())
    Env.tick()
    Env.top().typed = "587"
    press_top("Save")
    T.eq(shared.settings:get("email_port"), 587)
    press_top("Security: SSL/TLS (usually port 465)")
    press_top("STARTTLS (usually port 587)")
    T.eq(shared.settings:get("email_security"), "starttls")
    -- A tap outside the choice brings the panel back once, unchanged.
    press_top("Security: STARTTLS (usually port 587)")
    T.eq(Env.top().title, "Security")
    tap_outside_top()
    T.eq(Env.top().title, "Email settings", "back at the panel after a tap outside")
    local panels = 0
    for _, entry in ipairs(UIManager._window_stack) do
        if entry.widget.title == "Email settings" then
            panels = panels + 1
        end
    end
    T.eq(panels, 1, "one panel")
    T.eq(shared.settings:get("email_security"), "starttls")
    press_top("App password: not set")
    local pw = Env.top()
    T.eq(pw.text_type, "password")
    T.eq(pw.input, "")
    T.truthy(pw.description:find("Spaces are left out.", 1, true), pw.description)
    -- Typed in groups with spaces, as Google shows it: stored without.
    pw.typed = " " .. PASSWORD:sub(1, 8) .. " " .. PASSWORD:sub(9, 12) .. "  " .. PASSWORD:sub(13) .. " "
    press_top("Save")
    T.eq(shared.settings:get("email_password"), PASSWORD)
    -- The panel says only that a password is set, and an empty Save keeps it.
    press_top("App password: set")
    T.eq(Env.top().input, "", "the stored password is not put into the dialog")
    Env.top().typed = "   "
    press_top("Save")
    T.eq(shared.settings:get("email_password"), PASSWORD, "spaces alone keep it too")
    press_top("Close")
    T.eq(Env.top(), c)
    T.eq(server.connected_to, nil, "nothing was sent")
    set_email({ email_port = 587, email_security = "starttls" })
    password_nowhere()
    Env.check_errors()
end)

-- KOReader's turnOnWifiAndWaitForConnection as it goes on a Kobo: it
-- shows "Connecting to Wi-Fi…", an info message the canvas lets the pen
-- close, returns it, and calls back once connected. up() brings Wi-Fi up.
local function koreader_wifi()
    local InfoMessage = require("ui/widget/infomessage")
    local wifi = { asked = 0 }
    function Env.NetworkMgr.turnOnWifiAndWaitForConnection(_, fn)
        wifi.asked = wifi.asked + 1
        wifi.fn = fn
        wifi.info = InfoMessage:new{ text = "Connecting to Wi-Fi…" }
        UIManager:show(wifi.info)
        return wifi.info
    end
    function wifi.up()
        Env.NetworkMgr.wifi = true
        UIManager:close(wifi.info)
        wifi.fn()
        Env.tick()
    end
    return wifi
end

T.case("with Wi-Fi off a dialog waits above the note; the pen neither draws nor sends meanwhile", function()
    local c = Canvas.current()
    local server = new_server({ ext = { "AUTH LOGIN" } })
    Env.NetworkMgr.wifi = false
    local wifi = koreader_wifi()
    local count = #c.note.elements
    tap_side(c, "share")
    press_top("Send")
    T.eq(wifi.asked, 1)
    T.eq(Env.top(), wifi.info, "KOReader's message on top")
    local stack = UIManager._window_stack
    local waiting = stack[#stack - 1].widget
    T.eq(waiting.kind, "buttons")
    T.eq(waiting.title, "Waiting for Wi-Fi to send to me@example.com…")
    T.truthy(waiting.modal, "the waiting dialog is modal")
    T.eq(waiting.dismissable, false, "only Cancel closes it")
    above_canvas(c, "the waiting dialog")
    -- The pen closes KOReader's message, which the canvas takes for a
    -- toast, and nothing else.
    pen_tap(300, 600)
    T.eq(Env.top(), waiting, "the pen closed only KOReader's message")
    -- A stroke now goes to the dialog: nothing is drawn and the dialog stays.
    Env.stroke({ 150, 500, 200, 520, 250, 540 })
    T.eq(#c.note.elements, count, "nothing drawn while waiting")
    T.eq(Env.top(), waiting)
    T.eq(server.connected_to, nil, "nothing before Wi-Fi is on")
    -- Wi-Fi comes up while the pen touches the screen: the canvas does not
    -- have the pen, so no stroke is going on while the email goes.
    Env.pen_down(300, 600, 1000)
    T.falsy(c.pen.down)
    wifi.up()
    T.truthy(server.message, "sent once connected")
    T.eq(server.pen_down_at_connect, false, "no stroke going on while sending")
    T.eq(server.connected_to.port, 587)
    T.falsy(Env.shown(waiting), "the waiting dialog closed")
    T.eq(Env.top().text, "Sent to me@example.com.")
    Env.pen_up(300, 600)
    Env.tick()
    T.eq(#c.note.elements, count)
    UIManager:close(Env.top())
    Env.tick()
    Env.check_errors()
end)

T.case("Cancel while waiting for Wi-Fi sends nothing, also when Wi-Fi comes up later", function()
    local c = Canvas.current()
    local server = new_server()
    Env.NetworkMgr.wifi = false
    local wifi = koreader_wifi()
    tap_side(c, "share")
    press_top("Send")
    pen_tap(300, 600)
    T.eq(Env.top().title, "Waiting for Wi-Fi to send to me@example.com…")
    press_top("Cancel")
    T.eq(Env.top(), c)
    wifi.up()
    T.eq(server.connected_to, nil, "nothing sent after Cancel")
    T.eq(Env.top(), c, "and nothing shown")
    Env.check_errors()
end)

T.case("Wi-Fi that does not come on: KOReader's own message, ours only when it said nothing", function()
    local c = Canvas.current()
    local InfoMessage = require("ui/widget/infomessage")
    local server = new_server()
    local function waiting_shown()
        for _, entry in ipairs(UIManager._window_stack) do
            if entry.widget.title and entry.widget.title:find("Waiting for Wi-Fi", 1, true) then
                return true
            end
        end
        return false
    end
    -- Another attempt still going on: KOReader drops this one silently.
    Env.NetworkMgr.wifi = false
    function Env.NetworkMgr.turnOnWifiAndWaitForConnection() return nil end
    tap_side(c, "share")
    press_top("Send")
    T.falsy(waiting_shown())
    T.eq(Env.top().text, "Wi-Fi is still connecting from an earlier request, so nothing was sent. Try again in a moment.")
    UIManager:close(Env.top())
    Env.tick()
    -- A failure KOReader explained: its message alone.
    local said
    function Env.NetworkMgr.turnOnWifiAndWaitForConnection()
        said = InfoMessage:new{ text = "No known networks found." }
        UIManager:show(said)
        return false
    end
    tap_side(c, "share")
    press_top("Send")
    T.falsy(waiting_shown())
    T.eq(Env.top(), said, "KOReader's message is on top")
    for _, entry in ipairs(UIManager._window_stack) do
        T.falsy(entry.widget.text and entry.widget.text:find("Wi-Fi did not connect", 1, true), "a second message")
    end
    UIManager:close(said)
    Env.tick()
    -- A failure without a word from KOReader: ours.
    function Env.NetworkMgr.turnOnWifiAndWaitForConnection() return false end
    tap_side(c, "share")
    press_top("Send")
    T.falsy(waiting_shown())
    T.truthy(Env.top().text:find("Wi-Fi did not connect", 1, true))
    T.eq(server.connected_to, nil)
    UIManager:close(Env.top())
    Env.tick()
    Env.NetworkMgr.wifi = true
    Env.check_errors()
end)

T.case("a wrong address keeps the dialog, a refused login says what is wrong", function()
    local c = Canvas.current()
    local server = new_server({ password = "something else" })
    tap_side(c, "share")
    local dialog = Env.top()
    dialog.typed = "me@example.com, bob"
    press_top("Send")
    T.eq(Env.top().text, "bob is not an email address.")
    UIManager:close(Env.top())
    Env.tick()
    T.eq(Env.top(), dialog, "the dialog stays for a fix")
    dialog.typed = "me@example.com"
    press_top("Send")
    local msg = Env.top()
    T.eq(msg.kind, "info")
    T.truthy(msg.text:find("did not accept the account and app password", 1, true), msg.text)
    T.eq(msg.timeout, nil, "a failure stays until tapped")
    T.eq(server.message, nil)
    UIManager:close(msg)
    Env.tick()
    password_nowhere()
    Env.check_errors()
end)

T.case("too large is refused before connecting, an error still ends with a message", function()
    local c = Canvas.current()
    local MailMime = require("kobodraw.mail_mime")
    local server = new_server()
    local limit = MailMime.MAX_BYTES
    MailMime.MAX_BYTES = 1000
    tap_side(c, "share")
    press_top("Send")
    MailMime.MAX_BYTES = limit
    T.truthy(Env.top().text:find("more than mail servers take", 1, true), Env.top().text)
    T.eq(server.connected_to, nil, "not connected")
    UIManager:close(Env.top())
    Env.tick()
    local render = SharePng.render
    SharePng.render = function() error("out of memory") end
    tap_side(c, "share")
    press_top("Send")
    SharePng.render = render
    local msg = Env.top()
    T.eq(msg.kind, "info")
    T.truthy(msg.text:find("Sending failed:", 1, true) and msg.text:find("out of memory", 1, true), msg.text)
    for _, entry in ipairs(UIManager._window_stack) do
        T.falsy(entry.widget.text and entry.widget.text:find("Sending to", 1, true), "the Sending message stayed")
    end
    UIManager:close(msg)
    Env.tick()
    T.eq(Env.top(), c)
    -- The error was logged.
    T.eq(#Env.errors, 1)
    T.truthy(Env.errors[1]:find("out of memory", 1, true))
    Env.errors = {}
    Env.check_errors()
end)

T.case("Send test email in the Draw menu sends a short email to Send to", function()
    local server = new_server({ ext = { "AUTH PLAIN" } })
    local items = plugin:email_menu()
    local texts = {}
    local test
    for _, item in ipairs(items) do
        local text = item.text or item.text_func()
        texts[#texts + 1] = text
        if text == "Send test email" then
            test = item
        end
        T.falsy(text:find(PASSWORD, 1, true), "the menu shows the password")
    end
    T.truthy(table.concat(texts, "|"):find("App password: set", 1, true), table.concat(texts, "|"))
    test.callback()
    Env.tick()
    local r = parse(server.message)
    T.eq(r.subject, "Test from Draw on the Kobo")
    T.eq(#r.attachments, 0)
    T.same(r.to, { "me@example.com" })
    T.eq(Env.top().text, "Test email sent to me@example.com. Check that it arrived.")
    UIManager:close(Env.top())
    Env.tick()
    -- The Email entry sits in the settings menu.
    T.truthy(Env.settings_item(plugin, "Email").sub_item_table_func)
    Env.check_errors()
end)

-- A note with a red rectangle under a blue one, overlapping, and a
-- picture, for the picture checks.
local function colour_note()
    local note = shared.store:create(os.time())
    local red = Excalidraw.box("red", "rectangle", "#ff0000", 1, 0, 0, 100, 60, 1, 0)
    red.backgroundColor = "#ff0000"
    red.fillStyle = "solid"
    local blue = Excalidraw.box("blue", "rectangle", "#0000ff", 1, 50, 30, 150, 90, 2, 0)
    blue.backgroundColor = "#0000ff"
    blue.fillStyle = "solid"
    local file_id = string.rep("ab", 20)
    local png_bytes = PngWriter.encode(ffi.new("uint8_t[16]"), 2, 2, 4)
    assert(shared.store:write_file(note.id, file_id, png_bytes))
    local pic = Excalidraw.image("pic", file_id, 0, 120, 40, 40, 3, 0)
    note.elements = { red, blue, pic }
    note:reindex()
    return note
end

T.case("pictures too large for an email are refused before they are read or drawn", function()
    local MailMime = require("kobodraw.mail_mime")
    local server = new_server()
    local note = colour_note()
    assert(shared.store:save(note))
    local least = Share.pictures_mail_size(Share.elements(note, nil),
        function(file_id) return shared.store:file_size(note.id, file_id) end)
    T.truthy(least > 0)
    local limit = MailMime.MAX_BYTES
    MailMime.MAX_BYTES = least - 1
    local reads, pngs = 0, #written
    local read_file = shared.store.read_file
    shared.store.read_file = function(...)
        reads = reads + 1
        return read_file(...)
    end
    plugin:share_stored(note.id)
    Env.tick()
    press_top("Send")
    MailMime.MAX_BYTES = limit
    shared.store.read_file = nil
    T.truthy(Env.top().text:find("more than mail servers take", 1, true), Env.top().text)
    T.eq(reads, 0, "no picture read")
    T.eq(#written, pngs, "nothing drawn")
    T.eq(server.connected_to, nil, "not connected")
    UIManager:close(Env.top())
    Env.tick()
    Env.check_errors()
end)

T.case("the picture: bounds, drawing order and colour order with RGB and BGR screens", function()
    local RenderImage = require("ui/renderimage")
    local decode = RenderImage.renderImageData
    local bgr = false
    -- KOReader decodes pictures in the screen's order: a red picture is
    -- blue, green, red in memory on a BGR screen.
    RenderImage.renderImageData = function()
        local bb = Env.Blitbuffer.new(2, 2, Env.Blitbuffer.TYPE_BBRGB32)
        -- Bytes written straight: the stand-in screen has colour off, so
        -- fill would make them grey.
        local p = ffi.cast("uint8_t *", bb.data)
        for i = 0, 3 do
            p[i * 4], p[i * 4 + 1], p[i * 4 + 2], p[i * 4 + 3] = bgr and 0 or 255, 0, bgr and 255 or 0, 255
        end
        return bb
    end
    local note = colour_note()
    for _, mode in ipairs({ false, true }) do
        bgr = mode
        Env.Device.hasBGRFrameBuffer = function() return mode end
        local data, layout = SharePng.render({
            elements = Share.elements(note, nil),
            width_multiplier = 2,
            pen_multiplier = 4.25,
            file_path = function(file_id) return shared.store:file_path(note.id, file_id) end,
            dir = shared.store.dir,
        })
        T.truthy(data, "rendered")
        local png = PngWriter.decode(data)
        local label = mode and "BGR screen" or "RGB screen"
        -- The box is -1..150.5 by -0.5..161 (half a stroke width around
        -- the shapes, one around the picture), with a margin of 20.
        T.eq(layout.scale, 1)
        T.eq(png.w, 192, label)
        T.eq(png.h, 202, label)
        local function at(cx, cy)
            local r, g, b = png.pixel(math.floor(cx - layout.x), math.floor(cy - layout.y))
            return string.format("%d,%d,%d", r, g, b)
        end
        T.eq(at(20, 20), "255,0,0", label .. ": red fill is red")
        T.eq(at(120, 70), "0,0,255", label .. ": blue fill is blue")
        T.eq(at(75, 45), "0,0,255", label .. ": the later element is on top")
        T.eq(at(20, 140), "255,0,0", label .. ": the picture is red")
        T.eq(at(-15, -15), "255,255,255", label .. ": white margin")
    end
    Env.Device.hasBGRFrameBuffer = function() return false end
    RenderImage.renderImageData = decode
    -- A large note is drawn smaller: long side at most 4096 pixels.
    local wide = Excalidraw.box("wide", "rectangle", "#000000", 1, 0, 0, 20000, 100, 4, 0)
    local data, layout = SharePng.render({
        elements = { wide }, dir = shared.store.dir,
        file_path = function() return nil end,
    })
    T.truthy(data)
    T.truthy(layout.scale < 1)
    T.eq(layout.w, 4096)
    T.eq(PngWriter.decode(data).w, 4096)
    T.truthy(layout.w * layout.h <= Share.MAX_PIXELS)
    -- A large square is held to 4 million pixels.
    local square = Excalidraw.box("square", "rectangle", "#000000", 1, 0, 0, 3000, 3000, 5, 0)
    data, layout = SharePng.render({ elements = { square }, dir = shared.store.dir, file_path = function() return nil end })
    T.truthy(data)
    T.truthy(layout.w * layout.h <= 4000000 and layout.w * layout.h > 3960000, layout.w .. "x" .. layout.h)
    -- The 32 bit buffer goes to the PNG encoder as it is: one buffer, no
    -- copy. Another buffer type goes through writePNG, which copies it.
    local new_bb = Env.Blitbuffer.new
    local buffers = 0
    Env.Blitbuffer.new = function(...)
        buffers = buffers + 1
        return new_bb(...)
    end
    local before = #written
    data = SharePng.render({ elements = { wide }, dir = shared.store.dir, file_path = function() return nil end })
    T.truthy(data)
    T.eq(buffers, 1, "only the picture's own buffer")
    T.eq(written[#written].n, 4)
    T.eq(#written, before + 1)
    buffers = 0
    data = SharePng.render({ elements = { wide }, dir = shared.store.dir, file_path = function() return nil end,
        bb_type = Env.Blitbuffer.TYPE_BB8 })
    Env.Blitbuffer.new = new_bb
    T.truthy(data)
    T.eq(buffers, 2, "writePNG's copy for an 8 bit buffer")
    T.eq(written[#written].n, 1)
    -- Nothing is left in the notes folder.
    local p = io.popen('ls -a "' .. shared.store.dir .. '"')
    local listing = p:read("*a")
    p:close()
    T.falsy(listing:find(".share-", 1, true), "the picture file was removed")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
