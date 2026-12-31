--[[
Texts the user sees about the hub connection: why the tablet stopped
connecting, how a pairing ended, what Test connection found, why a Mac
screen picture did not load, and how Sync notes now went. Also the texts
of Share by email: the subject and body of the email, and what came of
sending it. And those for a stored note that cannot be read or made, for
notes beside a page in a book without fixed pages, and for a number a
setting does not take.
]]

local _ = require("gettext")
local T = require("ffi/util").template

local DeletedNotes = require("kobodraw.deleted_notes")

local Messages = {}

-- Why the stroke connection stopped, by the sync client's block reason.
-- host is the hub address in use.
local BLOCK = {
    not_paired = function()
        return _("This tablet is not paired with a Mac. Tap Pair with Mac in Draw > Settings > Mac.")
    end,
    unknown_mac = function(host)
        return T(_("This tablet is not paired with the Mac at %1. Tap Pair with Mac in Draw > Settings > Mac."), host)
    end,
    no_tls = function()
        return _("This KOReader has no TLS support (LuaSec is missing), so the tablet cannot talk to the hub. Update KOReader.")
    end,
    cert_changed = function(host)
        return T(_("The certificate of the Mac at %1 changed, so the tablet stopped connecting. This happens when the hub's data folder was reset, or when another computer answers at this address. Pair with the Mac again, or tap the sync cell to try once more."), host)
    end,
    denied = function()
        return _("This Mac forgot this tablet. Pair again.")
    end,
}

-- True for a reason that stops all connecting until the tablet pairs again
-- or the problem is fixed.
function Messages.is_block(reason)
    return BLOCK[reason] ~= nil
end

function Messages.block(reason, host)
    local text = BLOCK[reason]
    if text then
        return text(host or _("this address"))
    end
    return T(_("The tablet stopped connecting: %1"), tostring(reason))
end

-- A wait in seconds as words: seconds below two minutes, minutes above.
local function duration(seconds)
    seconds = math.max(1, math.ceil(tonumber(seconds) or 60))
    if seconds >= 120 then
        return T(_("%1 minutes"), math.ceil(seconds / 60))
    end
    return T(_("%1 seconds"), seconds)
end

-- How a pairing that did not end in paired went, by the result's reason.
local PAIR_FAILED = {
    declined = function()
        return _("Pairing was declined on the Mac.")
    end,
    wrong_code = function()
        return _("The Mac says the code did not match. Pair again and type the code exactly as the tablet shows it.")
    end,
    timeout = function()
        return _("Nobody typed the code on the Mac in time. Pair again.")
    end,
    busy = function()
        return _("The Mac is pairing with another tablet right now. Try again in a minute.")
    end,
    wait = function(result)
        return T(_("The Mac only asks once a minute. Try again in %1."), duration(result.seconds))
    end,
    not_armed = function()
        return _("The Mac is not ready to pair. On the Mac, choose Pair a tablet in the KoboDraw panel or run kobodraw-hub pair, then tap Pair with Mac again.")
    end,
    closed = function(result)
        return T(_("Pairing is closed on the Mac after three tries that did not work. It opens again in %1, or when the hub restarts."), duration(result.seconds))
    end,
    mismatch = function()
        return _("The code did not match. Pair again and type the code exactly as the tablet shows it. If it keeps failing, type the Mac's address under Hub address instead of letting the tablet find the Mac.")
    end,
    connect = function(result)
        return T(_("Could not reach the hub.\n%1"), tostring(result.error))
    end,
    lost = function()
        return _("The hub closed the connection before pairing finished.")
    end,
    no_answer = function()
        return _("The hub stopped answering. Pair again.")
    end,
    bad_reply = function()
        return _("The hub sent something the tablet does not understand. Check that the hub and the plugin are up to date.")
    end,
}

-- The message for a finished pairing: { ok, pairing } or { ok = false,
-- reason, seconds, error }.
function Messages.pair_result(result)
    if result.ok then
        local hub = result.pairing.hub
        if hub then
            return T(_("Paired with %1."), hub)
        end
        return _("Paired with the Mac.")
    end
    local text = PAIR_FAILED[result.reason]
    if text then
        return text(result)
    end
    return T(_("Pairing failed: %1"), tostring(result.reason))
end

-- What to do when no Mac answers the search of the network.
local function no_mac_answered()
    return _("No Mac answered on this network. Check that the Mac is awake, that the hub runs on it (a hub from before this version does not answer) and that both are on the same Wi-Fi. Some routers keep such questions from reaching a Mac on a cable; then type the address.")
end

-- One hub found on the network, as a line to pick: its name, address and
-- whether this tablet is paired with it. hub is { ip, name }.
function Messages.hub_choice(hub, paired)
    local name = hub.name or _("A Mac")
    if paired then
        return T(_("%1 at %2 (paired)"), name, hub.ip)
    end
    return T(_("%1 at %2 (not paired)"), name, hub.ip)
end

-- Why Find the Mac on this network found nothing. result is the search
-- result { hubs, error }.
function Messages.find_none(result)
    if result.error then
        return T(_("The tablet could not ask the network. Check that Wi-Fi is on.\n%1"), tostring(result.error))
    end
    return no_mac_answered()
end

-- Why Pair with Mac could not start: `failure` says what was wrong with
-- the address set, followed by why the network gave no Mac to pair with.
function Messages.pair_none(failure, result)
    local why
    if result.error then
        why = T(_("The tablet could not ask the network for a Mac either.\n%1"), tostring(result.error))
    elseif #result.hubs > 0 then
        why = _("No Mac on this network has pairing open. Open pairing on the Mac first: choose Pair a tablet in the KoboDraw panel, or run kobodraw-hub pair. Then tap Pair with Mac again.")
    else
        why = no_mac_answered() .. "\n" .. _("Open pairing on the Mac first: choose Pair a tablet in the KoboDraw panel, or run kobodraw-hub pair. Then tap Pair with Mac again.")
    end
    return failure .. "\n\n" .. why
end

-- The message for Test connection. `where` is { host, port }; result.mac
-- is the paired Mac that answered, when one did.
function Messages.test_result(result, where)
    if result.ok then
        local hub = result.mac and result.mac.hub
        return T(_("Connected to %1 at %2:%3.\nIt holds %4 notes."),
            hub or _("the hub"), where.host, where.port, result.notes)
    end
    if BLOCK[result.kind] then
        return Messages.block(result.kind, where.host)
    end
    if result.kind == "tls" then
        return T(_("The hub at %1:%2 did not finish a secure connection. Check that the hub is up to date.\n%3"),
            where.host, where.port, tostring(result.error))
    end
    if result.kind == "bad_reply" then
        return T(_("The hub at %1:%2 answered something the tablet does not understand. Check that the hub and the plugin are up to date.\n%3"),
            where.host, where.port, tostring(result.error))
    end
    return T(_("Could not reach the hub at %1:%2.\n%3"), where.host, where.port, tostring(result.error))
end

-- Why a Mac screen picture did not load, from a fetch failure { kind,
-- error } that is not a blocked state.
function Messages.background_failure(failure)
    if failure.kind == "missing" then
        return _("The Mac has no screen picture for this note.")
    end
    return _("Could not load the Mac screen.")
end

-- The name of the Mac a sync talks to: the one that answered, else the one
-- expected at the address (`where.hub`), else a generic name.
local function mac_name(result, where)
    return (result and result.mac and result.mac.hub) or where.hub or _("the Mac")
end

-- Shown while Sync notes now opens its connection. `where` is { host,
-- hub }, hub being the name of the Mac expected there, or nil.
function Messages.sync_connecting(where)
    return T(_("Connecting to %1 at %2..."), mac_name(nil, where), where.host)
end

-- Shown while Sync notes now waits for Wi-Fi to come on. `where` as for
-- sync_connecting.
function Messages.sync_waiting(where)
    return T(_("Waiting for Wi-Fi to send notes to %1…"), mac_name(nil, where))
end

-- Shown while Sync notes now sends `total` notes to the Mac named `hub`.
function Messages.sync_sending(total, hub)
    if total == 1 then
        return T(_("Sending 1 note to %1..."), hub or _("the Mac"))
    end
    return T(_("Sending %1 notes to %2..."), total, hub or _("the Mac"))
end

-- Wi-Fi was turned on for Sync notes now but did not connect.
function Messages.sync_no_wifi()
    return _("Wi-Fi did not connect, so no notes were sent. Check Wi-Fi and try again.")
end

-- The title of "which Mac" after a sync found no Mac answering at the
-- address in use. `where` as for sync_connecting.
function Messages.sync_where(where)
    if where.hub then
        return T(_("%1 at %2 does not answer. Sync with which Mac?"), where.hub, where.host)
    end
    return T(_("Nothing answers at %1. Sync with which Mac?"), where.host)
end

-- How many notes came back from the hub with changes made on the Mac.
local function merged_text(result)
    if result.merged == 1 and result.sent == 1 then
        return "\n" .. _("It came back with changes made on the Mac, which are now on the tablet too.")
    end
    if (result.merged or 0) > 0 then
        return "\n" .. T(_("%1 of them came back with changes made on the Mac, which are now on the tablet too."), result.merged)
    end
    return ""
end

-- How many notes did not go because their files broke after they were
-- listed (unreadable), or "".
local function unreadable_text(result)
    local n = result.unreadable or 0
    if n == 1 then
        return "\n" .. _("1 note cannot be read, so it was not sent; the notes list marks it.")
    end
    if n > 1 then
        return "\n" .. T(_("%1 notes cannot be read, so they were not sent; the notes list marks them."), n)
    end
    return ""
end

-- How many notes went to Recently deleted because their files were
-- deleted on the Mac (deleted), or "".
local function deleted_text(result)
    local n = result.deleted or 0
    if n == 1 then
        return "\n" .. _("1 note deleted on the Mac is in Recently deleted.")
    end
    if n > 1 then
        return "\n" .. T(_("%1 notes deleted on the Mac are in Recently deleted."), n)
    end
    return ""
end

-- The message for Sync notes now without deleted_text.
local function sent_text(result, where, note_name)
    local name = mac_name(result, where)
    if result.ok then
        if note_name and result.ids_sent and result.sent == 1 then
            return T(_("Sent \"%1\" to %2 at %3."), note_name, name, where.host) .. merged_text(result)
        end
        if note_name and result.ids_sent then
            return T(_("Sent \"%1\" to %2 at %3, and %4 more that differed."), note_name, name, where.host,
                result.sent - 1) .. merged_text(result) .. unreadable_text(result)
        end
        if note_name and result.sent == 0 and (result.unreadable or 0) > 0 then
            return T(_("\"%1\" cannot be read any more, so it was not sent. The notes list marks it."), note_name)
        end
        -- With note_name: the note itself was deleted on the Mac.
        if result.sent == 0 and ((result.unreadable or 0) > 0 or note_name and (result.deleted or 0) > 0) then
            return T(_("Nothing was sent to %1 at %2."), name, where.host) .. unreadable_text(result)
        end
        if result.sent == 0 and result.sums == false then
            return T(_("No notes were sent to %1 at %2. The hub on this Mac is older than Draw on the tablet, so changes made on the Mac are not looked for. Update the hub: run the install line on the Mac again, then choose Restart hub in the KoboDraw panel."),
                name, where.host)
        end
        if result.sent == 0 and (result.pictures or 0) > 0 then
            return T(_("The notes on %1 at %2 and on the tablet were the same, but the Mac lacked some pictures. Pictures sent: %3."), name, where.host,
                result.pictures)
        end
        if result.sent == 0 then
            return T(_("%1 at %2 and the tablet hold the same notes. There was nothing to send."), name, where.host)
        end
        if result.sent == 1 then
            return T(_("Sent 1 note to %1 at %2."), name, where.host) .. merged_text(result) .. unreadable_text(result)
        end
        return T(_("Sent %1 notes to %2 at %3."), result.sent, name, where.host) .. merged_text(result)
            .. unreadable_text(result)
    end
    if BLOCK[result.kind] then
        return Messages.block(result.kind, where.host)
    end
    -- Nobody answering (kind connect) is asked as a question instead
    -- (sync_where).
    if (result.sent or 0) > 0 then
        return T(_("The connection to %1 broke after %2 of %3 notes. Tap Sync notes now again to send the rest.\n%4"),
            name, result.sent, result.total, tostring(result.error))
    end
    if result.kind == "lost" then
        return T(_("%1 at %2 stopped answering, so no notes were sent. Try again; if it keeps failing, restart the hub.\n%3"),
            name, where.host, tostring(result.error))
    end
    return Messages.test_result(result, where)
end

-- The message for Sync notes now. `where` is { host, port, hub }; result
-- is what SyncClient:sync returned. note_name names the one note that was
-- asked for from the notes list (ids_sent: it went), or is nil.
function Messages.sync_result(result, where, note_name)
    return sent_text(result, where, note_name) .. deleted_text(result)
end

-- Why a note file did not load, by the kind Store:load gives; err is its
-- error.
local UNREADABLE = {
    open = function(err) return T(_("the file cannot be opened (%1)"), err) end,
    empty = function() return _("the file is empty") end,
    json = function(err) return T(_("the file is cut short or damaged (%1)"), err) end,
    invalid = function(err) return T(_("the file is not a Draw note (%1)"), err) end,
}

-- A stored note that could not be loaded (Store:load's kind and error, and
-- the path of its file), when it is opened, renamed, exported, shared or
-- sent, or tapped in the notes list: what is wrong, that the file stays as
-- it is, and what can be done.
function Messages.note_unreadable(kind, err, path)
    if kind == "missing" then
        return _("This note is not on the tablet any more.")
    end
    if kind == "format" then
        return T(_("This note was saved by a newer version of Draw, so this version cannot open it. Update Draw (Draw menu, Update), then open it again.\n\nIts file stays on the tablet as it is:\n%1"),
            path)
    end
    local why = UNREADABLE[kind] or UNREADABLE.invalid
    return T(_("This note cannot be read: %1.\n\nIts file stays on the tablet as it is:\n%2\nDraw does not change it. Copy it to a computer over USB to look at it. If the note went to the Mac before, the hub there keeps a copy of it."),
        why(tostring(err)), path)
end

-- "the notes of N pages": the page notes that go with a book's note.
function Messages.pages_phrase(n)
    return n == 1 and _("the notes of 1 page") or T(_("the notes of %1 pages"), n)
end

-- The question before notes are deleted: `text` asks it, and this adds
-- where they go. n: how many (one or more).
function Messages.delete_question(text, n)
    return text .. "\n" .. T(n == 1
        and _("The note goes to Recently deleted, where you can restore it for %1 days. The Mac keeps its copy.")
        or _("The notes go to Recently deleted, where you can restore them for %1 days. The Mac keeps its copies."),
        DeletedNotes.DAYS)
end

-- The question before the file of a note that cannot be read is deleted.
function Messages.delete_unreadable(name)
    return T(_("Delete the note \"%1\" from this device?\nIts file goes to Recently deleted as it is, where you can restore it for %2 days. If the note went to the Mac before, the Mac keeps its copy."),
        name, DeletedNotes.DAYS)
end

-- The question before what is in Recently deleted goes for good: the note
-- `name`, or with nil all of it.
function Messages.delete_for_good(name)
    return (name and T(_("Delete \"%1\" for good?"), name) or _("Delete everything in Recently deleted for good?"))
        .. "\n" .. _("Nothing on this device brings it back. Copies on the Mac stay as they are.")
end

-- A note in Recently deleted that could not be restored or deleted for
-- good: it is still there.
function Messages.still_deleted(err)
    return T(_("That did not work: %1\nWhat is left is still in Recently deleted."), tostring(err))
end

-- A new note that could not be made, with why.
function Messages.note_not_made(err)
    return T(_("The new note could not be saved: %1"), tostring(err))
end

-- The note of a book opened from the notes list or Open last note while
-- the book is no longer at its place on the tablet: its own note opens
-- alone (`alone`), or there is nothing to show without the pages.
function Messages.book_gone(file, alone)
    if alone then
        return T(_("The book is not on the tablet at its old place any more, so its note opens alone, without its pages:\n%1"),
            file or "?")
    end
    return T(_("The book is not on the tablet at its old place any more, so the notes of its pages cannot show:\n%1"),
        file or "?")
end

-- A delete that stopped at a note that could not be deleted: `done` of
-- `total` went, the rest is still there. name: the note's, when one was
-- deleted alone.
function Messages.not_deleted(done, total, err, name)
    if name then
        return T(_("The note \"%1\" could not be deleted: %2"), name, tostring(err))
    end
    return T(_("Deleting stopped after %1 of %2 notes: %3\nThe other notes are still on this device."),
        done, total, tostring(err))
end

-- Draw on this page, asked for in a flowing book with two pages side by
-- side (flowing_page.lua): the title of the window that
-- offers the free sheet or a picture of the page instead.
function Messages.page_notes_mode()
    return _("This book is set to two pages side by side, so the page cannot show beside your note. To change that: bottom menu, first tab, Two Columns off.")
end

-- Draw on this page, asked for while KOReader lays a flowing book out
-- again after a change.
function Messages.page_notes_rendering()
    return _("The book is still being laid out again after a change. Draw on this page works once that is done, in a few seconds.")
end

-- Draw on this page on a page where notes written in another layout of
-- the book now lie (page_overlay.lua, moved).
function Messages.page_notes_moved()
    return _("Notes written on this page with another layout of the book (font, margins or the like). They open on a picture of the page as it was.")
end

-- A book opened from the notes list (PageNotes.open_written) whose free
-- sheet is empty while pages have ink that cannot show now: KOReader is
-- laying the book out again; two pages side by side.
function Messages.book_pages_rendering()
    return _("The book is being laid out again after a change. The pages you wrote on show here once that is done, in a few seconds.")
end

function Messages.book_pages_mode()
    return _("You wrote on pages of this book, and this is its empty free sheet. The pages cannot show here while the book is set to two pages side by side. To change that: bottom menu, first tab, Two Columns off.")
end

-- The pen on the page switched by a gesture, to `mode` ("write" or
-- "highlight").
function Messages.page_pen(mode)
    return mode == "highlight" and _("The pen highlights the words it goes over.") or _("The pen writes on the page.")
end

-- `n` pages of another layout hold something that has no place in the one
-- shown: ink that does not know its word, or a picture
-- (PageNotes.tell_unplaced, tell_gained).
function Messages.ink_not_placed(n)
    local first = n == 1 and _("Some of what is on 1 page was written or placed with another layout and cannot follow the text.")
        or T(_("Some of what is on %1 pages was written or placed with another layout and cannot follow the text."), n)
    return first .. " " .. _("It is kept: Draw > Notes in this book lists it, and it shows on the page again when the book has that layout again.")
end

-- Pen writes on the page, while the book shows no page the ink can go
-- on (scroll mode, two pages side by side, laid out again, a PDF
-- reflowed): said once, and the pen does what it does in KOReader. In
-- scroll mode (`scrolls`) the canvas is the way to write.
function Messages.page_ink_unready(scrolls)
    if scrolls then
        return _("The pen does not write on the page while the book is set to scroll. Draw on this page in the Draw menu opens the note of the page.")
    end
    return _("The pen writes on the page only with one page on the screen in page mode, and not on a reflowed PDF. Until then it does what it does in KOReader.")
end

-- A stroke written on the page could not be saved into the page's note.
function Messages.page_ink_not_saved(err)
    return T(_("What you wrote on the page could not be saved yet: %1\nIt stays on the page and saving is tried again every few seconds until KOReader closes."), tostring(err))
end

-- A note of a page of a flowing book made with another layout, which has
-- no picture of its page.
function Messages.no_page_picture()
    return _("This note was made with another layout of the book (font, margins or the like), and no picture of its page was kept, so it shows on white.")
end

-- The Highlighter (canvas_highlight.lua): the stroke went over no text.
function Messages.no_text_to_highlight()
    return _("No text under the stroke, so nothing was highlighted.")
end

-- The pen as a highlighter (PageInk:highlight): the book was laid out again
-- while the pen was down, so the stroke lies on other words now.
function Messages.highlight_relaid()
    return _("The page was laid out again while you drew, so nothing was highlighted. Draw over the words again.")
end

-- KOReader took no highlight for the words under the stroke.
function Messages.highlight_not_kept()
    return _("KOReader could not add the highlight. Draw over the words again.")
end

-- Share by email.

-- The subject of a shared note: its name, marked when only a selection
-- goes.
function Messages.share_subject(name, selection)
    if not name or name == "" then
        name = _("Note")
    end
    if selection then
        return T(_("%1 (selection)"), name)
    end
    return name
end

-- The one line of the email's body. `changed` is the note's last change
-- as text.
function Messages.share_body(name, changed, selection)
    if not name or name == "" then
        name = _("Note")
    end
    if selection then
        return T(_("A selection from %1, last changed %2, sent from Draw on the Kobo."), name, changed)
    end
    return T(_("%1, last changed %2, sent from Draw on the Kobo."), name, changed)
end

function Messages.email_test_subject()
    return _("Test from Draw on the Kobo")
end

function Messages.email_test_body()
    return _("This test email was sent by Draw on the Kobo. Email works.")
end

function Messages.email_not_set_up()
    return _("Email is not set up yet. The mail server, port, account and app password are needed (see Help, Email). Open the email settings now?")
end

function Messages.email_bad_from(from)
    return T(_("%1 is not an email address. Set the From address in the email settings."), from)
end

function Messages.email_bad_to(part)
    if part == "" then
        return _("Type at least one address to send to.")
    end
    return T(_("%1 is not an email address."), part)
end

-- Wi-Fi turned on for a tap that needs the network is still connecting
-- from an earlier request, and KOReader dropped this one.
function Messages.wifi_busy()
    return _("Wi-Fi is still connecting from an earlier request. Try again in a moment.")
end

function Messages.email_no_wifi()
    return _("Wi-Fi did not connect, so nothing was sent. Check Wi-Fi and try again.")
end

function Messages.email_wifi_busy()
    return _("Wi-Fi is still connecting from an earlier request, so nothing was sent. Try again in a moment.")
end

function Messages.email_nothing()
    return _("There is nothing to share: the note is empty.")
end

-- Bytes as megabytes with one decimal.
local function mb(bytes)
    return string.format("%.1f", (tonumber(bytes) or 0) / (1024 * 1024))
end

function Messages.email_too_large(bytes)
    return T(_("The email would be %1 MB, more than mail servers take. Share a selection, or a note with fewer or smaller pictures."), mb(bytes))
end

-- A server's answer: its code and text.
local function answer(result)
    local text = result.reply or result.error or ""
    if result.code then
        return T("%1 %2", result.code, text)
    end
    return text
end

-- What came of sending an email, by Smtp.send's result. where: { host,
-- port, to (the list of addresses) }. test: the test email.
local EMAIL = {
    config = function(r)
        return T(_("Email is not set up completely: %1."), r.error)
    end,
    no_tls = function()
        return _("This KOReader has no TLS support (LuaSec is missing), so it cannot send email safely. Nothing was sent.")
    end,
    no_ca = function()
        return _("The tablet has no list of trusted certificates (KOReader's data/ca-bundle.crt is missing), so it cannot check the mail server. Nothing was sent.")
    end,
    resolve = function(r, w)
        return T(_("The mail server %1 was not found (%2). Check the Mail server setting and Wi-Fi."), w.host, r.error)
    end,
    connect = function(r, w)
        return T(_("Could not connect to %1 on port %2 (%3). Check Mail server, Port and Wi-Fi."), w.host, w.port, r.error)
    end,
    timeout = function(_r, w)
        return T(_("The mail server %1 did not answer in time on port %2. Check Wi-Fi, and that Security matches the port: SSL/TLS for 465, STARTTLS for 587. Nothing was sent."), w.host, w.port)
    end,
    tls = function(r, w)
        return T(_("The secure connection to %1 failed (%2). Check that Security matches the port: SSL/TLS for 465, STARTTLS for 587. Nothing was sent."), w.host, r.error)
    end,
    cert = function(r, w)
        return T(_("The certificate of %1 is not trusted (%2), so nothing was sent. Check the tablet's date and time; on a public network someone may be in between."), w.host, r.error)
    end,
    hostname = function(r, w)
        return T(_("The certificate of %1 is not for that name (%2), so nothing was sent. Check the Mail server setting."), w.host, r.error)
    end,
    no_starttls = function(_r, w)
        return T(_("The mail server %1 does not offer STARTTLS on port %2, so nothing was sent. Try Security SSL/TLS with port 465."), w.host, w.port)
    end,
    no_auth = function(r)
        return T(_("The mail server offers no way to log in with a password (%1). Nothing was sent."), r.error)
    end,
    auth = function(r)
        return T(_("The mail server did not accept the account and app password (%1). Check both; for Gmail the app password, not the normal password, is needed. Nothing was sent."), answer(r))
    end,
    app_password = function()
        return _("The mail server wants an app password. For Gmail: turn on 2-Step Verification, make an app password in the Google account and enter it as App password. Nothing was sent.")
    end,
    auth_other = function(r)
        return T(_("The mail server refused the login: %1. Nothing was sent."), answer(r))
    end,
    sender = function(r)
        return T(_("The mail server refused the sender %1: %2. Check the From address. Nothing was sent."), r.address or "", answer(r))
    end,
    recipient = function(r)
        return T(_("The mail server refused the address %1: %2. Nothing was sent."), r.address or "", answer(r))
    end,
    too_large = function(r)
        return T(_("The email is too large for the mail server (%1). Share a selection, or a note with fewer or smaller pictures."), answer(r))
    end,
    server = function(r)
        return T(_("The mail server answered: %1. Nothing was sent."), answer(r))
    end,
    lost = function(r)
        return T(_("The connection to the mail server broke off (%1). Nothing was sent."), r.error or "")
    end,
    unsure = function()
        return _("The mail server did not confirm the email. It may or may not have been sent: check the inbox before you send it again.")
    end,
}

function Messages.email_result(result, where, test)
    if result.ok then
        local to = table.concat(where.to or {}, ", ")
        if test then
            return T(_("Test email sent to %1. Check that it arrived."), to)
        end
        return T(_("Sent to %1."), to)
    end
    local text = EMAIL[result.kind]
    if text then
        return text(result, where)
    end
    return T(_("Sending failed: %1"), result.error or result.kind or "")
end

-- Why a number setting refused what was typed, from its rule in
-- Settings.NUMBERS. label is the setting's name in the menu.
function Messages.number_refused(label, rule)
    local what
    if rule.max then
        what = T(_("a whole number from %1 to %2"), rule.min, rule.max)
    elseif rule.whole then
        what = T(_("a whole number of %1 or more"), rule.min)
    else
        what = T(_("a number above %1, like 2.5"), rule.above)
    end
    return T(_("%1 takes %2. Nothing was saved."), label, what)
end

return Messages
