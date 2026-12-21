-- Tablet reports: the speed tests and KOReader logs use the same local
-- storage, privacy filtering, send path and sent ledger.

local DataStorage = require("datastorage")
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local time = require("ui/time")
local util = require("util")

local Messages = require("kobodraw.messages")
local Settings = require("kobodraw.settings")
local Store = require("kobodraw.store")
local SyncClient = require("kobodraw.sync")

local Reports = {}

function Reports.dir()
    return DataStorage:getDataDir() .. "/kobodraw/reports"
end

function Reports.log_path()
    return DataStorage:getDataDir() .. "/crash.log"
end

local function report_name(kind)
    kind = kind or "speed"
    if not kind:match("^[A-Za-z0-9_-]+$") or #kind < 1 or #kind > 32 then
        return nil, "invalid report kind"
    end
    return kind .. "-" .. os.date("%Y%m%d-%H%M%S")
end

local function ledger_path()
    return Reports.dir() .. "/sent.lua"
end

local function report_files()
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok then ok, lfs = pcall(require, "lfs") end
    if not ok then return {} end
    local out = {}
    local good, iter, obj = pcall(lfs.dir, Reports.dir())
    if not good then return out end
    if not iter then return out end
    for name in iter, obj do
        local kind, date, time, suffix = name:match("^([A-Za-z0-9_-]+)%-(%d%d%d%d%d%d%d%d)%-(%d%d%d%d%d%d)(.*)%.txt$")
        if kind and #kind <= 32 and (suffix == "" or suffix:match("^%-%d+$")) then
            out[#out + 1] = { path = Reports.dir() .. "/" .. name, name = name, kind = kind,
                date = date, time = time, sequence = tonumber(suffix:match("^%-(%d+)$")) or 0 }
        end
    end
    table.sort(out, function(a, b)
        if a.date ~= b.date then return a.date < b.date end
        if a.time ~= b.time then return a.time < b.time end
        if a.sequence ~= b.sequence then return a.sequence < b.sequence end
        return a.name < b.name
    end)
    return out
end

-- One ledger line, #N:name#M:mac-path: the name and the Mac path, or nil
-- when the line is damaged.
local function ledger_line(line)
    local name_len, start = line:match("^#(%d+):()")
    if not name_len then return nil end
    local name = line:sub(start, start + tonumber(name_len) - 1)
    local path_len, path_start = line:sub(start + #name):match("^#(%d+):()")
    if not path_len or #name ~= tonumber(name_len) then return nil end
    path_start = start + #name + path_start - 1
    if path_start + tonumber(path_len) - 1 ~= #line then return nil end
    return name, line:sub(path_start)
end

local function write_ledger(sent)
    local names = {}
    for name in pairs(sent) do names[#names + 1] = name end
    table.sort(names)
    local lines = {}
    for _, name in ipairs(names) do
        local remote = tostring(sent[name] or ""):gsub("\n", "%%0A"):gsub("\r", "%%0D")
        lines[#lines + 1] = "#" .. #name .. ":" .. name .. "#" .. #remote .. ":" .. remote .. "\n"
    end
    return Store.write_atomic(ledger_path(), table.concat(lines))
end

-- The reports sent, name to Mac path. A damaged line is skipped, the
-- others are kept. The first time there is no ledger, every report already
-- on the tablet counts as sent (the tablet sent them before it kept a
-- ledger) and the ledger is written.
local function read_ledger()
    local f = io.open(ledger_path(), "rb")
    local sent = {}
    if not f then
        for _, report in ipairs(report_files()) do sent[report.name] = "" end
        write_ledger(sent)
        return sent
    end
    local data = f:read("*a") or ""
    f:close()
    for line in data:gmatch("[^\n]+") do
        local name, remote = ledger_line(line)
        if name then sent[name] = remote end
    end
    return sent
end

function Reports.save(text, kind)
    local stem, err = report_name(kind)
    if not stem then return nil, err end
    local dir = Reports.dir()
    util.makePath(dir)
    -- Before the first new report: reports from before the ledger count as
    -- sent (read_ledger).
    read_ledger()
    local path, n = dir .. "/" .. stem .. ".txt", 1
    local function exists(file)
        local f = io.open(file, "rb")
        if not f then return false end
        f:close()
        return true
    end
    while exists(path) do
        n = n + 1
        path = dir .. "/" .. stem .. "-" .. n .. ".txt"
    end
    local ok, werr = Store.write_atomic(path, text or "")
    if not ok then return nil, werr end
    return path
end

local function basename(path)
    return path:match("([^/]+)$")
end

function Reports.mark_sent(path, mac_path)
    local name = basename(path or "")
    if not name or not name:match("^[A-Za-z0-9_-]+%.txt$") then
        return false, "invalid report path"
    end
    local sent = read_ledger()
    sent[name] = tostring(mac_path or "")
    return write_ledger(sent)
end

-- How many KOReader logs the tablet keeps (about 900 KB each).
Reports.KEEP_LOGS = 5

-- Removes the KOReader logs but the newest KEEP_LOGS, and their names from
-- the ledger. Other kinds of report are kept. Called after a new log was
-- sent.
function Reports.prune_logs()
    local logs = {}
    for _, report in ipairs(report_files()) do
        if report.kind == "log" then logs[#logs + 1] = report end
    end
    if #logs <= Reports.KEEP_LOGS then return end
    local sent = read_ledger()
    for i = 1, #logs - Reports.KEEP_LOGS do
        os.remove(logs[i].path)
        sent[logs[i].name] = nil
    end
    write_ledger(sent)
end

function Reports.pending()
    local sent, out = read_ledger(), {}
    for _, report in ipairs(report_files()) do
        if not sent[report.name] then
            out[#out + 1] = report.path
        end
    end
    return out
end

function Reports.send(shared, target, kind, text)
    if not target then return false, "Not sent to a Mac: no hub address is set." end
    local missing = SyncClient.missing(shared.macs, shared.net)
    if missing then return false, "Not sent to a Mac: " .. Messages.block(missing) end
    if not NetworkMgr:isConnected() then return false, "Not sent to a Mac: Wi-Fi is off." end
    local result = SyncClient.send_report{
        net = shared.net, host = target.host, port = target.port, macs = shared.macs, timeout = 3,
        now = function() return time.to_s((time.monotonic or time.now)()) end,
        kind = kind, text = text,
    }
    if result.ok then
        return true, string.format("Sent to %s, saved there as %s", result.mac and result.mac.hub or "the Mac",
            tostring(result.path or result.file)), result
    end
    if result.kind == "denied" and shared.sync then shared.sync:pairings_changed() end
    return false, "Not sent to a Mac: " .. tostring(result.kind)
        .. (result.error and (", " .. tostring(result.error)) or ""), result
end

-- Sends the report saved at path and records it as sent. Returns whether it was sent and recorded, one line saying what happened, and the
-- send result (nil when nothing was sent).
function Reports.send_saved(shared, target, path)
    local f = io.open(path, "rb")
    local text = f and f:read("*a")
    if f then f:close() end
    if not text then return false, "Could not read the saved report on the tablet: " .. path end
    local kind = basename(path):match("^([A-Za-z0-9_-]+)%-%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d")
    local ok, line, result = Reports.send(shared, target, kind, text)
    if not ok then return false, line, result end
    local marked, err = Reports.mark_sent(path, result.path or result.file)
    if not marked then return false, "Sent, but could not record it on the tablet: " .. tostring(err), result end
    return true, line, result
end

function Reports.send_pending(shared, target, exclude_path)
    local sent, failed, lines = 0, 0, {}
    for _, path in ipairs(Reports.pending()) do
        if path ~= exclude_path then
            local ok, line = Reports.send_saved(shared, target, path)
            if ok then
                sent = sent + 1
            else
                failed = failed + 1
                lines[#lines + 1] = line
            end
        end
    end
    return sent, failed, lines
end

function Reports.log_text(max_bytes, settings)
    local plugin_dir = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
    local version_ok, plugin_version = pcall(dofile, plugin_dir .. "/version.lua")
    if not version_ok or not plugin_version then plugin_version = "development build" end
    local ok, Version = pcall(require, "version")
    local koreader = "unknown"
    if ok and type(Version) == "table" and Version.getCurrentRevision then
        local good, value = pcall(Version.getCurrentRevision, Version)
        if good and value then koreader = tostring(value) end
    end
    plugin_version = tostring(plugin_version)
    local lines = {
        "kobo-draw version: " .. plugin_version,
        "KOReader version: " .. koreader,
        "Device model: " .. tostring(Device.model or "unknown"),
        "Settings:",
    }
    if not settings then
        local shared = require("pluginshare").kobodraw
        settings = shared and shared.settings
    end
    for _, pair in ipairs(Settings.report_values(settings)) do
        lines[#lines + 1] = pair[1] .. " = " .. pair[2]
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "End of KOReader crash.log:"
    local f = io.open(Reports.log_path(), "rb")
    local tail = "crash.log is not present."
    if f then
        local size = f:seek("end") or 0
        local limit = math.max(0, tonumber(max_bytes) or size)
        local cut = size > limit
        local offset = cut and (size - limit) or 0
        local starts_at_line = false
        if cut and offset > 0 then
            f:seek("set", offset - 1)
            starts_at_line = f:read(1) == "\n"
        end
        f:seek("set", offset)
        tail = f:read("*a") or ""
        f:close()
        if cut and not starts_at_line then
            local newline = tail:find("\n", 1, true)
            tail = newline and tail:sub(newline + 1) or ""
        end
    end
    return table.concat(lines, "\n") .. "\n" .. tail
end

return Reports
