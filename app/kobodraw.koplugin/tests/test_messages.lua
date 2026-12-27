local T = require("helper")

-- Stand-ins for KOReader's gettext and template, so the texts can be
-- checked outside KOReader.
package.loaded["gettext"] = package.loaded["gettext"] or function(text) return text end
package.loaded["ffi/util"] = package.loaded["ffi/util"] or {
    template = function(text, ...)
        local args = { ... }
        return (text:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)]) end))
    end,
}

local Messages = require("kobodraw.messages")

local function has(text, part)
    T.truthy(text:find(part, 1, true), "missing " .. part .. " in: " .. text)
end

T.case("a finished pairing names the Mac", function()
    has(Messages.pair_result({ ok = true, pairing = { hub = "Studio Mac" } }), "Paired with Studio Mac")
    has(Messages.pair_result({ ok = true, pairing = {} }), "Paired with the Mac")
end)

T.case("every pair_failed reason has its own text", function()
    has(Messages.pair_result({ ok = false, reason = "declined" }), "declined on the Mac")
    has(Messages.pair_result({ ok = false, reason = "wrong_code" }), "did not match")
    has(Messages.pair_result({ ok = false, reason = "timeout" }), "in time")
    has(Messages.pair_result({ ok = false, reason = "busy" }), "another tablet")
    has(Messages.pair_result({ ok = false, reason = "wait", seconds = 42 }), "42 seconds")
    has(Messages.pair_result({ ok = false, reason = "closed", seconds = 600 }), "10 minutes")
    has(Messages.pair_result({ ok = false, reason = "not_armed" }), "choose Pair a tablet")
    has(Messages.pair_result({ ok = false, reason = "mismatch" }), "The code did not match")
    has(Messages.pair_result({ ok = false, reason = "something_new" }), "something_new")
end)

T.case("a stopped connection says what to do", function()
    has(Messages.block("denied"), "This Mac forgot this tablet. Pair again.")
    has(Messages.block("cert_changed", "10.0.0.2"), "certificate of the Mac at 10.0.0.2 changed")
    has(Messages.block("unknown_mac", "10.0.0.9"), "not paired with the Mac at 10.0.0.9")
    has(Messages.block("unknown_mac", "10.0.0.9"), "Pair with Mac")
    has(Messages.block("unknown_mac"), "this address")
    has(Messages.block("not_paired"), "Pair with Mac")
    has(Messages.block("no_tls"), "LuaSec")
    T.truthy(Messages.is_block("denied"))
    T.falsy(Messages.is_block("connect"))
end)

T.case("the settings test names the hub and explains failures", function()
    local where = { host = "10.0.0.2", port = 8788 }
    has(Messages.test_result({ ok = true, notes = 3, mac = { hub = "Studio Mac" } }, where), "Connected to Studio Mac at 10.0.0.2:8788")
    has(Messages.test_result({ ok = true, notes = 3, mac = {} }, where), "Connected to the hub")
    has(Messages.test_result({ ok = false, kind = "denied" }, where), "forgot this tablet")
    has(Messages.test_result({ ok = false, kind = "cert_changed" }, where), "Mac at 10.0.0.2 changed")
    has(Messages.test_result({ ok = false, kind = "unknown_mac" }, where), "Mac at 10.0.0.2")
    has(Messages.test_result({ ok = false, kind = "connect", error = "connection refused" }, where), "connection refused")
end)

T.case("a failed background download says why", function()
    has(Messages.background_failure({ kind = "missing" }), "no screen picture")
    has(Messages.background_failure({ kind = "lost" }), "Could not load")
end)

local WHERE = { host = "10.0.0.2", port = 8788, hub = "Home Mac" }

T.case("sync now says which Mac got how many notes", function()
    local mac = { hub = "Office Mac" }
    has(Messages.sync_result({ ok = true, mac = mac, total = 3, sent = 3, merged = 0 }, WHERE), "Sent 3 notes to Office Mac at 10.0.0.2.")
    has(Messages.sync_result({ ok = true, mac = mac, total = 1, sent = 1, merged = 0 }, WHERE), "Sent 1 note to Office Mac")
    has(Messages.sync_result({ ok = true, mac = mac, total = 0, sent = 0, merged = 0 }, WHERE), "hold the same notes")
    has(Messages.sync_result({ ok = true, mac = mac, total = 1, sent = 1, merged = 0, ids_sent = true }, WHERE, "Groceries"), "Sent \"Groceries\" to Office Mac")
    has(Messages.sync_result({ ok = true, mac = mac, total = 4, sent = 4, merged = 2 }, WHERE), "2 of them came back with changes")
    has(Messages.sync_result({ ok = true, mac = mac, total = 1, sent = 1, merged = 1, ids_sent = true }, WHERE, "Groceries"), "It came back with changes")
end)

T.case("Send to Mac names its note only when it went, and says that others went along", function()
    local mac = { hub = "Office Mac" }
    has(Messages.sync_result({ ok = true, mac = mac, total = 3, sent = 3, merged = 0, ids_sent = true }, WHERE, "Groceries"),
        "Sent \"Groceries\" to Office Mac at 10.0.0.2, and 2 more that differed.")
    has(Messages.sync_result({ ok = true, mac = mac, total = 1, sent = 1, merged = 0, ids_sent = false }, WHERE, "Groceries"),
        "Sent 1 note to Office Mac")
end)

T.case("with a hub from before sums nothing sent does not mean that both hold the same notes", function()
    local result = { ok = true, mac = { hub = "Office Mac" }, total = 0, sent = 0, sums = false }
    local text = Messages.sync_result(result, WHERE)
    has(text, "No notes were sent to Office Mac at 10.0.0.2.")
    has(text, "changes made on the Mac are not looked for")
    has(text, "Restart hub")
    T.falsy(text:find("the same notes", 1, true), text)
    result.sums = true
    has(Messages.sync_result(result, WHERE), "hold the same notes")
end)

T.case("sync now says which notes could not be read and did not go", function()
    local mac = { hub = "Office Mac" }
    local one = Messages.sync_result({ ok = true, mac = mac, total = 0, sent = 0, merged = 0, unreadable = 1 }, WHERE,
        "Groceries")
    has(one, "\"Groceries\" cannot be read any more")
    T.falsy(one:find("the same notes", 1, true), one)
    local some = Messages.sync_result({ ok = true, mac = mac, total = 3, sent = 3, merged = 0, unreadable = 2 }, WHERE)
    has(some, "Sent 3 notes to Office Mac")
    has(some, "2 notes cannot be read, so they were not sent")
    local none = Messages.sync_result({ ok = true, mac = mac, total = 0, sent = 0, merged = 0, unreadable = 1 }, WHERE)
    has(none, "1 note cannot be read, so it was not sent")
    T.falsy(none:find("the same notes", 1, true), none)
end)

T.case("sync now says how many notes went because they were deleted on the Mac", function()
    local mac = { hub = "Office Mac" }
    T.eq(Messages.sync_result({ ok = true, mac = mac, sent = 1, deleted = 3 }, WHERE),
        "Sent 1 note to Office Mac at 10.0.0.2.\n3 notes deleted on the Mac are in Recently deleted.")
    T.eq(Messages.sync_result({ ok = true, mac = mac, sent = 0, deleted = 1 }, WHERE),
        "Office Mac at 10.0.0.2 and the tablet hold the same notes. There was nothing to send.\n"
            .. "1 note deleted on the Mac is in Recently deleted.")
    -- Send to Mac of the note that was deleted there.
    T.eq(Messages.sync_result({ ok = true, mac = mac, sent = 0, deleted = 1 }, WHERE, "Groceries"),
        "Nothing was sent to Office Mac at 10.0.0.2.\n1 note deleted on the Mac is in Recently deleted.")
    has(Messages.sync_result({ ok = false, kind = "lost", error = "closed", total = 5, sent = 2, deleted = 1 }, WHERE),
        "1 note deleted on the Mac")
    T.falsy(Messages.sync_result({ ok = true, mac = mac, sent = 1, deleted = 0 }, WHERE):find("deleted", 1, true))
end)

T.case("a sync that finds no Mac asks where, naming the Mac expected", function()
    T.eq(Messages.sync_where(WHERE), "Home Mac at 10.0.0.2 does not answer. Sync with which Mac?")
    T.eq(Messages.sync_where({ host = "10.0.0.2" }), "Nothing answers at 10.0.0.2. Sync with which Mac?")
end)

T.case("sync now says why nothing or not everything went", function()
    has(Messages.sync_result({ ok = false, kind = "lost", error = "closed", total = 5, sent = 2, mac = { hub = "Office Mac" } }, WHERE),
        "broke after 2 of 5 notes")
    has(Messages.sync_result({ ok = false, kind = "lost", error = "closed", total = 5, sent = 0 }, WHERE), "stopped answering")
    has(Messages.sync_result({ ok = false, kind = "unknown_mac" }, WHERE), "not paired with the Mac at 10.0.0.2")
    has(Messages.sync_result({ ok = false, kind = "denied" }, WHERE), "This Mac forgot this tablet")
    has(Messages.sync_result({ ok = false, kind = "tls", error = "x", sent = 0 }, WHERE), "did not finish a secure connection")
    has(Messages.sync_no_wifi(), "Wi-Fi did not connect")
end)

T.case("sync now progress names the Mac and the count", function()
    has(Messages.sync_connecting(WHERE), "Connecting to Home Mac at 10.0.0.2...")
    has(Messages.sync_connecting({ host = "10.0.0.2" }), "Connecting to the Mac at 10.0.0.2")
    has(Messages.sync_sending(1, "Home Mac"), "Sending 1 note to Home Mac")
    has(Messages.sync_sending(7, "Home Mac"), "Sending 7 notes to Home Mac")
end)

T.case("the subject and body of a share name the note", function()
    T.eq(Messages.share_subject("Garden plan", false), "Garden plan")
    T.eq(Messages.share_subject("Garden plan", true), "Garden plan (selection)")
    T.eq(Messages.share_subject("", false), "Note")
    has(Messages.share_body("Garden plan", "2026-12-10 14:03", false), "Garden plan, last changed 2026-12-10 14:03, sent from Draw on the Kobo.")
    has(Messages.share_body("Garden plan", "2026-12-10 14:03", true), "A selection from Garden plan")
end)

T.case("every way an email can fail has its own text", function()
    local where = { host = "smtp.gmail.com", port = 465, to = { "me@example.com", "you@example.org" } }
    has(Messages.email_result({ ok = true }, where), "Sent to me@example.com, you@example.org.")
    has(Messages.email_result({ ok = true }, where, true), "Test email sent to me@example.com")
    local kinds = { "config", "no_tls", "no_ca", "resolve", "connect", "timeout", "tls", "cert", "hostname",
        "no_starttls", "no_auth", "auth", "app_password", "auth_other", "sender", "recipient", "too_large",
        "server", "lost", "unsure" }
    local seen = {}
    for _, kind in ipairs(kinds) do
        local text = Messages.email_result({ ok = false, kind = kind, error = "detail", code = 550,
            reply = "5.1.1 reply", address = "bad@example.com" }, where)
        T.falsy(text:find("%%%d"), "a placeholder is left in: " .. text)
        T.falsy(seen[text], "two kinds share a text: " .. kind)
        seen[text] = true
    end
    has(Messages.email_result({ ok = false, kind = "recipient", code = 550, reply = "5.1.1 no such user",
        address = "bad@example.com" }, where), "bad@example.com: 550 5.1.1 no such user")
    has(Messages.email_result({ ok = false, kind = "cert", error = "self-signed certificate" }, where),
        "smtp.gmail.com is not trusted (self-signed certificate)")
    has(Messages.email_result({ ok = false, kind = "connect", error = "connection refused" }, where),
        "port 465 (connection refused)")
    has(Messages.email_result({ ok = false, kind = "unsure" }, where), "may or may not have been sent")
    has(Messages.email_result({ ok = false, kind = "whatever", error = "odd" }, where), "Sending failed: odd")
    has(Messages.email_too_large(30 * 1024 * 1024), "30.0 MB")
    has(Messages.email_bad_to("bob"), "bob is not an email address")
    has(Messages.email_bad_to(""), "at least one address")
end)

T.case("a refused number says what the setting takes", function()
    local Settings = require("kobodraw.settings")
    T.eq(Messages.number_refused("Hub port", Settings.NUMBERS.hub_port),
        "Hub port takes a whole number from 1 to 65535. Nothing was saved.")
    T.eq(Messages.number_refused("Refresh every N samples", Settings.NUMBERS.refresh_every),
        "Refresh every N samples takes a whole number of 1 or more. Nothing was saved.")
    T.eq(Messages.number_refused("Pen width multiplier", Settings.NUMBERS.pen_multiplier),
        "Pen width multiplier takes a number above 0, like 2.5. Nothing was saved.")
    for key, rule in pairs(Settings.NUMBERS) do
        local text = Messages.number_refused(key, rule)
        T.truthy(text:find("%d"), key .. ": " .. text)
        T.falsy(text:find("\226\128\148", 1, true), key .. ": an em dash")
    end
end)
