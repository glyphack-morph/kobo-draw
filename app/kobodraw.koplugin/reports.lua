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

function Reports.save(text, kind)
    local stem, err = report_name(kind)
    if not stem then return nil, err end
    local dir = Reports.dir()
    util.makePath(dir)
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

local function ledger_path()
    return Reports.dir() .. "/sent.lua"
end

local function read_ledger()
    local f = io.open(ledger_path(), "rb")
    if not f then return {} end
    local data = f:read("*a") or ""
    f:close()
    local sent, pos = {}, 1
    while pos <= #data do
        local nl = data:find("\n", pos, true) or (#data + 1)
        local line = data:sub(pos, nl - 1)
        local name_len, start = line:match("^#(%d+):()")
        if not name_len then return {} end
        name_len = tonumber(name_len)
        local name = line:sub(start, start + name_len - 1)
        local marker = start + name_len
        local path_len, path_start = line:sub(marker):match("^#(%d+):()")
        if not path_len then return {} end
        path_len = tonumber(path_len)
        path_start = marker + path_start - 1
        local remote = line:sub(path_start, path_start + path_len - 1)
        if path_start + path_len - 1 ~= #line then return {} end
        sent[name] = remote
        pos = nl + 1
    end
    return sent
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

function Reports.send_pending(shared, target, exclude_path)
    local sent, failed, lines = 0, 0, {}
    for _, path in ipairs(Reports.pending()) do
        if path ~= exclude_path then
            local f = io.open(path, "rb")
            local text = f and f:read("*a")
            if f then f:close() end
            if not text then
                failed = failed + 1
                lines[#lines + 1] = "Could not read saved report: " .. path
            else
                local kind = basename(path):match("^([A-Za-z0-9_-]+)%-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]%-[0-9][0-9][0-9][0-9][0-9][0-9]")
                local ok, line, result = Reports.send(shared, target, kind, text)
                if ok then
                    local marked, err = Reports.mark_sent(path, result.path or result.file)
                    if marked then sent = sent + 1 else failed = failed + 1; lines[#lines + 1] = tostring(err) end
                else
                    failed = failed + 1
                    lines[#lines + 1] = line
                end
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
