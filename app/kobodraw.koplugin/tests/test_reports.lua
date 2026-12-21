local T = require("helper")
local tmp = os.tmpname()
os.remove(tmp)
os.execute("mkdir -p " .. string.format("%q", tmp))

local old = {
    datastorage = package.loaded.datastorage,
    device = package.loaded.device,
    network = package.loaded["ui/network/manager"],
    time = package.loaded["ui/time"],
    util = package.loaded.util,
    gettext = package.loaded.gettext,
    ffi_util = package.loaded["ffi/util"],
    reports = package.loaded["kobodraw.reports"],
}
local data = { getDataDir = function() return tmp end }
local device = { model = "Test Kobo" }
local network = { isConnected = function() return true end }
local time = { now = function() return 1 end, to_s = function(v) return v end }
package.loaded.datastorage = data
package.loaded.device = device
package.loaded["ui/network/manager"] = network
package.loaded["ui/time"] = time
package.loaded.util = { makePath = function(path) os.execute("mkdir -p " .. string.format("%q", path)) end }
package.loaded.gettext = package.loaded.gettext or function(text) return text end
package.loaded["ffi/util"] = package.loaded["ffi/util"] or {
    template = function(text, ...)
        local args = { ... }
        return (text:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)]) end))
    end,
}
package.loaded["kobodraw.reports"] = nil
local Reports = require("kobodraw.reports")
local SyncClient = require("kobodraw.sync")

T.case("reports remain pending until recorded as sent and keep their Mac path", function()
    local first = assert(Reports.save("first", "speed"))
    local second = assert(Reports.save("second", "pictures"))
    local pending = Reports.pending()
    T.eq(#pending, 2)
    local old_missing, old_send = SyncClient.missing, SyncClient.send_report
    local sends = {}
    SyncClient.missing = function() return nil end
    SyncClient.send_report = function(opts)
        sends[#sends + 1] = opts.kind
        return { ok = true, mac = { hub = "Desk" }, path = "/reports/" .. opts.kind .. ".txt" }
    end
    local sent, failed = Reports.send_pending({ macs = {}, net = {} }, { host = "127.0.0.1" })
    SyncClient.missing, SyncClient.send_report = old_missing, old_send
    T.eq(sent, 2)
    T.eq(failed, 0)
    T.same(Reports.pending(), {})
    T.eq(#sends, 2)
    local f = assert(io.open(Reports.dir() .. "/sent.lua", "rb"))
    local ledger = f:read("*a")
    f:close()
    T.truthy(ledger:find("/reports/speed.txt", 1, true), ledger)
    T.truthy(ledger:find("/reports/pictures.txt", 1, true), ledger)
    T.truthy(first ~= second)
end)

T.case("reports refuse text larger than the hub limit before connecting", function()
    local result = SyncClient.send_report{ text = string.rep("x", SyncClient.MAX_REPORT + 1) }
    T.eq(result.kind, "too_large")
end)

T.case("log reports cut the tail at a line and leave private settings out", function()
    local log = tmp .. "/crash.log"
    local f = assert(io.open(log, "wb"))
    f:write("first line\nsecond long line\nlast line\n")
    f:close()
    Reports.log_path = function() return log end
    local text = Reports.log_text(18, {
        get = function(_, key)
            if key == "hub_host" then return "private-host" end
            if key == "email_password" then return "private-password" end
            return "shown-value"
        end,
    })
    T.truthy(text:find("kobo%-draw version:"))
    T.truthy(text:find("KOReader version:"))
    T.truthy(text:find("Device model: Test Kobo", 1, true))
    T.truthy(text:find("last line", 1, true))
    T.falsy(text:find("second long", 1, true), "partial leading line was removed")
    T.falsy(text:find("private-host", 1, true))
    T.falsy(text:find("private-password", 1, true))
    f = assert(io.open(log, "wb"))
    f:write("first\nsecond\nthird\n")
    f:close()
    local exact = Reports.log_text(13, { get = function() return "shown-value" end })
    T.truthy(exact:find("\nsecond\nthird\n", 1, true), "a cut already at line start keeps that line")
end)

package.loaded.datastorage = old.datastorage
package.loaded.device = old.device
package.loaded["ui/network/manager"] = old.network
package.loaded["ui/time"] = old.time
package.loaded.util = old.util
package.loaded.gettext = old.gettext
package.loaded["ffi/util"] = old.ffi_util
package.loaded["kobodraw.reports"] = old.reports
os.execute("rm -rf " .. string.format("%q", tmp))
