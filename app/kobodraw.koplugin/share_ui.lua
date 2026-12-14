--[[
Share by email: sends a note, or the selection of an open note, as one
email with two attachments, a PNG picture and an Excalidraw file, straight
to a mail server (no hub involved). Also Send test email and the email
settings, as a panel that opens over a note and as the Email entries of
the Draw menu.

The steps: check that email is set up (else offer the settings), ask for
the recipients (the To field starts with Send to; a change is for this
email only), make sure Wi-Fi is on, show "Sending..." and paint it, then
make the picture, the document and the message and send them, blocking,
every network step with a timeout (smtp.lua), and say how it went.

Every dialog is modal, so it shows above the canvas, which is modal too.
The canvas opens the flow through open_koreader_ui, so whatever KOReader
shows on the way (the Wi-Fi messages and lists) shows above it as well.

The app password is only ever read to hand it to Smtp.send. It is never
shown (the settings say only whether it is set), logged or put into a
message.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local MailMime = require("kobodraw.mail_mime")
local Messages = require("kobodraw.messages")
local Settings = require("kobodraw.settings")
local Share = require("kobodraw.share")
local SharePng = require("kobodraw.share_png")
local Smtp = require("kobodraw.smtp")

local ShareUI = {}

-- Seconds the message that an email went out stays.
ShareUI.SENT_TIMEOUT = 4

ShareUI.SECURITY = {
    { "ssl", _("SSL/TLS (usually port 465)") },
    { "starttls", _("STARTTLS (usually port 587)") },
}

-- The email settings in the order the menus show them.
ShareUI.FIELDS = {
    { key = "email_server", label = _("Mail server"), hint = "smtp.gmail.com" },
    { key = "email_port", label = _("Port"), numeric = true },
    { key = "email_security", label = _("Security"), choices = ShareUI.SECURITY },
    { key = "email_account", label = _("Account"), hint = "name@gmail.com",
        help = _("The account to log in with, for Gmail the full address.") },
    { key = "email_from", label = _("From address"), hint = "name@gmail.com", empty = _("the account"),
        help = _("The sender of the emails. Leave empty to send from the account.") },
    { key = "email_password", label = _("App password"), password = true },
    { key = "email_to", label = _("Send to"), hint = "name@example.com",
        help = _("Where shared notes go unless you type another address when sharing. Separate several addresses with commas.") },
}

-- Shows a message, for `timeout` seconds or until tapped.
function ShareUI.tell(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end
local tell = ShareUI.tell

-- Shows a message and paints it at once, since the screen waits right
-- after. Returns it, for closing.
function ShareUI.show_now(text)
    local info = InfoMessage:new{ text = text }
    UIManager:show(info)
    UIManager:forceRePaint()
    return info
end
local show_now = ShareUI.show_now

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- The menu text of a setting: its value, or for the password only
-- whether one is set.
function ShareUI.field_text(settings, field)
    local value = settings:get(field.key)
    if field.password then
        return T("%1: %2", field.label, (value ~= nil and value ~= "") and _("set") or _("not set"))
    end
    if field.choices then
        for __, c in ipairs(field.choices) do
            if c[1] == value then
                return T("%1: %2", field.label, c[2])
            end
        end
    end
    if value == nil or value == "" then
        value = field.empty or _("not set")
    end
    return T("%1: %2", field.label, tostring(value))
end

-- The port as a number from 1 to 65535, or nil (Settings.NUMBERS).
local function valid_port(value)
    return Settings.number("email_port", value)
end

-- Edits one setting in a dialog. after() runs when the dialog closes,
-- saved or not.
function ShareUI.edit_field(settings, field, after)
    if field.choices then
        -- after() runs once, whichever way the dialog closes: a choice,
        -- Cancel, or a tap outside it (tap_close_callback).
        local done = false
        local function finish()
            if not done then
                done = true
                if after then
                    after()
                end
            end
        end
        local dialog
        local buttons = {}
        for __, c in ipairs(field.choices) do
            buttons[#buttons + 1] = { {
                text = settings:get(field.key) == c[1] and T(_("%1 (in use)"), c[2]) or c[2],
                callback = function()
                    UIManager:close(dialog)
                    settings:set(field.key, c[1])
                    finish()
                end,
            } }
        end
        buttons[#buttons + 1] = { {
            text = _("Cancel"),
            callback = function()
                UIManager:close(dialog)
                finish()
            end,
        } }
        dialog = ButtonDialog:new{
            title = field.label,
            title_align = "center",
            modal = true,
            buttons = buttons,
            tap_close_callback = finish,
        }
        UIManager:show(dialog)
        return
    end
    after = after or function() end
    local dialog
    local function close()
        UIManager:close(dialog)
        after()
    end
    local row = { { text = _("Cancel"), id = "close", callback = close } }
    local description = field.help
    local input = settings:get(field.key)
    if field.password then
        -- The stored password is never put into the dialog.
        input = ""
        local set = (settings:get(field.key) or "") ~= ""
        description = set
            and _("An app password is stored. Type a new one to replace it, or tap Remove. Spaces are left out. It is stored on this tablet in KOReader's settings.")
            or _("Type the app password the mail service made for this tablet (for Gmail 16 letters). Spaces are left out. It is stored on this tablet in KOReader's settings.")
        if set then
            row[#row + 1] = {
                text = _("Remove"),
                callback = function()
                    settings:set(field.key, "")
                    close()
                end,
            }
        end
    end
    row[#row + 1] = {
        text = _("Save"),
        is_enter_default = true,
        callback = function()
            local value = dialog:getInputText()
            if field.password then
                -- Google shows app passwords in groups of four with spaces;
                -- no app password has spaces, so they are left out. An
                -- empty Save keeps the stored password.
                value = value:gsub("%s", "")
                if value ~= "" then
                    settings:set(field.key, value)
                end
                close()
                return
            end
            value = trim(value)
            if field.numeric then
                local port = valid_port(value)
                if not port then
                    tell(_("The port is a number from 1 to 65535: 465 for SSL/TLS, 587 for STARTTLS."))
                    return
                end
                value = port
            end
            settings:set(field.key, value)
            close()
        end,
    }
    dialog = InputDialog:new{
        title = field.label,
        input = input ~= nil and tostring(input) or "",
        input_hint = field.hint,
        input_type = field.numeric and "number" or nil,
        text_type = field.password and "password" or nil,
        description = description,
        modal = true,
        buttons = { row },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- True when everything needed to send is set: mail server, port,
-- security, account and password.
function ShareUI.ready(settings)
    return trim(settings:get("email_server")) ~= ""
        and valid_port(settings:get("email_port")) ~= nil
        and (settings:get("email_security") == "ssl" or settings:get("email_security") == "starttls")
        and trim(settings:get("email_account")) ~= ""
        and (settings:get("email_password") or "") ~= ""
end

-- The sender address: From address, or the account when it is empty.
function ShareUI.from_address(settings)
    local from = trim(settings:get("email_from"))
    if from == "" then
        from = trim(settings:get("email_account"))
    end
    return from
end

-- The email settings as a panel over whatever is open: one button per
-- setting, then Send test email and Close. Editing a setting comes back
-- to the panel.
function ShareUI.settings_panel(ctx)
    local panel
    local function reopen()
        ShareUI.settings_panel(ctx)
    end
    local buttons = {}
    for __, field in ipairs(ShareUI.FIELDS) do
        buttons[#buttons + 1] = { {
            text = ShareUI.field_text(ctx.settings, field),
            align = "left",
            callback = function()
                UIManager:close(panel)
                ShareUI.edit_field(ctx.settings, field, reopen)
            end,
        } }
    end
    buttons[#buttons + 1] = {
        {
            text = _("Send test email"),
            callback = function()
                UIManager:close(panel)
                ShareUI.send_test(ctx)
            end,
        },
        {
            text = _("Close"),
            callback = function() UIManager:close(panel) end,
        },
    }
    panel = ButtonDialog:new{ title = _("Email settings"), title_align = "center", modal = true, buttons = buttons }
    UIManager:show(panel)
    return panel
end

-- Says that email is not set up and offers the settings panel.
function ShareUI.offer_settings(ctx)
    UIManager:show(ConfirmBox:new{
        text = Messages.email_not_set_up(),
        ok_text = _("Email settings"),
        ok_callback = function() ShareUI.settings_panel(ctx) end,
    })
end

-- Runs fn once Wi-Fi is connected. When it is off, a dialog that says
-- `text` with Cancel stays while KOReader turns Wi-Fi on, and fn runs only
-- if that dialog is still there when Wi-Fi is up; after Cancel nothing
-- happens. KOReader's own "Connecting to Wi-Fi" message is one the canvas
-- lets the pen close, so the dialog under it is what keeps the pen off the
-- note while it waits: the sending must not start in the middle of a
-- stroke. The dialog has no tap-outside close; only Cancel cancels.
-- KOReader can also end its attempt without calling back: it gives up
-- after about 45 s with its own error, or its list of networks is closed.
-- Its NetworkMgr.pending_connection turns false then, so a check each
-- second while the dialog waits closes it too: fn runs if Wi-Fi is up
-- after all. (A KOReader without that flag leaves the dialog to Cancel.)
-- `failed` (optional) holds the texts for Wi-Fi that does not come on
-- (no_wifi) and for KOReader still busy connecting (busy); the email's
-- when nil.
function ShareUI.when_connected(text, fn, failed)
    failed = failed or {}
    if NetworkMgr:isConnected() then
        fn()
        return
    end
    local waiting
    local state = "waiting"
    waiting = ButtonDialog:new{
        title = text,
        title_align = "center",
        modal = true,
        dismissable = false,
        buttons = { { {
            text = _("Cancel"),
            callback = function()
                state = "cancelled"
                UIManager:close(waiting)
            end,
        } } },
    }
    UIManager:show(waiting)
    local function connected()
        if state ~= "waiting" or not UIManager:isWidgetShown(waiting) then
            return
        end
        state = "done"
        UIManager:close(waiting)
        fn()
    end
    -- Closes the dialog for Wi-Fi that did not come on. KOReader usually
    -- said why already in a message over it (one other than its own
    -- "Connecting" message `info`); a second message would only stack on
    -- top of it.
    local function not_connected(info)
        state = "done"
        local top = UIManager:getTopmostVisibleWidget()
        UIManager:close(waiting)
        if top == waiting or (info and top == info) then
            tell(failed.no_wifi or Messages.email_no_wifi())
        end
    end
    local status = NetworkMgr:turnOnWifiAndWaitForConnection(connected)
    if state ~= "waiting" then
        -- Wi-Fi was up after all and fn already ran.
        return
    end
    if status == false then
        not_connected()
    elseif status == nil then
        -- Another connection attempt is still going on; KOReader drops
        -- this one.
        state = "done"
        UIManager:close(waiting)
        tell(failed.busy or Messages.email_wifi_busy())
    else
        local function check()
            if state ~= "waiting" or not UIManager:isWidgetShown(waiting) then
                return
            end
            if NetworkMgr.pending_connection ~= false then
                UIManager:scheduleIn(1, check)
            elseif NetworkMgr:isConnected() then
                connected()
            else
                not_connected(status)
            end
        end
        UIManager:scheduleIn(1, check)
    end
end

-- Asks for the recipients, starting with Send to. send(list) gets the
-- addresses; a text that is not addresses keeps the dialog open.
function ShareUI.ask_recipients(ctx, title, send)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = ctx.settings:get("email_to") or "",
        input_hint = "name@example.com",
        description = _("To. Separate several addresses with commas. A change here is for this email only."),
        modal = true,
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            {
                text = _("Send"),
                is_enter_default = true,
                callback = function()
                    local list, bad = MailMime.parse_addresses(dialog:getInputText())
                    if not list then
                        tell(Messages.email_bad_to(bad))
                        return
                    end
                    UIManager:close(dialog)
                    send(list)
                end,
            },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
    return dialog
end

-- Sends a built message with the settings. Returns Smtp.send's result and
-- where it went for Messages.email_result: { host, port, to }.
function ShareUI.deliver(ctx, to, message)
    local settings = ctx.settings
    local debug_log = settings:get("debug_log") == true
    local host, port = trim(settings:get("email_server")), valid_port(settings:get("email_port"))
    local result = Smtp.send({
        net = ctx.net,
        host = host,
        port = port,
        security = settings:get("email_security"),
        user = trim(settings:get("email_account")),
        password = settings:get("email_password"),
        from = ShareUI.from_address(settings),
        to = to,
        message = message,
        -- The conversation goes to the log only with Debug logging on;
        -- smtp.lua hides the login lines.
        log = debug_log and function(line) logger.info("kobodraw: smtp", line) end or nil,
    })
    if not result.ok then
        logger.warn("kobodraw: email not sent:", result.kind, result.code, result.stage)
    end
    return result, { host = host, port = port, to = to }
end

-- When the note changed last, as text.
local function changed_text(note)
    local t = tonumber(note.updated) or 0
    if t > 1e11 then
        -- Milliseconds.
        t = t / 1000
    end
    if t <= 0 then
        return "?"
    end
    return os.date("%Y-%m-%d %H:%M", math.floor(t))
end

-- Makes the picture, the document and the message of a share: the
-- picture of `shown`, the document of `all` (Share.elements). Returns the
-- message, or nil and the text that says why not.
function ShareUI.build(ctx, job, shown, all, to)
    local settings, store, note = ctx.settings, ctx.store, job.note
    -- Pictures too large for any email are refused before they are read
    -- or drawn; MailMime.build checks the exact size at the end.
    local least = Share.pictures_mail_size(all, function(file_id) return store:file_size(note.id, file_id) end)
    if least > MailMime.MAX_BYTES then
        return nil, Messages.email_too_large(least)
    end
    local png, err = SharePng.render({
        elements = shown,
        width_multiplier = settings:get("width_multiplier"),
        pen_multiplier = settings:get("pen_multiplier"),
        file_path = function(file_id) return store:file_path(note.id, file_id) end,
        dir = store.dir,
    })
    if not png then
        if err == "empty" then
            return nil, Messages.email_nothing()
        end
        logger.warn("kobodraw: the picture of a share failed:", err)
        return nil, T(_("The picture could not be made: %1"), err)
    end
    local files, missing = Share.files(all, note.files,
        function(file_id) return store:read_file(note.id, file_id) end, os.time() * 1000)
    if missing > 0 then
        logger.warn("kobodraw: pictures missing from a share:", missing)
    end
    local doc = Share.document(all, files)
    local base = Share.mail_name(note.name)
    local selection = job.ids ~= nil
    local msg, why, size = MailMime.build({
        from = ShareUI.from_address(settings),
        to = to,
        subject = Messages.share_subject(note.name, selection),
        body = Messages.share_body(note.name, changed_text(note), selection),
        attachments = {
            { name = base .. ".png", mime = "image/png", data = png },
            { name = base .. ".excalidraw", mime = Share.EXCALIDRAW_MIME, data = doc },
        },
    })
    if not msg then
        if why == "too_large" then
            return nil, Messages.email_too_large(size)
        end
        return nil, tostring(why)
    end
    return msg
end

-- Shows `text` and paints it, then runs work(), which blocks the screen
-- and returns the text to show when it is done and how many seconds it
-- stays (nil: until tapped). An error in work is shown too, so the screen
-- always comes back with a message.
function ShareUI.blocking(text, work)
    local info = show_now(text)
    local ok, result, timeout = xpcall(work, debug.traceback)
    UIManager:close(info)
    if not ok then
        logger.err("kobodraw: sending an email failed:", result)
        result = T(_("Sending failed: %1"), tostring(result):match("^[^\n]*"))
        timeout = nil
    end
    -- The picture, the document and the message are garbage now.
    collectgarbage()
    tell(result, timeout)
end

-- The sender address, or nil after saying that it is not valid.
local function sender(settings)
    local from = ShareUI.from_address(settings)
    if MailMime.valid_address(from) then
        return from
    end
    tell(Messages.email_bad_from(from))
end

-- Sends to the addresses `to` once Wi-Fi is up and says how it went.
-- wait_text and sending_text show while it waits and sends, with %1 for
-- the addresses. make() returns the message, or nil and the text that
-- says why not; test marks the test email.
local function send(ctx, to, wait_text, sending_text, make, test)
    local list = table.concat(to, ", ")
    ShareUI.when_connected(T(wait_text, list), function()
        ShareUI.blocking(T(sending_text, list), function()
            local msg, err = make()
            if not msg then
                return err
            end
            local result, where = ShareUI.deliver(ctx, to, msg)
            return Messages.email_result(result, where, test), result.ok and ShareUI.SENT_TIMEOUT or nil
        end)
    end)
end

-- Shares a note or part of it. job: note (an Ink note with the latest
-- strokes), ids (the selected element ids, nil for the whole note).
function ShareUI.share(ctx, job)
    local shown, all = Share.elements(job.note, job.ids)
    if #shown == 0 then
        tell(Messages.email_nothing())
        return
    end
    if not ShareUI.ready(ctx.settings) then
        ShareUI.offer_settings(ctx)
        return
    end
    if not sender(ctx.settings) then
        return
    end
    local title = job.ids and _("Share the selection by email") or _("Share by email")
    ShareUI.ask_recipients(ctx, title, function(to)
        send(ctx, to, _("Waiting for Wi-Fi to send to %1…"), _("Sending to %1…"),
            function() return ShareUI.build(ctx, job, shown, all, to) end)
    end)
end

-- Sends a short email without attachments to Send to and says how it
-- went.
function ShareUI.send_test(ctx)
    local settings = ctx.settings
    if not ShareUI.ready(settings) then
        tell(_("Fill in Mail server, Port, Account and App password first."))
        return
    end
    local from = sender(settings)
    if not from then
        return
    end
    local to, bad = MailMime.parse_addresses(settings:get("email_to"))
    if not to then
        tell(bad == "" and _("Set Send to first: the test email goes there.") or Messages.email_bad_to(bad))
        return
    end
    send(ctx, to, _("Waiting for Wi-Fi to send a test email to %1…"), _("Sending a test email to %1…"), function()
        return MailMime.build({
            from = from,
            to = to,
            subject = Messages.email_test_subject(),
            body = Messages.email_test_body(),
        })
    end, true)
end

return ShareUI
