--[[
The plugin and a real hub: run by tests/real/run.sh like places.lua
(drive.lua has the input and the helpers), on Alice.pdf in a KOReader home
of its own. run.sh builds the hub, starts it with a data folder and an
export folder of its own and pairs with it; nothing is faked but the pen.

Checks the two halves of the sync (sync.lua): Sync notes now and the
welcome bring both sides to the same note, and while the canvas is
connected only the changes travel, whatever is drawn, erased or undone.

Environment: KOBODRAW_HUB_STATE (the pairing fakedevice -pair saved),
KOBODRAW_HUB_URL, KOBODRAW_HUB_DATA and KOBODRAW_HUB_EXPORT (its folders).
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Device = require("device")
local UIManager = require("ui/uimanager")
local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local ltn12 = require("ltn12")

local T = D.T
local SW, SH = Device.screen:getWidth(), Device.screen:getHeight()
local data, export = os.getenv("KOBODRAW_HUB_DATA"), os.getenv("KOBODRAW_HUB_EXPORT")

local function read(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("*a")
    f:close()
    return s
end

-- Waits until cond() gives something and returns it: the hub and the
-- sockets take real time, at most 15 seconds here.
local function wait_for(what, cond)
    for _ = 1, 300 do
        local got = cond()
        if got then return got end
        D.wait_real(0.05)
    end
    error("waited 15 seconds for " .. what, 2)
end

local function main(ui)
    local plugin = ui.kobodraw
    local Canvas = require("kobodraw.canvas_widget")
    local Ink = require("kobodraw.ink")
    local Tls = require("kobodraw.tls")
    local codec = require("kobodraw.jsoncodec")
    local shared = plugin.shared
    local store, settings, sync = shared.store, shared.settings, shared.sync
    local pairing = assert(codec.decode(read(os.getenv("KOBODRAW_HUB_STATE"))))
    local token = read(data .. "/local-token"):gsub("%s", "")

    -- Every line of the stroke connection, as { kind, note id }.
    local lines = {}
    local push = Tls.Outbox.push
    Tls.Outbox.push = function(self, chunk)
        for line in chunk:gmatch("[^\n]+") do
            local msg = assert(codec.decode(line))
            lines[#lines + 1] = { msg.t, msg.t == "note" and msg.note.kobodraw.id or msg.note }
        end
        return push(self, chunk)
    end
    -- The kinds of the lines sent since line `from`, in order, each once
    -- when they repeat.
    local function sent(from)
        local out = {}
        for i = from, #lines do
            if out[#out] ~= lines[i][1] then out[#out + 1] = lines[i][1] end
        end
        return table.concat(out, " ")
    end
    -- How many whole notes went since line `from` (default: ever). Sync
    -- notes now sends on the same connection code, so its notes count too.
    local function wholes(from)
        local n = 0
        for i = from or 1, #lines do
            if lines[i][1] == "note" then n = n + 1 end
        end
        return n
    end

    -- The hub's copy of a note, or nil.
    local function on_hub(id)
        local body = {}
        local _, code = http.request{ url = os.getenv("KOBODRAW_HUB_URL") .. "/api/notes/" .. id .. ".excalidraw",
            headers = { Authorization = "Bearer " .. token }, sink = ltn12.sink.table(body) }
        return code == 200 and Ink.note_from_table(codec.decode(table.concat(body))) or nil
    end
    -- Waits until the hub holds `note` as the tablet does, its updated time
    -- too.
    local function same_on_hub(note)
        local held
        local ok = pcall(wait_for, "the hub", function()
            held = on_hub(note.id)
            return held and held:sum() == note:sum() and held.updated == note.updated
        end)
        local function show(n)
            local out = {}
            for _, el in ipairs(n and n.elements or {}) do
                out[#out + 1] = string.format("%s@%.0f", el.id, el.updated)
            end
            return table.concat(out, " ") .. " updated " .. tostring(n and n.updated)
        end
        T.truthy(ok, "the tablet holds " .. show(note) .. ", the hub " .. show(held))
        return held
    end

    -- Moves element `el_id` of a note by about 40 in its export file, as the
    -- Excalidraw plugin saves it. Returns its new x, a whole number.
    local function edit_file(id, el_id)
        local path, text
        wait_for("the export file with " .. el_id, function()
            for name in lfs.dir(export) do
                -- Not the hidden file the hub is still writing.
                if name:find("^[^.].*%.excalidraw%.md$") then
                    path = export .. "/" .. name
                    text = read(path)
                    if text:find("kobodraw-id: " .. id, 1, true) and text:find('"' .. el_id .. '"', 1, true) then
                        return true
                    end
                end
            end
        end)
        local from = select(2, text:find("```json\n", 1, true)) + 1
        local to = text:find("\n```", from, true) - 1
        local doc = assert(codec.decode(text:sub(from, to)))
        local x
        for _, el in ipairs(doc.elements) do
            if el.id == el_id then
                el.x, el.updated = math.floor(el.x + 40), el.updated + 1
                x = el.x
            end
        end
        local f = assert(io.open(path .. ".new", "wb"))
        f:write(text:sub(1, from - 1), codec.encode(doc), text:sub(to + 1))
        f:close()
        assert(os.rename(path .. ".new", path))
        return x
    end

    local function close(c)
        c:onClose()
        D.wait(1)
        D.clear_popups(ui)
    end
    local function connected()
        wait_for("the connection", function() return sync:is_ready() and not sync.welcome end)
    end
    local function pen(x1, y1, x2, y2)
        D.contact(D.TOOL_PEN, 1, SW * x1, SH * y1, SW * x2, SH * y2, 12)
        D.wait_real(0.2)
    end
    local function sync_now()
        local result
        plugin:sync_notes({ on_done = function(r) result = r end })
        wait_for("Sync notes now", function() return result end)
        local stack = UIManager._window_stack
        local text = stack[#stack].widget.text or ""
        D.clear_popups(ui)
        T.truthy(result.ok, tostring(result.kind) .. " " .. tostring(result.error))
        return result, text
    end

    local id
    T.case("a change made in the Mac's file while the tablet was away comes with Sync notes now", function()
        plugin:new_note()
        D.wait(1)
        local c = Canvas.current()
        id = c.note.id
        pen(0.3, 0.3, 0.5, 0.35)
        T.eq(#c.note.elements, 1)
        close(c)
        T.eq(#lines, 0, "no hub is set yet")
        shared.macs:add({ fingerprint = pairing.fingerprint, token = pairing.token, hub = pairing.hub, host = "127.0.0.1" })
        settings:set("hub_port", tonumber(pairing.addr:match("%d+$")))
        plugin:use_hub("127.0.0.1")
        local result = sync_now()
        T.eq(result.sent .. " sent, " .. result.merged .. " merged", "1 sent, 0 merged")
        T.eq(wholes(), 1, "the new note went once")
        local note = store:load(id)
        same_on_hub(note)

        local el = note.elements[1]
        local x = edit_file(id, el.id)
        wait_for("the hub to read the file", function() return on_hub(id).by_id[el.id].x == x end)
        T.eq(on_hub(id).updated, note.updated, "the note's own time does not show the change")
        result = sync_now()
        T.eq(result.sent .. " sent, " .. result.merged .. " merged", "1 sent, 1 merged")
        T.eq(wholes(), 2, "the note the Mac changed went once")
        note = store:load(id)
        T.eq(note.by_id[el.id].x, x, "the change is in the tablet's file")
        same_on_hub(note)
        local text
        result, text = sync_now()
        T.eq(result.sent, 0)
        T.eq(wholes(), 2, "nothing went when both were the same")
        T.truthy(text:find("hold the same notes", 1, true), text)
    end)

    -- The first line sent after the note opened.
    local c, opened
    T.case("a box deleted and put back with undo lies under the handwriting on the hub too", function()
        opened = #lines + 1
        plugin:open_note(id)
        connected()
        c = Canvas.current()
        D.wait_real(0.5)
        T.eq(wholes(opened), 0, "agreed on without sending the note")
        c:on_button("rectangle")
        c.state.style.backgroundColor = "#ffc9c9"
        pen(0.3, 0.5, 0.7, 0.7)
        c:on_button("pen")
        pen(0.35, 0.55, 0.65, 0.6)
        local box, stroke = c.note.elements[2], c.note.elements[3]
        T.eq(box.type .. " " .. stroke.type, "rectangle freedraw")
        same_on_hub(c.note)
        c:on_button("eraser")
        pen(0.4, 0.68, 0.41, 0.68)
        T.eq(c.note.by_id[box.id], nil, "the eraser took the box")
        T.truthy(c.note.by_id[stroke.id], "and left the stroke")
        same_on_hub(c.note)
        c:on_button("undo")
        local held = same_on_hub(c.note)
        T.eq(held.elements[2].id .. " " .. held.elements[3].id, box.id .. " " .. stroke.id)
        c:on_button("redo")
        c:on_button("undo")
        held = same_on_hub(c.note)
        T.eq(held.elements[2].id, box.id)
        c:on_button("pen")
    end)

    T.case("while connected no whole note goes, however long it takes", function()
        local from = #lines + 1
        for _ = 1, 3 do
            pen(0.2, 0.8, 0.5, 0.85)
            D.wait(25)
        end
        same_on_hub(c.note)
        T.eq(wholes(opened), 0)
        T.truthy(sent(from):find("begin", 1, true), sent(from))
    end)

    T.case("a change made in the Mac's file shows on the open canvas", function()
        local el = c.note.elements[1]
        local x = edit_file(id, el.id)
        wait_for("the change on the canvas", function() return c.note.by_id[el.id].x == x end)
        same_on_hub(c.note)
        T.eq(wholes(opened), 0)
    end)

    T.case("undo puts back what was moved on the tablet, also after a change of the Mac's", function()
        local a, b = c.note.elements[2], c.note.elements[3]
        c:replace_elements({ { old = b, new = require("kobodraw.excalidraw").moved(b, 20, 20, c.note:now_ms()) } })
        same_on_hub(c.note)
        local x = edit_file(id, a.id)
        wait_for("the change on the canvas", function() return c.note.by_id[a.id].x == x end)
        c:on_button("undo")
        same_on_hub(c.note)
        T.eq(wholes(opened), 0)
    end)

    T.case("closed and connected again, the two find nothing to send", function()
        close(c)
        local from = #lines + 1
        plugin:open_note(id)
        connected()
        D.wait_real(0.5)
        T.falsy(sent(from):find("note", 1, true), sent(from))
        T.truthy(sync.agreed[id], "agreed on")
        close(Canvas.current())
        T.eq(sync_now().sent, 0)
    end)

    T.case("the sync before sleep brings a change of the Mac's when nothing changed on the tablet", function()
        local note = store:load(id)
        local el = note.elements[1]
        local x = edit_file(id, el.id)
        wait_for("the hub to read the file", function() return on_hub(id).by_id[el.id].x == x end)
        local from = #lines + 1
        -- What the sleep runs (KoboDraw:send_before_sleep), whatever the
        -- setting says.
        local result = plugin:send_quietly{ limit = 10 }
        T.eq(tostring(result.ok) .. " " .. tostring(result.reason) .. " " .. result.sent, "true nil 1")
        T.eq(wholes(from), 1, "the note went once")
        note = store:load(id)
        T.eq(note.by_id[el.id].x, x, "the change is in the tablet's file")
        same_on_hub(note)
        T.eq(sync.state, "off", "no connection stays open")
        T.eq(plugin:send_quietly{ limit = 10 }.sent, 0, "and nothing goes the next time")
    end)

    T.case("nothing was logged as an error by the plugin", function()
        T.eq(#D.plugin_errors(), 0, table.concat(D.plugin_errors(), "\n"))
    end)
end

D.run("hub.lua", 2, main)
