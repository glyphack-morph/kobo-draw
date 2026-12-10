// The text shown in the pictures. The excerpts are copied verbatim from this
// repository (images.lua, picturebench.lua, app/README.md and server/README.md
// as of December 2026); the rest was written for these pictures.

const EXCERPTS = {
 "LUA_DRAW": "-- The thin outline that stands in for a picture.\nfunction Images:outline(bb, renderer, x, y, w, h)\n    local color = renderer:color(Images.OUTLINE)\n    renderer:fill(bb, x, y, w, 1, color)\n    renderer:fill(bb, x, y + h - 1, w, 1, color)\n    renderer:fill(bb, x, y, 1, h, color)\n    renderer:fill(bb, x + w - 1, y, 1, h, color)\nend\n\n-- Paints the picture element `el` for `view`, inside the renderer's clip\n-- rect.\nfunction Images:draw(bb, el, view, renderer)\n    local x, y = view:to_screen(el.x, el.y)\n    x, y = round(x), round(y)\n    local W, H = round(el.width * view.scale), round(el.height * view.scale)\n    if W < 1 or H < 1 then\n        return\n    end\n    -- The part of the element inside the clip rect, in screen pixels.\n    local cx1, cy1 = max(x, renderer.cx), max(y, renderer.cy)\n    local cx2, cy2 = min(x + W, renderer.cx + renderer.cw), min(y + H, renderer.cy + renderer.ch)\n    if cx2 <= cx1 or cy2 <= cy1 then\n        return\n    end\n    -- The part of the element a copy must hold: all of it when it is small\n    -- enough, else the part on screen. In element pixels.\n    local ox, oy, w, h = 0, 0, W, H\n    if W * H > self.screen_w * self.screen_h then\n        ox, oy = max(0, -x), max(0, -y)\n        w = min(W, self.screen_w - x) - ox\n        h = min(H, self.screen_h - y) - oy\n        if w < 1 or h < 1 then\n            ox, oy, w, h = cx1 - x, cy1 - y, cx2 - cx1, cy2 - cy1\n        end\n    end\n    local copy = self.copies[el.id]\n    local fits = copy and copy.file == el.fileId and copy.W == W and copy.H == H\n    local covers = fits and copy.ox <= cx1 - x and copy.oy <= cy1 - y\n        and copy.ox + copy.w >= cx2 - x and copy.oy + copy.h >= cy2 - y\n    local quick = renderer.rough or renderer.dragging\n    if not covers and not (fits and quick) then\n        if quick then\n            self:outline(bb, renderer, x, y, W, H)\n            return\n        end\n        local src = self:decoded_bb(el.fileId)\n        copy = src and self:make_copy(el, src, W, H, ox, oy, w, h, bb:getType())\n        if not copy then\n            self:outline(bb, renderer, x, y, W, H)\n            return\n        end\n    end\n    copy.used = self:tick()\n    -- Blit the part of the copy inside the clip rect.\n    local bx1, by1 = max(cx1, x + copy.ox), max(cy1, y + copy.oy)\n    local bx2, by2 = min(cx2, x + copy.ox + copy.w), min(cy2, y + copy.oy + copy.h)\n    if bx2 > bx1 and by2 > by1 then\n        bb:blitFrom(copy.bb, bx1, by1, bx1 - x - copy.ox, by1 - y - copy.oy, bx2 - bx1, by2 - by1)\n    end\nend",
 "LUA_DRAW_LINE": 218,
 "LUA_EVICT": "-- Frees the least recently used entries of `cache` until `total` fits the\n-- budget, keeping `keep`. Returns the new total and how many entries were\n-- freed.\nlocal function evict(cache, total, budget, keep)\n    local freed = 0\n    while total > budget do\n        local oldest_key, oldest\n        for key, entry in pairs(cache) do\n            if entry ~= keep and (not oldest or entry.used < oldest.used) then\n                oldest_key, oldest = key, entry\n            end\n        end\n        if not oldest then\n            break\n        end\n        oldest.bb:free()\n        cache[oldest_key] = nil\n        total = total - oldest.bytes\n        freed = freed + 1\n    end\n    return total, freed\nend\n\n-- The decoded picture of a file id, or nil while it has no usable bytes.\nfunction Images:decoded_bb(file_id)\n    local entry = self.decoded[file_id]\n    if entry then\n        entry.used = self:tick()\n        return entry.bb\n    end\n    if self.failed[file_id] then\n        return nil\n    end\n    local path = self.file_path(file_id)\n    local data = path and self.read(path)\n    local ok, bb = false, nil\n    if data then\n        ok, bb = pcall(self.decode, data)\n    end\n    if not (ok and bb) then\n        self.failed[file_id] = true\n        if not data and self.on_missing then\n            self.on_missing(file_id)\n        end\n        return nil\n    end\n    entry = { bb = bb, bytes = bb_bytes(bb), used = self:tick() }\n    self.decoded[file_id] = entry\n    local freed\n    self.decoded_bytes, freed = evict(self.decoded, self.decoded_bytes + entry.bytes, self.decoded_budget, entry)\n    self.evicted_decoded = self.evicted_decoded + freed\n    return bb\nend",
 "LUA_EVICT_LINE": 119,
 "LUA_LAYOUT": "-- Canvas boxes (at zoom 1 from the origin) for pictures of the given\n-- sizes, { { w, h }, ... }: the first half, rounded up, stacked on the\n-- first screen below TOP, smaller when they would not fit; the rest\n-- stacked just below the first screen at their own size, so a pan down\n-- brings them into view. Returns a list of { box = { x1, y1, x2, y2 },\n-- on_screen = bool }.\nfunction PictureBench.layout(sizes, sw, sh)\n    local out = {}\n    local n = #sizes\n    local first = math.ceil(n / 2)\n    local gap, top = PictureBench.GAP, PictureBench.TOP\n    local fitted = {}\n    local stack = 0\n    for i = 1, n do\n        local w, h = PictureBench.fit_size(sizes[i][1], sizes[i][2], sw, sh)\n        fitted[i] = { w, h }\n        if i <= first then\n            stack = stack + h + (i > 1 and gap or 0)\n        end\n    end\n    local room = sh - top - gap\n    local shrink = stack > room and room / stack or 1\n    local y = top\n    for i = 1, first do\n        local w, h = floor(fitted[i][1] * shrink), floor(fitted[i][2] * shrink)\n        local x = floor((sw - w) / 2)\n        out[i] = { box = { x, y, x + w, y + h }, on_screen = true }\n        y = y + h + floor(gap * shrink)\n    end\n    y = sh + gap\n    for i = first + 1, n do\n        local w, h = fitted[i][1], fitted[i][2]\n        local x = floor((sw - w) / 2)\n        out[i] = { box = { x, y, x + w, y + h }, on_screen = false }\n        y = y + h + gap\n    end\n    return out\nend",
 "LUA_LAYOUT_LINE": 159,
 "MD_PICTURES": "## Pictures\n\nA note can hold pictures (Excalidraw image elements): the Mac screen picture, pictures added on the computer in the live page or Excalidraw, and pictures added by code (see below). The note file keeps only their metadata in its files map; the bytes sit next to it as <notes folder>/<note id>.files/<file id>.png or .jpg, so saving a note never rewrites them. A picture may be PNG or JPEG, at most 16 MB and 4096 by 4096 pixels, the hub's limits.\n\n- Drawing: each picture is decoded once and scaled once per zoom; panning and zooming show a thin grey outline in its place until the gesture ends. A picture whose bytes have not arrived yet shows as the same outline. A selected picture being moved follows the pen with the copy already scaled; while one is resized its outline stands in, and it is scaled once when the pen lifts.\n- Pictures are locked (the tablet stores them with locked set to true and keeps it so; a picture added unlocked on the computer follows the same rules): eraser strokes, hold to select and the lasso tap pass through them. The lasso selects a picture when the loop goes round all of it (see Use); it then moves, resizes with its proportions kept and deletes (Delete on the top bar or in the selection's menu), each one undo step that syncs as an update or a delete.\n- Hold the eraser (the eraser end or the eraser key) still on a picture for half a second to remove it: the topmost picture under the point where it touched down goes as one undo step of its own and syncs like any delete, and only its area is drawn again. The eraser must stay within the hold to select distance (20 pixels) and must not have erased anything in that contact; once it moves further it only erases for the rest of the contact, so an eraser stroke never removes a picture. The timer runs without new pen samples, as hold to select does. Removing a Mac screen picture this way takes Hide screen off the side bar.\n- The header of a book card (its label, quote and picture) is never selected and never removed by the eraser. The Draw on it picture and the Mac screen picture are.\n- Sync: the bytes go over a second encrypted connection to the paired Mac with the same token and pinned certificate as the strokes, one picture at a time and only while the pen is away. After every reconnect the tablet sends the pictures the hub says it lacks and fetches the pictures its notes show that it lacks. See server/README.md, Pictures, for the wire format.\n- Deleting a note deletes its pictures. A picture no element shows any more is deleted the next time the note is opened.\n- Export from the notes list writes the pictures into the .excalidraw file as data URLs, so it opens with them on excalidraw.com.\n\nFor code inside the plugin, the open canvas (Canvas.current()) has:\n\n- canvas:add_image(data, opts): adds a picture from PNG or JPEG bytes. opts.box = { x1, y1, x2, y2 } is the canvas box it is stretched over (default: its pixel size, at most 80 percent of the view, centred in the view); opts.at = \"bottom\" puts it below everything (\"top\", the default, above); opts.role sets customData.kobodraw_role; opts.replace_role removes the pictures of that role in the same change; opts.file_id reuses a file id; opts.custom adds customData fields. One undoable change that syncs. Returns the element, or nil and why not.\n- canvas:add_image_bb(bb, opts): the same from a KOReader BlitBuffer, written as PNG first.\n- canvas:remove_pictures(role): removes the pictures of a role as one undoable change.",
 "MD_REPORTS": "### Reports\n\nThe tablet's Speed test and Picture speed test make plain text reports. When a hub is reachable the tablet sends the report to the hub, which saves it as a file on the Mac, so you can copy the text from there. The Speed test sends kind \"speed\", the Picture speed test kind \"pictures\" (saved as reports/pictures-YYYYMMDD-HHMMSS-TABLET.txt); the hub takes any kind that follows the rule below, so a new kind needs no hub change.\n\n- On a stroke connection after hello, live or a short session, the tablet sends {\"t\":\"report\",\"kind\":\"speed\",\"text\":\"...\"}. Only a connection whose hello carried a known token may send it, like every other line; a report as first line, or after a hello with an unknown token, is never saved, and a forgotten tablet's report is not applied.\n- kind is 1 to 32 letters, digits, dashes and underscores. text is UTF-8, at most 1 MiB (1048576 bytes). A larger text or a bad kind is refused and nothing is written. The 64 MiB line limit leaves ample room for a 1 MiB text with its JSON escapes.\n- The hub saves the text as <data-dir>/reports/KIND-YYYYMMDD-HHMMSS-TABLET.txt, with the time in UTC and TABLET the tablet's name with every character other than letters, digits, dash and underscore made a dash, at most 32 characters (its id when nothing is left). A name that exists gets -2, -3 and so on before .txt. The file is written atomically with mode 0600 in a folder of mode 0700. The hub keeps the 50 newest reports and deletes older ones when it saves a new one. It logs \"KIND report from tablet NAME saved to PATH (N bytes)\", for example \"speed report from tablet NAME saved to PATH (N bytes)\".\n- The hub answers on the same connection with {\"t\":\"report_saved\",\"kind\":\"speed\",\"file\":\"<file name>\",\"path\":\"<absolute path on the Mac>\"}, or with {\"t\":\"report_saved\",\"kind\":\"speed\",\"error\":\"<why>\"} when the report was too large, its kind was bad or the file could not be written.\n- welcome carries \"reports\":true. A tablet never sends a report to a hub without it.\n- A report is not a note change. It is not sent to viewers and does not touch notes, kobodraw.updated or the active note.",
 "MD_LIVE": "## The live page\n\nOpen it from the Hammerspoon chooser with Open live page, or start the hub with -open. Both open http://localhost:8787/ with the local key in the part after #, which the page saves and removes from the address bar. -open does it through a small file in the data folder, so the key never appears in a process argument. Opening http://localhost:8787/ without a saved key shows a box that asks for it; kobodraw-hub token prints it.\n\n- It shows the note the tablet has open, and strokes appear while you draw.\n- Notes opens a list of all notes. Click one to show it instead of the tablet's note.\n- Follow tablet goes back to showing whatever the tablet shows.\n- Follow view makes the page scroll and zoom along with the tablet.\n- Edit copy opens the note in a normal, editable Excalidraw. Changes there never go back to the tablet. Use the Excalidraw menu to save them as a file.\n- .excalidraw and .svg download the current note.\n\nThe page loads Excalidraw from esm.sh, so the Mac needs internet access the first time the page opens. Code from esm.sh runs inside the page and could read its saved key, so this trusts esm.sh.\n\nThe page only works on this Mac. Port 8787 is not on the network."
};

// The Markdown note of the text editor: YAML front matter, a heading and a
// paragraph. {red:...}, {yellow:...} and {blue:...} mark the words with a
// squiggly underline (spelling, a lint warning, an unknown word).
const NOTE_MD = `---
title: Picture speed test on the {blue:Libra} Colour
date: 2026-12-10
{yellow:tags}: [kobo, pictures, benchmark]
---

# What the pan does
One finger drags 1.5 screens down in 1.5 {red:secnods}, then back up.
Pictures below have no scaled copy yet, so the lift decodes them.`;

// Terminal sessions. {g:...} green, {r:...} red, {y:...} yellow, {b:...}
// blue, {c:...} cyan, {m:...} magenta, {d:...} dim, {B:...} bold.
const PROMPT = '{g:~/kobo-draw} {b:(bench-pictures)} {B:$} ';
const PROMPT_SERVER = '{g:~/kobo-draw/server} {b:(bench-pictures)} {B:$} ';

const TERMINAL_TESTS = `${PROMPT}luajit app/kobodraw.koplugin/tests/run.lua images
test_images.lua
  {g:ok}   a picture is decoded once and scaled once per zoom
  {g:ok}   only the part inside the clip rect is blitted
  {r:FAIL} a picture larger than the screen is scaled only where it shows
       {d:tests/test_images.lua:84: expected 1264, got 2528}
  {g:ok}   missing bytes draw an outline and are asked for once
  {g:ok}   rough frames never scale: an outline stands in
  {g:ok}   caches stay inside their budgets and free() frees all

5 passed, {r:1 failed}
${PROMPT}luajit app/kobodraw.koplugin/tests/run.lua images
test_images.lua
  {g:ok}   a picture is decoded once and scaled once per zoom
  {g:ok}   only the part inside the clip rect is blitted
  {g:ok}   a picture larger than the screen is scaled only where it shows
  {g:ok}   missing bytes draw an outline and are asked for once
  {g:ok}   rough frames never scale: an outline stands in
  {g:ok}   caches stay inside their budgets and free() frees all

{g:6 passed}, 0 failed
${PROMPT}git log --oneline -6
{y:963d17e} {c:(HEAD -> bench-pictures, pictures)} README, help, start question
{y:dfa0be4} Picture speed test: your pictures in runs of 1 and 10
{y:c39ce18} Picture speed test: the pan line mentions pictures below
{y:ec4e344} Picture speed test: panel done in the summary
{y:0247479} Panel model: colour waveforms when the screen shows colour
{y:d97f5f4} Picture speed test: a PNG with alpha, a JPEG, a larger Mac capture
${PROMPT}cd server && go test ./...
{g:ok}  	kobodraw/cmd/kobodraw-hub	0.002s
{g:ok}  	kobodraw/internal/auth	0.029s
{g:ok}  	kobodraw/internal/excalidraw	0.004s
{g:ok}  	kobodraw/internal/hub	17.744s
{g:ok}  	kobodraw/internal/note	0.005s
{g:ok}  	kobodraw/internal/protocol	0.003s
{g:ok}  	kobodraw/internal/store	0.013s
?   	kobodraw/web	{d:[no test files]}
${PROMPT_SERVER}`;

const TERMINAL_HUB = `${PROMPT_SERVER}go run ./cmd/kobodraw-hub -open
{d:2026/12/10 09:12:03} hub listening on 127.0.0.1:8787 (live page)
{d:2026/12/10 09:12:03} tablet port 8788, certificate {y:5f:2c:91:0e}
{d:2026/12/10 09:12:04} opened the live page
{d:2026/12/10 09:12:41} tablet {c:Libra} connected, protocol 4
{d:2026/12/10 09:12:41} sent welcome: files, reports, 2 pictures needed
{d:2026/12/10 09:12:42} {g:stored} picture 3f9a0c2e.png for note picture-notes (61 KB)
{d:2026/12/10 09:12:42} {g:stored} picture b81d77a4.png for note picture-notes (812 KB)
{d:2026/12/10 09:13:05} snapshot of picture-notes, 214 elements
{d:2026/12/10 09:14:17} {m:pictures} report from tablet {c:Libra} saved (38 KB)
{d:2026/12/10 09:15:30} add to picture-notes: 3 strokes
{d:2026/12/10 09:15:31} add to picture-notes: 1 strokes
`;

// A picture speed test report, as the window with a shadow shows it. The
// numbers are made up for the picture.
const REPORT_TEXT = `kobo-draw picture speed test, version 3
Times in ms unless marked. median / p95 / max / min / n

== Pictures ==
text editor 1280x326 PNG: 61 KB, RGB; read in 1.10 ms
  decode: median 41.0 ms, p95 44.2, max 44.2, min 40.6, n 3
  scaled copy at its size in a note, 1011x258: 23.5 ms
  scaled copy zoom 0.5, 505x129: 9.80 ms, 0.2 MB
  scaled copy zoom 2, 2022x516: 61.2 ms, 3.3 MB
Mac screen 2560x1600 PNG: 812 KB, RGB; read in 6.30 ms
  decode: median 402 ms, p95 415, max 415, min 398, n 3
  scaled copy at its size in a note, 1011x632: 118 ms

== Run 2 of 8: 1 text screenshot ==
add 1 (text editor 1280x326 PNG, on screen): 98.0 ms
open: first full paint after 512 ms
pan down 1.5 screens: 9 frames in 1.52 s (6.10 per s)
  render per frame: median 61.0 ms, p95 88.0
  frame work: median 92.0 ms, p95 120
  lift to the final screen: redraw 140 ms
pinch zoom in to 2x: 6 frames in 0.81 s
move a picture: lasso around text editor 1280x326 PNG
memory: VmRSS 96 MB (+14 MB since the start)
  decoded pictures 1.2 MB of 64.0 MB (1)`;

const REPORT_FILES = [
  'pictures-20261210-091417-Libra.txt',
  'pictures-20261209-201502-Libra.txt',
  'speed-20261209-195833-Libra.txt',
  'speed-20261207-102211-Libra.txt',
  'pictures-20261206-171940-Libra.txt',
  'speed-20261203-083015-Libra.txt',
  'speed-20261128-220147-Libra.txt',
];

// File trees of the code editors.
const TREE = [
  [0, 'folder', 'KOBO-DRAW', true],
  [1, 'folder', 'app', true],
  [2, 'folder', 'kobodraw.koplugin', true],
  [3, 'folder', 'icons'],
  [3, 'folder', 'tests'],
  [3, 'lua', 'book.lua'],
  [3, 'lua', 'canvas_pictures.lua'],
  [3, 'lua', 'canvas_widget.lua'],
  [3, 'lua', 'crop.lua'],
  [3, 'lua', 'excalidraw.lua'],
  [3, 'lua', 'geometry.lua'],
  [3, 'lua', 'image_files.lua'],
  [3, 'lua', 'images.lua', 'active'],
  [3, 'lua', 'ink.lua'],
  [3, 'lua', 'lasso.lua'],
  [3, 'lua', 'main.lua'],
  [3, 'lua', 'pacing.lua'],
  [3, 'lua', 'perf.lua'],
  [3, 'lua', 'picturebench.lua'],
  [3, 'lua', 'picturebench_ui.lua'],
  [3, 'lua', 'render.lua'],
  [3, 'lua', 'selection.lua'],
  [3, 'lua', 'store.lua'],
  [3, 'lua', 'sync.lua'],
  [3, 'lua', 'toolbar.lua'],
  [2, 'md', 'README.md'],
  [1, 'folder', 'hammerspoon'],
  [1, 'folder', 'server'],
  [1, 'file', 'install.sh'],
  [1, 'file', 'LICENSE'],
  [1, 'md', 'README.md'],
];

// Notes in the notes list of the larger screen capture.
const NOTE_LIST = [
  ['Picture notes', 'Today, 09:15', '214 elements, 2 pictures'],
  ['Pan and zoom ideas', 'Today, 08:40', '96 elements'],
  ['Hub protocol sketch', 'Yesterday', '310 elements, 1 picture'],
  ['Reading: chapter 4', 'Tuesday', 'book card, 41 elements'],
  ['Shopping list', 'Monday', '18 elements'],
  ['Refresh modes', '2 Dec', '150 elements, 3 pictures'],
  ['Lasso and selection', '28 Nov', '77 elements'],
  ['Weekly plan', '25 Nov', '64 elements'],
  ['Colour test page', '21 Nov', '33 elements, 1 picture'],
];
