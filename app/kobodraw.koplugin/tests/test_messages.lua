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
    has(Messages.sync_result({ ok = true, mac = mac, total = 0, sent = 0, merged = 0 }, WHERE), "already has every note")
    has(Messages.sync_result({ ok = true, mac = mac, total = 1, sent = 1, merged = 0 }, WHERE, "Groceries"), "Sent \"Groceries\" to Office Mac")
    has(Messages.sync_result({ ok = true, mac = mac, total = 4, sent = 4, merged = 2 }, WHERE), "2 of them came back with changes")
    has(Messages.sync_result({ ok = true, mac = mac, total = 1, sent = 1, merged = 1 }, WHERE, "Groceries"), "It came back with changes")
end)

T.case("sync now says why nothing or not everything went", function()
    has(Messages.sync_result({ ok = false, kind = "connect", error = "timeout" }, WHERE), "Could not reach Home Mac at 10.0.0.2:8788")
    has(Messages.sync_result({ ok = false, kind = "connect", error = "timeout" }, { host = "10.0.0.2", port = 8788 }), "Could not reach the Mac")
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
