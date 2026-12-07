local T = require("helper")
local Fakes = require("fakes")
local Pairing = require("kobodraw.pairing")
local codec = require("kobodraw.jsoncodec")

local tests_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]+$")
-- KOReader's own sha2.lua from the read only KOReader checkout. The plugin
-- loads the same file on the device as ffi/sha2.
local SHA2_PATH = tests_dir .. "/../../../vendor/koreader/base/ffi/sha2.lua"

-- Pairing.koreader_hmac with ffi/sha2 taken from the KOReader checkout.
local function koreader_hmac()
    local f = io.open(SHA2_PATH, "rb")
    if not f then
        error("KOReader's ffi/sha2.lua is missing at " .. SHA2_PATH .. "; clone KOReader into vendor/koreader to run this check")
    end
    f:close()
    package.preload["ffi/sha2"] = package.preload["ffi/sha2"] or function() return dofile(SHA2_PATH) end
    return Pairing.koreader_hmac()
end

-- A stand-in for HMAC-SHA256 that is cheap and deterministic: 64 hex
-- characters from a simple hash of key and message.
local function fake_hmac(key, message)
    local h = 5381
    local text = key .. "\0" .. message
    for i = 1, #text do
        h = (h * 33 + text:byte(i)) % 4294967296
    end
    return string.format("%08x", h):rep(8)
end

-- Values the expected proofs below were computed for with
-- printf 'kobo-draw pair hub\n%s\n%s\n%s' FP DN HN | openssl dgst -sha256 -hmac CODE
-- and checked again with Python's hmac module.
local VECTOR = {
    code = "7KQ2M9XD4RTAW8PN",
    fingerprint = "3b7e0c1a9f5d2e4b8c6a1f0e9d3c5b7a2e4f6d8c0b1a3e5f7d9c2b4a6e8f0d1c",
    device_nonce = "00112233445566778899aabbccddeeff",
    hub_nonce = "ffeeddccbbaa99887766554433221100",
    hub_proof = "d9ba800e2e72fa472e46490c714cdcb8ab844c85abc5565ca1e5fe15f0f6d103",
    device_proof = "31756ec75d584dc655f3937f7803388af57239131225a41457c5e622b23eb91c",
}

local function bytes(hex)
    return (hex:gsub("..", function(pair) return string.char(tonumber(pair, 16)) end))
end

T.case("the code is 80 bits as Crockford base32, high bits first", function()
    -- Expected values from an independent Python encoder.
    T.eq(Pairing.code_from_bytes(bytes("0123456789abcdef0123")), "04HMASW9NF6YY093")
    T.eq(Pairing.code_from_bytes(bytes("3b7e0c1a9f5d2e4b8c6a")), "7DZ0R6MZBMQ4Q33A")
    T.eq(Pairing.code_from_bytes(bytes("ffffffffffffffffffff")), "ZZZZZZZZZZZZZZZZ")
    T.eq(Pairing.code_from_bytes(string.rep("\0", 10)), "0000000000000000")
end)

T.case("the code shows in four groups of four", function()
    T.eq(Pairing.group("7KQ2M9XD4RTAW8PN"), "7KQ2 M9XD 4RTA W8PN")
end)

T.case("a typed code is normalized the way the hub does it", function()
    T.eq(Pairing.normalize("7kq2 m9xd 4rta w8pn"), "7KQ2M9XD4RTAW8PN")
    T.eq(Pairing.normalize("7KQ2-M9XD-4RTA-W8PN"), "7KQ2M9XD4RTAW8PN")
    T.eq(Pairing.normalize(" 7KQ2M9XD4RTAW8PN\n"), "7KQ2M9XD4RTAW8PN")
    T.eq(Pairing.normalize("iIlLoO00 1111 2222"), "1111000011112222")
end)

T.case("I and L read as 1 and O as 0", function()
    T.eq(Pairing.normalize("ILOo ilOO 1234 5678"), "1100110012345678")
end)

T.case("a code of the wrong length or with other letters is a typing error", function()
    T.eq(Pairing.normalize("7KQ2 M9XD 4RTA W8P"), nil)
    T.eq(Pairing.normalize("7KQ2 M9XD 4RTA W8PNX"), nil)
    T.eq(Pairing.normalize("7KQ2 M9XD 4RTA W8PU"), nil)
    T.eq(Pairing.normalize("7KQ2_M9XD_4RTA_W8PN"), nil)
    T.eq(Pairing.normalize(nil), nil)
end)

T.case("every generated code survives normalization unchanged", function()
    for i = 0, 255, 17 do
        local code = Pairing.code_from_bytes(string.rep(string.char(i), 10))
        T.eq(Pairing.normalize(Pairing.group(code)), code)
    end
end)

T.case("a secret is a code and a 32 hex nonce from the random source", function()
    local asked = {}
    local secret = Pairing.new_secret(function(n)
        asked[#asked + 1] = n
        return string.rep("\255", n)
    end)
    T.same(asked, { 10, 16 })
    T.eq(secret.code, "ZZZZZZZZZZZZZZZZ")
    T.eq(secret.nonce, string.rep("ff", 16))
end)

T.case("no secret without random bytes", function()
    local secret, err = Pairing.new_secret(function() return nil, "no source" end)
    T.eq(secret, nil)
    T.eq(err, "no source")
end)

T.case("random bytes come from /dev/urandom and a missing source is an error", function()
    local a = Pairing.random_bytes(16)
    local b = Pairing.random_bytes(16)
    T.eq(#a, 16); T.eq(#b, 16)
    T.truthy(a ~= b)
    local none, err = Pairing.random_bytes(16, "/nonexistent/random")
    T.eq(none, nil)
    T.truthy(err)
    local secret = Pairing.new_secret()
    T.truthy(Pairing.normalize(secret.code) == secret.code)
    T.truthy(secret.nonce:match("^%x+$") and #secret.nonce == 32)
end)

T.case("the proof message puts role, fingerprint and both nonces on lines", function()
    T.eq(Pairing.proof_message("hub", VECTOR),
        "kobo-draw pair hub\n" .. VECTOR.fingerprint .. "\n" .. VECTOR.device_nonce .. "\n" .. VECTOR.hub_nonce)
    local seen = {}
    local proof = Pairing.proof(function(key, message)
        seen.key, seen.message = key, message
        return "ABCDEF"
    end, "device", VECTOR)
    T.eq(proof, "abcdef")
    T.eq(seen.key, VECTOR.code)
    T.eq(seen.message, Pairing.proof_message("device", VECTOR))
end)

T.case("the proofs match HMAC-SHA256 computed with openssl", function()
    local hmac = koreader_hmac()
    T.eq(Pairing.proof(hmac, "hub", VECTOR), VECTOR.hub_proof)
    T.eq(Pairing.proof(hmac, "device", VECTOR), VECTOR.device_proof)
end)

-- Session.

local function decode_lines(text)
    local out = {}
    for line in text:gmatch("(.-)\n") do
        out[#out + 1] = codec.decode(line)
    end
    return out
end

-- A session on fake sockets. Returns the session, the fake connection,
-- the list of results on_done got, and a function that moves the clock.
local function new_session(extra)
    extra = extra or {}
    local sock, conn = Fakes.socket(extra.socket)
    local t = 0
    local results = {}
    local session = Pairing.Session.new{
        net = { socket = sock, ssl = Fakes.ssl(extra.ssl) },
        ip = "10.0.0.2",
        port = 8788,
        name = extra.name or "Kobo Libra Colour",
        now = function() return t end,
        hmac = extra.hmac or fake_hmac,
        secret = { code = VECTOR.code, nonce = VECTOR.device_nonce },
        on_done = function(result) results[#results + 1] = result end,
    }
    return session, conn, results, function(dt) t = t + dt end
end

-- The exchange the hub would make for the fingerprint the tablet sees.
local function hub_exchange(fingerprint)
    return {
        code = VECTOR.code,
        fingerprint = fingerprint or Fakes.FINGERPRINT,
        device_nonce = VECTOR.device_nonce,
        hub_nonce = VECTOR.hub_nonce,
    }
end

local function hub_proof_line(exchange, hmac)
    return codec.encode({ t = "pair_proof", nonce = exchange.hub_nonce, proof = Pairing.proof(hmac or fake_hmac, "hub", exchange) }) .. "\n"
end

local function run(session, passes)
    for __ = 1, passes or 3 do
        session:waitEvent()
    end
end

T.case("pairing sends pair with the name and nonce after the handshake", function()
    local session, conn = new_session({ ssl = { handshake = { "wantread", "wantwrite" } } })
    session:waitEvent()
    T.eq(session.stage, "connecting")
    T.eq(conn.sent, "")
    run(session, 3)
    T.eq(session.stage, "asking")
    local lines = decode_lines(conn.sent)
    T.eq(#lines, 1)
    T.same(lines[1], { t = "pair", name = "Kobo Libra Colour", nonce = VECTOR.device_nonce })
end)

T.case("pairing accepts any certificate and binds the proofs to the one it saw", function()
    local seen = "ef" .. string.rep("01", 31)
    local session, conn, results = new_session({ ssl = { fingerprint = seen:upper() } })
    run(session)
    T.eq(session.exchange.fingerprint, seen)
    conn.inbox = '{"t":"pair_wait","seconds":180}\n' .. hub_proof_line(hub_exchange(seen))
    run(session)
    T.eq(session.stage, "proving")
    local lines = decode_lines(conn.sent)
    T.eq(lines[2].t, "pair_proof")
    T.eq(lines[2].proof, Pairing.proof(fake_hmac, "device", hub_exchange(seen)))
    T.eq(lines[2].nonce, nil)
    T.eq(#results, 0)
end)

T.case("a full pairing stores token, fingerprint and the Mac's name", function()
    local session, conn, results = new_session()
    run(session)
    conn.inbox = '{"t":"pair_wait","seconds":180}\n' .. hub_proof_line(hub_exchange())
    run(session)
    local token = string.rep("Ab", 32)
    conn.inbox = '{"t":"paired","token":"' .. token .. '","hub":"Studio Mac"}\n'
    run(session)
    T.eq(#results, 1)
    T.truthy(results[1].ok)
    T.same(results[1].pairing, { token = token:lower(), fingerprint = Fakes.FINGERPRINT, hub = "Studio Mac" })
    T.eq(session.stage, "done")
    T.truthy(conn.closed)
    T.eq(session.exchange.code, nil)
end)

T.case("the real HMAC gives the proofs the openssl vectors expect", function()
    local hmac = koreader_hmac()
    local session, conn, results = new_session({ hmac = hmac, ssl = { fingerprint = VECTOR.fingerprint } })
    run(session)
    conn.inbox = '{"t":"pair_proof","nonce":"' .. VECTOR.hub_nonce .. '","proof":"' .. VECTOR.hub_proof:upper() .. '"}\n'
    run(session)
    local lines = decode_lines(conn.sent)
    T.eq(lines[2].proof, VECTOR.device_proof)
    T.eq(#results, 0)
end)

T.case("a hub proof that does not match ends pairing with wrong_code", function()
    local session, conn, results = new_session()
    run(session)
    local wrong = hub_exchange()
    wrong.code = "0000000000000000"
    conn.inbox = hub_proof_line(wrong)
    run(session)
    local lines = decode_lines(conn.sent)
    T.same(lines[2], { t = "pair_failed", reason = "wrong_code" })
    T.eq(#lines, 2)
    T.eq(results[1].ok, false)
    T.eq(results[1].reason, "mismatch")
    T.truthy(conn.closed)
end)

T.case("a hub proof made for another certificate does not match", function()
    local session, conn, results = new_session()
    run(session)
    conn.inbox = hub_proof_line(hub_exchange(Fakes.OTHER_FINGERPRINT))
    run(session)
    T.eq(results[1].reason, "mismatch")
end)

T.case("pair_failed from the hub ends pairing with its reason and seconds", function()
    for __, case in ipairs({
        { line = '{"t":"pair_failed","reason":"declined"}', reason = "declined" },
        { line = '{"t":"pair_failed","reason":"busy"}', reason = "busy" },
        { line = '{"t":"pair_failed","reason":"wait","seconds":42}', reason = "wait", seconds = 42 },
        { line = '{"t":"pair_failed","reason":"closed","seconds":600}', reason = "closed", seconds = 600 },
        { line = '{"t":"pair_failed","reason":"not_armed"}', reason = "not_armed" },
    }) do
        local session, conn, results = new_session()
        run(session)
        conn.inbox = case.line .. "\n"
        run(session)
        T.eq(#results, 1)
        T.eq(results[1].reason, case.reason)
        T.eq(results[1].seconds, case.seconds)
        T.truthy(conn.closed)
    end
end)

T.case("pair_failed after the device proof ends pairing too", function()
    local session, conn, results = new_session()
    run(session)
    conn.inbox = hub_proof_line(hub_exchange())
    run(session)
    conn.inbox = '{"t":"pair_failed","reason":"wrong_code"}\n'
    run(session)
    T.eq(results[1].reason, "wrong_code")
end)

T.case("a hub that never answers ends pairing, pair_wait extends the wait", function()
    local session, conn, results, advance = new_session()
    run(session)
    advance(Pairing.Session.ANSWER_TIMEOUT - 1); run(session)
    T.eq(#results, 0)
    conn.inbox = '{"t":"pair_wait","seconds":180}\n'
    run(session)
    advance(170); run(session)
    T.eq(#results, 0)
    advance(Pairing.Session.WAIT_MARGIN + 20); run(session)
    T.eq(results[1].reason, "no_answer")
    T.truthy(conn.closed)
end)

T.case("a closed connection before paired ends pairing as lost", function()
    local session, conn, results = new_session()
    run(session)
    conn.recv_error = "closed"
    run(session)
    T.eq(results[1].reason, "lost")
end)

T.case("paired before the proofs, or a token that is not 64 hex, is a bad reply", function()
    local session, conn, results = new_session()
    run(session)
    conn.inbox = '{"t":"paired","token":"' .. string.rep("a", 64) .. '"}\n'
    run(session)
    T.eq(results[1].reason, "bad_reply")

    session, conn, results = new_session()
    run(session)
    conn.inbox = hub_proof_line(hub_exchange())
    run(session)
    conn.inbox = '{"t":"paired","token":"short"}\n'
    run(session)
    T.eq(results[1].reason, "bad_reply")
end)

T.case("unknown kinds from the hub are ignored while pairing", function()
    local session, conn, results = new_session()
    run(session)
    conn.inbox = '{"t":"something_new","x":1}\n'
    run(session)
    T.eq(#results, 0)
    T.eq(session.stage, "asking")
end)

T.case("a failed handshake ends pairing as connect", function()
    local session, __, results = new_session({ ssl = { handshake_error = "handshake failure" } })
    run(session)
    T.eq(results[1].reason, "connect")
    T.truthy(results[1].error:find("handshake failure", 1, true))
end)

T.case("cancel closes the connection and reports cancelled once", function()
    local session, conn, results = new_session()
    run(session)
    session:cancel()
    session:cancel()
    run(session)
    T.eq(#results, 1)
    T.eq(results[1].reason, "cancelled")
    T.truthy(conn.closed)
end)

T.case("the name sent to the Mac is at most 64 characters", function()
    local session, conn = new_session({ name = string.rep("n", 80) })
    run(session)
    T.eq(#decode_lines(conn.sent)[1].name, 64)
end)
