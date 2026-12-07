--[[
Pairing with the hub.

The tablet shows a one-time code and the user types it on the Mac. Both
sides then prove they know the code, bound to the certificate the tablet
actually sees, and the hub hands out a token for the stroke connection.

This file holds the code (made from /dev/urandom, shown in groups of four,
normalized the same way the hub does), the two proofs, and Session, which
runs the exchange on one TLS connection without blocking. Session is
driven like the sync client: UIManager calls its waitEvent on every pass of
the main loop.
]]

local Protocol = require("kobodraw.protocol")
local Tls = require("kobodraw.tls")
local codec = require("kobodraw.jsoncodec")

local Pairing = {}

-- Crockford's base32 alphabet: no I, L, O or U.
Pairing.ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
Pairing.CODE_LENGTH = 16
-- 16 characters of 5 bits each.
Pairing.CODE_BYTES = 10
Pairing.NONCE_BYTES = 16
Pairing.NAME_MAX = 64
Pairing.RANDOM_SOURCE = "/dev/urandom"

-- Reads n bytes from the system's random source. Returns nil and an error
-- when it cannot.
function Pairing.random_bytes(n, path)
    local f, err = io.open(path or Pairing.RANDOM_SOURCE, "rb")
    if not f then
        return nil, err
    end
    local data = f:read(n)
    f:close()
    if type(data) ~= "string" or #data ~= n then
        return nil, "short read from the random source"
    end
    return data
end

function Pairing.to_hex(bytes)
    return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

-- The code for 10 random bytes: 80 bits as 16 base32 characters, high bits
-- first.
function Pairing.code_from_bytes(bytes)
    local alphabet = Pairing.ALPHABET
    local out = {}
    local acc, bits = 0, 0
    for i = 1, #bytes do
        acc = acc * 256 + bytes:byte(i)
        bits = bits + 8
        while bits >= 5 do
            bits = bits - 5
            local index = math.floor(acc / 2 ^ bits) % 32
            out[#out + 1] = alphabet:sub(index + 1, index + 1)
        end
        acc = acc % 2 ^ bits
    end
    return table.concat(out)
end

-- The code in four groups of four, the way the tablet shows it.
function Pairing.group(code)
    return (code:gsub("(....)", "%1 "):gsub(" $", ""))
end

-- The code as typed: spaces and dashes removed, letters upper case, I and L
-- read as 1, O read as 0. Returns nil when the result is not exactly 16
-- characters of the alphabet.
function Pairing.normalize(text)
    if type(text) ~= "string" then
        return nil
    end
    local code = text:gsub("[%s%-]", ""):upper():gsub("[IL]", "1"):gsub("O", "0")
    if #code ~= Pairing.CODE_LENGTH or code:find("[^0-9A-HJKMNP-TV-Z]") then
        return nil
    end
    return code
end

-- A fresh code and device nonce: { code, nonce } with the nonce as 32
-- lowercase hex characters. `random(n)` defaults to /dev/urandom. Returns
-- nil and an error when no random bytes are available.
function Pairing.new_secret(random)
    random = random or Pairing.random_bytes
    local code_bytes, err = random(Pairing.CODE_BYTES)
    if not code_bytes then
        return nil, err
    end
    local nonce, nerr = random(Pairing.NONCE_BYTES)
    if not nonce then
        return nil, nerr
    end
    return { code = Pairing.code_from_bytes(code_bytes), nonce = Pairing.to_hex(nonce) }
end

-- HMAC-SHA256 from KOReader's sha2 module, as hmac(key, message) returning
-- lowercase hex.
function Pairing.koreader_hmac()
    local sha2 = require("ffi/sha2")
    return function(key, message)
        return sha2.hmac(sha2.sha256, key, message)
    end
end

-- The text both proofs sign. `role` is hub or device; `exchange` holds
-- fingerprint, device_nonce and hub_nonce.
function Pairing.proof_message(role, exchange)
    return "kobo-draw pair " .. role .. "\n" .. exchange.fingerprint
        .. "\n" .. exchange.device_nonce .. "\n" .. exchange.hub_nonce
end

-- HMAC-SHA256 keyed with the code over the proof message, as 64 lowercase
-- hex characters. `exchange` holds code, fingerprint, device_nonce and
-- hub_nonce.
function Pairing.proof(hmac, role, exchange)
    return hmac(exchange.code, Pairing.proof_message(role, exchange)):lower()
end

local function is_hex(value, length)
    return type(value) == "string" and #value == length and not value:find("[^0-9a-fA-F]")
end

--[[
Session runs one pairing exchange:

  connecting  TLS connection in progress, any certificate accepted
  asking      pair sent, waiting for pair_wait and the hub's proof
  proving     device proof sent, waiting for paired
  done        finished; on_done got the result

The result is { ok = true, pairing = { token, fingerprint, hub } } or
{ ok = false, reason, seconds, error }. reason is one of the hub's
pair_failed reasons (declined, wrong_code, timeout, busy, wait, closed,
not_armed), or mismatch (the hub's proof did not match the code), connect,
lost (the hub closed the connection early), no_answer, bad_reply or
cancelled.
]]
local Session = {}
Session.__index = Session
Pairing.Session = Session

-- Seconds to wait for the hub's first answer once the pair line is out.
Session.ANSWER_TIMEOUT = 15
-- Seconds added to the open time pair_wait gives before giving up.
Session.WAIT_MARGIN = 30
-- Seconds to wait for paired after the device proof is out. The hub checks
-- the proof within 30 seconds.
Session.PROOF_TIMEOUT = 40
-- The longest line the hub may send while pairing.
Session.MAX_LINE = 64 * 1024

-- opts: net { socket, ssl }, ip, port, name (shown on the Mac), now()
-- seconds, hmac(key, message), secret { code, nonce } from new_secret,
-- on_done(result).
function Session.new(opts)
    local name = opts.name or Protocol.DEVICE_NAME
    return setmetatable({
        now = opts.now,
        hmac = opts.hmac,
        name = name:sub(1, Pairing.NAME_MAX),
        on_done = opts.on_done or function() end,
        connector = Tls.Connector.new{ net = opts.net, ip = opts.ip, port = opts.port, pairing = true },
        link = nil,
        stage = "connecting",
        deadline = math.huge,
        reader = Protocol.LineReader.new(Session.MAX_LINE),
        out = Tls.Outbox.new(),
        exchange = {
            code = opts.secret.code,
            device_nonce = opts.secret.nonce,
            fingerprint = nil,
            hub_nonce = nil,
        },
    }, Session)
end

-- Called by UIManager on every loop pass. Never blocks and returns nil,
-- which tells UIManager there is no input event.
function Session:waitEvent()
    if self.stage == "done" then
        return nil
    end
    local now = self.now()
    if self.stage == "connecting" then
        self:_poll_connect(now)
    end
    if self.link then
        self:_flush()
    end
    if self.link then
        self:_read(now)
    end
    if self.stage ~= "done" and now > self.deadline then
        self:_finish({ ok = false, reason = "no_answer" })
    end
    return nil
end

-- Ends the exchange without a message to the user. The hub sees the
-- connection close.
function Session:cancel()
    self:_finish({ ok = false, reason = "cancelled" })
end

-- UIManager calls stop on every registered message queue when it quits.
Session.stop = Session.cancel

function Session:_poll_connect(now)
    local connector = self.connector
    local stage = connector:step(now)
    if stage == "failed" then
        self:_finish({ ok = false, reason = "connect", error = connector.failure.error })
        return
    end
    if stage ~= "open" then
        return
    end
    self.exchange.fingerprint = connector.fingerprint
    self.link = connector:take()
    self.stage = "asking"
    self.deadline = now + Session.ANSWER_TIMEOUT
    self:_send({ t = "pair", name = self.name, nonce = self.exchange.device_nonce })
end

function Session:_send(msg)
    self.out:push(Protocol.encode_line(msg))
end

-- Writes as much of the pending lines as the socket takes. A broken
-- connection ends the exchange.
function Session:_flush()
    local err = self.out:flush(self.link)
    if err then
        self:_finish({ ok = false, reason = "lost", error = err })
    end
end

-- Reads and handles the lines the hub sent.
function Session:_read(now)
    local kind, err = Tls.read_lines(self.link, self.reader, 8, 8192, function(line)
        self:_handle(line, now)
        return self.stage == "done"
    end)
    if kind then
        self:_finish({ ok = false, reason = kind == "lost" and "lost" or "bad_reply", error = err })
    end
end

-- What each hub line does, by kind and by the stage it may arrive in.
local HANDLERS = {}

function HANDLERS.pair_wait(self, msg, now)
    if self.stage ~= "asking" then
        return false
    end
    local wait_seconds = tonumber(msg.seconds) or 180
    self.deadline = now + wait_seconds + Session.WAIT_MARGIN
    return true
end

function HANDLERS.pair_proof(self, msg, now)
    if self.stage ~= "asking" or type(msg.nonce) ~= "string" or msg.nonce == ""
        or type(msg.proof) ~= "string" then
        return false
    end
    local exchange = self.exchange
    exchange.hub_nonce = msg.nonce
    if msg.proof:lower() ~= Pairing.proof(self.hmac, "hub", exchange) then
        self:_send({ t = "pair_failed", reason = "wrong_code" })
        self:_flush()
        self:_finish({ ok = false, reason = "mismatch" })
        return true
    end
    self:_send({ t = "pair_proof", proof = Pairing.proof(self.hmac, "device", exchange) })
    self.stage = "proving"
    self.deadline = now + Session.PROOF_TIMEOUT
    return true
end

function HANDLERS.paired(self, msg)
    if self.stage ~= "proving" or not is_hex(msg.token, 64) then
        return false
    end
    local hub = type(msg.hub) == "string" and msg.hub ~= "" and msg.hub or nil
    self:_finish({
        ok = true,
        pairing = { token = msg.token:lower(), fingerprint = self.exchange.fingerprint, hub = hub },
    })
    return true
end

function HANDLERS.pair_failed(self, msg)
    local reason = type(msg.reason) == "string" and msg.reason or "unknown"
    self:_finish({ ok = false, reason = reason, seconds = tonumber(msg.seconds) })
    return true
end

-- Handles one line from the hub. Unknown kinds are ignored; a line that
-- does not parse, or a known kind at the wrong moment, ends the exchange.
function Session:_handle(line, now)
    local msg = codec.decode(line)
    if type(msg) == "table" and type(msg.t) == "string" and not HANDLERS[msg.t] then
        return
    end
    local handler = type(msg) == "table" and HANDLERS[msg.t]
    if handler and handler(self, msg, now) then
        return
    end
    self:_finish({ ok = false, reason = "bad_reply", error = line:sub(1, 200) })
end

function Session:_finish(result)
    if self.stage == "done" then
        return
    end
    self.stage = "done"
    self.connector:close()
    if self.link then
        self.link:close()
        self.link = nil
    end
    -- The code is good for this exchange only.
    self.exchange.code = nil
    self.on_done(result)
end

return Pairing
