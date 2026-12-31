--[[
What changed in a note since its file was written whole: one line per
autosave in <id>.excalidraw.changes beside it (Store:save_changes), so a
pause of the pen writes the new stroke and not the whole note.

A line is the note's document as the note file holds it, but with only the
elements that are new or changed, in drawing order, and with `changes`:
  after  for each of these elements the id of the one right below it, ""
         for one at the bottom
  gone   the ids of the elements that went away
  sum    Note:sum of the note file the lines were written for

note.saved is what the two files hold together: els, the elements in
order, sum as above, and bytes, the length of the file of changes. An
element is never changed in place, a change makes a new copy, so comparing
els with the note's elements finds every change, whoever made it. The one
exception is Note:revive, which puts the element in saved.revived.
]]

local Ink = require("kobodraw.ink")
local codec = require("kobodraw.jsoncodec")

local Changes = {}

-- Makes `saved` hold `list`, the elements as they were just written.
function Changes.remember(saved, list)
    local els = saved.els
    for i = 1, math.max(#els, #list) do
        els[i] = list[i]
    end
    saved.revived = {}
end

-- note.saved of a note whose file was just written or read whole; `sum` is
-- its Note:sum.
function Changes.saved(note, sum)
    local saved = { els = {}, sum = sum, bytes = 0 }
    Changes.remember(saved, note:document_elements())
    return saved
end

-- The elements and the `changes` of the line that takes `saved` to `list`.
-- Only what lies between the first and the last difference is looked at by
-- id: a stroke on top of a big note costs one pass over two lists.
function Changes.since(saved, list)
    local els, revived = saved.els, saved.revived
    local function same(i, j)
        return els[i] == list[j] and not revived[els[i]]
    end
    local first, old_last, last = 1, #els, #list
    while first <= old_last and first <= last and same(first, first) do
        first = first + 1
    end
    while old_last >= first and last >= first and same(old_last, last) do
        old_last, last = old_last - 1, last - 1
    end
    local at = {}
    for i = first, old_last do
        at[els[i].id] = i
    end
    local elements, after, gone, kept = {}, {}, {}, 0
    for j = first, last do
        local el = list[j]
        local i = at[el.id]
        at[el.id] = nil
        if i and i > kept and same(i, j) then
            kept = i
        else
            elements[#elements + 1] = el
            after[#after + 1] = j > 1 and list[j - 1].id or ""
        end
    end
    for id in pairs(at) do
        gone[#gone + 1] = id
    end
    return codec.array(elements), { after = codec.array(after), gone = codec.array(gone), sum = saved.sum }
end

-- The elements `list` with those of one line put in.
local function apply(list, line)
    local out, going = {}, {}
    for _, id in ipairs(line.changes.gone) do
        going[id] = true
    end
    for _, el in ipairs(line.elements) do
        going[el.id] = true
    end
    for _, el in ipairs(list) do
        if not going[el.id] then
            out[#out + 1] = el
        end
    end
    for i, el in ipairs(line.elements) do
        local below, pos = line.changes.after[i], #out
        while pos > 0 and out[pos].id ~= below do
            pos = pos - 1
        end
        -- On top when the one below it is not there (a file of another program).
        table.insert(out, (pos > 0 or below == "") and pos + 1 or #out + 1, el)
    end
    return out
end

-- What the later of two copies of a note decides.
local HEAD = { "name", "view", "app_state", "book", "page", "restored" }

-- The note after the `lines` of its file of changes; `t` is the document of
-- its note file and `note` the note made of it. That is exactly the note as
-- it was saved last. When the note file is not the one the lines were
-- written for (another program wrote it, or a power cut came between a
-- whole save and the removal of the lines) the file is merged in after that
-- as a copy from the hub is (Note:merge_document): the later copy of each
-- element stays, so no ink of either is lost. The price is that a change
-- undone right before such a power cut is back: nothing tells an undone
-- stroke from one an older Draw did not see. nil and an error when the lines
-- make no note.
function Changes.fold(note, t, lines, clock)
    local last, list = lines[#lines], note:document_elements()
    for _, line in ipairs(lines) do
        list = apply(list, line)
    end
    local ours = last.changes.sum == note:sum()
    last.elements = list
    local out, err = Ink.note_from_table(last, clock)
    if out and not ours then
        for _, k in ipairs(note.updated >= out.updated and HEAD or {}) do
            out[k] = note[k]
        end
        t.kobodraw.id = out.id
        out:merge_document(t)
    end
    return out, err
end

return Changes
