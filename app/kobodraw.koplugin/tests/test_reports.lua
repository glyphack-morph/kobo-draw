local T = require("helper")
local tmp = os.tmpname()
os.remove(tmp)
os.execute("mkdir -p " .. string.format("%q", tmp))

-- reports.lua lists its folder with KOReader's LuaFileSystem. A LuaJIT
-- without one (the release workflow's) gets a stand-in that lists with ls.
if not pcall(require, "libs/libkoreader-lfs") and not pcall(require, "lfs") then
    package.preload["libs/libkoreader-lfs"] = function()
        return {
            dir = function(path)
                local names = {}
                local pipe = assert(io.popen("ls -a " .. string.format("%q", path) .. " 2>/dev/null"))
                for name in pipe:lines() do names[#names + 1] = name end
                pipe:close()
                local i = 0
                return function()
                    i = i + 1
                    return names[i]
                end
            end,
        }
    end
end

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

-- Empties the reports folder and writes the files named in names there.
local function fresh_reports(names)
    os.execute("rm -rf " .. string.format("%q", Reports.dir()))
    os.execute("mkdir -p " .. string.format("%q", Reports.dir()))
    for _, name in ipairs(names or {}) do
        local f = assert(io.open(Reports.dir() .. "/" .. name, "wb"))
        f:write("old report")
        f:close()
    end
end

-- Runs fn with every report send answered by a fake Mac; returns the kinds
-- sent.
local function with_fake_mac(fn)
    local old_missing, old_send = SyncClient.missing, SyncClient.send_report
    local sends = {}
    SyncClient.missing = function() return nil end
    SyncClient.send_report = function(opts)
        sends[#sends + 1] = opts.kind
        return { ok = true, mac = { hub = "Desk" }, path = "/reports/" .. opts.kind .. ".txt" }
    end
    local ok, err = pcall(fn)
    SyncClient.missing, SyncClient.send_report = old_missing, old_send
    assert(ok, err)
    return sends
end

T.case("a report sent right after it was saved is not sent again by the next sync", function()
    fresh_reports()
    local path = assert(Reports.save("speed test", "speed"))
    local sends = with_fake_mac(function()
        T.truthy(Reports.send_saved({ macs = {}, net = {} }, { host = "127.0.0.1" }, path))
        Reports.send_pending({ macs = {}, net = {} }, { host = "127.0.0.1" })
    end)
    T.same(sends, { "speed" })
end)

T.case("reports from before the ledger count as sent, a new one does not", function()
    fresh_reports({ "speed-20261201-100000.txt", "log-20261202-100000.txt" })
    local path = assert(Reports.save("new", "speed"))
    T.same(Reports.pending(), { path })
    fresh_reports({ "speed-20261201-100000.txt" })
    T.same(Reports.pending(), {})
    T.truthy(io.open(Reports.dir() .. "/sent.lua", "rb"), "the ledger was written")
end)

T.case("a damaged ledger line loses only that line", function()
    fresh_reports({ "speed-20261201-100000.txt", "speed-20261202-100000.txt", "speed-20261203-100000.txt" })
    local f = assert(io.open(Reports.dir() .. "/sent.lua", "wb"))
    f:write("#25:speed-20261201-100000.txt#2:/a\n#25:speed-20261202-1000#9:/b\n#25:speed-20261203-100000.txt#0:\n")
    f:close()
    T.same(Reports.pending(), { Reports.dir() .. "/speed-20261202-100000.txt" })
end)

T.case("after a log is sent only the newest logs stay on the tablet", function()
    local names = { "speed-20261201-090000.txt" }
    for day = 1, 7 do names[#names + 1] = string.format("log-202612%02d-100000.txt", day) end
    fresh_reports(names)
    T.same(Reports.pending(), {})
    Reports.prune_logs()
    local left = {}
    for name in io.popen("ls " .. string.format("%q", Reports.dir())):lines() do left[#left + 1] = name end
    T.same(left, { "log-20261203-100000.txt", "log-20261204-100000.txt", "log-20261205-100000.txt",
        "log-20261206-100000.txt", "log-20261207-100000.txt", "sent.lua", "speed-20261201-090000.txt" })
    local f = assert(io.open(Reports.dir() .. "/sent.lua", "rb"))
    local ledger = f:read("*a")
    f:close()
    T.falsy(ledger:find("log-20261201", 1, true), ledger)
    T.falsy(ledger:find("log-20261202", 1, true), ledger)
    T.truthy(ledger:find("log-20261203", 1, true), ledger)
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
