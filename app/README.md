# Draw plugin for KOReader (device side)

This is the tablet part of kobo-draw. It is a KOReader plugin for the Kobo Libra Colour with the Kobo Stylus 2. It gives you an infinite white canvas for handwritten notes. Every note is saved on the device as an Excalidraw file and streams live to the hub on your Mac while Wi-Fi is on.

## What you need

- A Kobo Libra Colour running KOReader 2026.07 or newer. Older versions lack the stylus callback the plugin depends on.
- A Kobo Stylus 2.
- For syncing: the hub running on your Mac, the tablet on the same Wi-Fi network, and a KOReader build with LuaSec (TLS). Official KOReader builds have it.

## Install

1. Connect the Kobo to your computer with USB.
2. From the project folder run mise run app:install. It copies the whole kobodraw.koplugin folder to /Volumes/KOBOeReader/.adds/koreader/plugins. The result must be .adds/koreader/plugins/kobodraw.koplugin/main.lua. The tests folder inside it is not needed on the device, but it does no harm.
3. Restart KOReader (top menu, then the exit entry, then restart).
4. Open the main menu (tap the top of the screen), go to the tools tab, then Draw, at the top of the list. Draw puts itself first on the first page of the tools tab. The Draw menu has New note, Open last note, Notes, Sync notes now, all settings below them, then Speed test and Help at the end. Help explains every setting on the tablet itself.
5. If KOReader is older than 2026.07, opening a note shows a message that this KOReader has no stylus support. Update KOReader first.

## Use

- Open last note opens the last note you used. When there is none, it opens the notes list.
- The pen writes. Fingers move around: one finger drags the canvas, two fingers pinch to zoom, a two finger tap undoes.
- Hold the side button of the pen and move the pen to drag the canvas.
- Flip the pen and use the eraser end to erase with the current eraser mode.
- A note opens with only two small arrows in the top left corner. Tap the one pointing right, with a finger or the pen, to open the top bar; tap the one pointing down to open the side bar. Each arrow turns around while its bar is open and closes it again.
- The top bar holds every drawing tool: pen, Select, eraser (a mode button appears next to it), rectangle, diamond, ellipse, line, arrow, text, colour, width, Style, Delete, undo, redo. The buttons show icons, which are SVG files in the plugin's icons folder; a button whose file is missing shows its name instead.
- Snap a stroke to a shape (like the reMarkable): draw with the pen, then keep it down and still at the end for 0.6 seconds (a resting pen may wander 10 pixels). A nearly straight stroke becomes a line between its ends; a closed stroke becomes the rectangle, ellipse or diamond that fits it best, in the pen's colour and width and the current Style. The freehand ink on screen gives way to the shape at once and the live stroke is withdrawn from the hub. A line's far end then follows the pen until it lifts; a closed shape stays as recognised. Lifting adds one normal Excalidraw element, one undo step. Nothing happens when the fit is poor. The stroke must have run 60 pixels (three times the hold slop, so holding still to select is never mistaken for it) and the shape must be at least 40 pixels; write in box mode never snaps. The rules, all in snap.lua: the stroke is trimmed of the resting jitter at both ends and resampled to 64 evenly spaced points; a line strays at most 7% of its length from the straight line between its ends and is at most 1.2 times as long as it; a closed stroke has its ends at most 20% of its length apart, turns at least 288 degrees around the middle of its box and has a short side at least 12% of the long side, and its points lie on average at most 7.5% of the mean half side from the outline of the best shape, with at most 10% of them further than 20%. Turn it off with Snap shapes when the pen rests.
- Rest the pen on something for half a second to select it (a shape without a fill by its outline; the pen finds anything within about 2 mm). A dashed frame with a square on each corner appears. Keep the pen down and drag to move it right away, drag inside the frame later to move it again, drag a corner square to resize it, and touch anywhere outside the frame to drop the selection. Resting the pen outside the frame selects what lies there instead. On a small selection the middle always moves it; the corner squares can be grabbed from just outside the frame. Colour, width and Style change the selected item too, and Delete on the top bar removes it as one undo step (Delete is greyed out while nothing is selected). The eraser end and the eraser key erase while something is selected as well: the selection is dropped the moment the eraser touches, so its frame goes even when the selected item itself is erased. Locked elements (locked set to true, such as images placed on the computer) are never selected.
- Select (the lasso on the top bar) selects several things at once: draw a loop around them. A thin black line follows the pen (drawn like live ink, only on screen) and the area is redrawn when the pen lifts. The loop is closed with a straight line from its last point to its first. A pen stroke, line or arrow is inside when at least half of its points are (judged by up to 24 points spread along it); a rectangle, diamond, ellipse, text or image when the middle of its box is. Text inside a shape comes with its shape and is never picked alone, and any member of a group brings the whole group. The selection then moves, resizes, restyles and deletes like any other. A tap (a loop smaller than 24 pixels both ways) selects the item under the pen like a hold does, or drops the selection on empty space. Inside the frame or on a corner square the pen still moves or resizes; outside it a new loop replaces the selection. The rules live in lasso.lua.
- Send a selection to the Mac: while something is selected, a small button with three dots (a white box with a thin black border, 56 pixels square) sits outside the frame above its top right corner, clear of the corner square. Without room there (screen edge, the open top bar, the corner toggles) it goes below the bottom right corner, and it always stays inside the drawable area; when there is room in neither place it sits at the top of the drawable area. It hides while a move or resize shows and in write in box mode, and it belongs to the selection's screen area, so whatever wipes the frame wipes it too. A pen that goes down on it acts as a button (it opens the menu when it lifts on the button, and never moves, resizes, lassos or drops the selection); a finger tap opens the menu too, except while Lock is on. The menu has two entries. Share by email sends the selected elements and the texts inside selected shapes as an email (see "Share by email" below). Send to computer asks the hub to save the selected elements and the texts inside selected shapes as an SVG picture and an .excalidraw file in its clips folder, or an .excalidraw.md file when the hub runs with -obsidian (see server/README.md, Clips). The selection stays. A toast then gives the file name the Mac saved, or why it did not: not connected (nothing is sent and nothing is kept for later), not paired, a hub too old for clips (its welcome lacks clips), the Mac's reason, or no answer within 6 seconds. The toast waits while the pen is near. The code is in canvas_clip.lua; the button's place and hit test are in selection.lua.
- Groups work as in Excalidraw. Every element keeps Excalidraw's groupIds list (deepest group first). Selecting any member of a group selects every element of its outermost group, and move, resize, colour, width and Style apply to all of them. The stroke and pixel erasers still act on single elements; the pieces the pixel eraser leaves stay in the stroke's groups. Groups made on the computer arrive with the elements and are kept on every path (save, sync, snapshots, the hub).
- Write in a box: select a rectangle, diamond or ellipse (rest the pen on its outline), then tap twice quickly with the pen inside the frame (two taps under 0.4 s each, the second within 0.4 s of the first lift and within about 3.4 mm of the first; a single tap or a drag does what it always did). The frame goes away and the view zooms so the box fills the area under the open bars, keeping its shape with a 24 pixel margin, with a white on black Done button in the top right corner. Now the pen always writes with the pen's colour and width, whatever tool is picked, and holding it still never selects. Each stroke is stored with the width divided by the zoom, so it shows as wide as normal ink while zoomed and comes out small in the box (stored widths stay between 0.1 and 4; Excalidraw stores any positive width). Every stroke gets the box's groupIds; a box without a group gets a new random group id, which it and its text take on in the same undo step as the first stroke. The eraser end still erases, fingers still pan, pinch and undo, and Turn fits the box to the turned screen. Done (pen or finger) or the back key leaves the mode: the view goes back to exactly what it was, and when ink written in the mode reaches past the outline the box (and the text in it) grows to hold it with 8 units to spare, as one undo step of its own; ink is never shrunk. Close and Notes leave the mode the same way and close the note. Doing it again on a box that already has grouped ink adds to the same group. The hub and the live page see normal stroke, add and update messages and the zoomed view; a Mac screen picture zooms with the page like the ink.
- Style opens a panel with the other Excalidraw settings: Fill, Fill style, Stroke, Sloppiness, Edges, Opacity, Arrow start and Arrow end, and the page pattern of the note (Page, below). A value applies to what you draw next and to the selected item. The tablet shows flat fills, dashes, dots, opacity and the arrowheads; fill style, sloppiness and round edges show on the computer only.
- The Page button on the side bar gives the open note a page pattern. Each tap goes one step: plain, Lined (notebook lines), millimetre paper, plain again. The button shows as pressed while the note has a pattern. Page, the last row of the Style panel, offers all of them: None, Lined, Grid, Dots and mm (millimetre paper).
- Lines are 94 canvas units apart (8 mm at zoom 1 on the 300 ppi screen), grid lines and dots 59 (5 mm). Lines are 2 pixels thick in #b4b4b4, dots 4 pixels square in #8c8c8c, at every zoom. These grey patterns are left out once their marks would lie closer than 28 pixels (zoomed out below about 0.3 for lines and 0.48 for grid and dots) and in the rough frames shown while the page is dragged.
- Millimetre paper has a line every millimetre (300 / 25.4 canvas units, a true millimetre at zoom 1), a stronger one every 5 mm and a solid one every 10 mm. Its lines are one pixel thick and made of black pixels only: one black pixel in every four, one in every two, or all of them. The fast screen updates only know black and white, so this pattern does not change while ink is written over it, and it is also drawn in the rough frames of a drag, where it moves with the page. Zoomed out, the lines that would lie closer than 8 pixels are left out (the 1 mm lines below zoom 0.68, the 5 mm lines below 0.14, all of it below 0.07) and the remaining ones take the weaker looks.
- A pattern is fixed to the canvas, so it pans and zooms with the ink. It is stored in the note's file as one word, appState.kobodrawPaper, so it adds nothing to the size of the note. The hub does not keep unknown appState fields, so the pattern stays on the tablet and never reaches the Mac or the computer's Excalidraw. It is never an element. New notes get the pattern set under Page pattern of new notes.
- Arrow start and Arrow end offer Excalidraw's arrowheads: none, arrow, triangle, triangle_outline, bar, circle (a dot), circle_outline, diamond and diamond_outline. They apply to arrows only, as in Excalidraw, and the tablet draws them at Excalidraw's size. Excalidraw has no arrowhead size setting: the size comes from the kind (arrow 25, diamond 12, the others 15 scene units, against a stroke width of 1, 2 or 4), shrinks to half of a short last segment (a quarter for diamonds), and the stroke width only adds to a dot's diameter. The cardinality (crow's foot) heads Excalidraw also has are not offered; an arrow that has one from the computer shows a plain arrowhead on the tablet.
- The side bar runs down the left edge and holds the controls: the sync cell (it shows the sync state; tap it to connect now to the Mac in use; hold it for half a second, with the pen or a finger, to pick another paired Mac from a list first; with one paired Mac holding it does the same as a tap), Lock, Mouse (only while connected to the Mac, or while mouse mode is on so it can be switched off), zoom in, zoom out, Fit (shows the whole note), Home (back to the start position at normal zoom), Up and Down (scroll most of a screen in one step, with one clean refresh), Turn, Page (the page pattern: plain, lined, millimetre paper), Refresh (flashes the screen clean), Menu (its icon is a window with a black bar along the top), Mac screen (only while connected to the Mac), Hide screen (only while a Mac screen picture is shown), Notes, Share (the envelope: shares the whole note by email, see "Share by email" below; not on the card screen of a book note), Clear (empties the note; undo brings it back; its icon is a blank page with a sparkle), Delete (the trash can: deletes the note from the tablet and shows the notes list) and Close. Mouse and Mac screen appear and go as the connection comes and goes, and the side bar is laid out again; while the pen is down that waits until it lifts. Turn switches the screen between upright and sideways; sideways maps onto the whole Mac screen. With every button shown there are 20 cells: on the Libra Colour upright each is 76 pixels high, with the screen sideways they get shorter (55 pixels, around 40 pixel icons) so every button fits.
- Close leaves the note and shows a small Draw dialog with New note, Open last note, Notes, Help and Speed test, so the next note is one tap away. The back key does the same, except in write in box mode, where it only leaves that mode.
- A drag or zoom that stops without the screen reporting its end is finished by the app after 0.6 seconds, so the page never stays in the rough fast update.
- If a message pops up over the canvas, touching it with the pen closes it; that touch does not draw.
- Fingers that touch the screen while the pen is near (touching, hovering, or seen in the last 0.3 seconds) are ignored until they lift, so a resting palm never pans.
- The Notes button closes the canvas and shows the notes list. Notes in the Draw menu does the same when the menu was opened over a note (Menu on the side bar): the note is saved and closed first, so a note deleted in the list is never written back by the canvas. The list keeps the screen turned as the note had it, and a note opened from it (a tap on a note, + New note or the plus icon) opens the same way, so going from note to note never turns the screen. KOReader's own rotation comes back once: when the last note closes (Close or the back key), or when the list closes without opening a note, which then repaints the file browser or book under it with one full refresh. Long press a note there to rename, delete, export it, send it to the Mac (Send to Mac) or share it by email (Share by email). The second line of the list, Sync notes now, sends every note the Mac lacks; see "Send notes to the Mac without opening them" below.
- The third line of the notes list, Delete notes (shown when there is a note), starts select mode for deleting many notes at once. A selected note has a filled box in front of its name, the others an empty box; a tap on a note selects or unselects it. Both boxes are squares of the same width (U+25A0 and U+25A1), so the names line up. The lines above the notes become Select all (Select none when all are selected), Delete the selected notes (N) and Cancel, and the title says how many are selected. Delete asks once, then deletes the selected notes from the tablet only (the hub keeps its copies) and goes back to the normal list. Long press and the plus icon do nothing in select mode, and closing the list leaves select mode. The selection is a set of note ids: after a reload (the end of a sync) a note no longer in the list is dropped from it, so only notes shown are counted and deleted. A deleted note that Open last note would open is forgotten there, the same for deletes here and on the canvas.
- Home brings the view back to where a new note starts: canvas origin at the top left, zoom 1. Fit zooms out to show everything.
- More on some side bar buttons:
  - Mac screen: asks the Mac for a picture of the screen area under the overlay and puts it in the note under your ink. See "Mac screen picture" below.
  - Hide screen: removes that picture from the note. It only shows while the note holds one.
  - Clear: removes everything in the note after a confirmation. Undo brings it back.
  - Delete: asks, as Delete in the notes list does, then deletes the open note and its pictures from the tablet and shows the notes list, turned as the note was (as with Notes). The hub keeps its copy. The note is not saved again on the way out and is no longer the last note. It is not offered on the card screen of a book note (which shows one card of the note; the whole book note can be deleted from the whole note view or the notes list), nor when the canvas was opened without a notes list to go to.
  - Lock: stops fingers on the page. While it is on, finger drags, pinches, two finger taps and single finger taps on the page do nothing: a tap neither drops the selection, nor closes an open popup, nor offers the place of a page stamp or card header. The bars, the two corner arrows, an open popup and the Done button of write in box mode still answer fingers. The pen works as always.
  - Refresh: redraws the whole screen to wipe ghosting.
  - Menu: opens KOReader's top menu over the note, the same menu as tapping the top of the screen in the file browser or a book. Everything in it works with the pen and fingers. The frontlight and Wi-Fi controls are in that menu, so the bar has no buttons of its own for them. Closing it shows the note again. Opening a book or the file browser from it saves and closes the note; opening another note from the Draw entry closes this one first. A rotation picked in the menu stays when the note closes, also on the way through the notes list.
- To open Draw with a gesture, go to Settings, Taps and gestures, Gesture manager, pick a gesture, then General and choose "Draw: open last note".

## Notes for books

Every book can have one note of its own. All of this works only while a book is open in KOReader's reader.

- Open it: in the book, open the top menu, the tools tab, Draw, then Note for this book (the first entry while a book is open). Or put it on a corner tap or gesture: Settings, Taps and gestures, Gesture manager, pick the tap or gesture, then Reader, and choose "Draw: note for this book". The first time this creates a note named after the book's title; later it opens the same note. Close or the back key returns to the page you were reading.
- Finding the note: the note's file holds the book in its kobodraw block as `book = { title, authors = { ... }, file, id }`, where file is the book's path on the tablet and id is KOReader's partial MD5 of the file (partial_md5_checksum). The note is found by id first and then by path, so a book that was moved or renamed still finds its note; the path in the note is then brought up to date. The notes index (.index.json) keeps id and path of each book note, so finding it does not read every note. The hub gets the block with the note and shows title and author as properties in Obsidian.
- A book note is an ordinary note: it shows in the notes list and syncs and exports like any other. A new one opens showing the area above y = 0; the area from y = 0 down is where the drawings of highlights (cards, below) go.
- Page stamps: when the note is opened from the book, the plugin remembers where you are: the page number, the chapter title from the table of contents, and for reflowable books (EPUB and the like) the xpointer of the top of the page. The first stroke, shape or text you add in that session gets a small grey text element (16 units, #868e96) just above where it starts, like "Ch. The Abbey, p. 41" (chapter titles longer than 32 characters are shortened). It is an ordinary Excalidraw text element with `customData.kobodraw_ref = { file, id, title, page, xp, chapter }` (xp only for reflowable books); it joins the undo step of the element it labels. One stamp per session, none when nothing is drawn, none in write in box mode and none inside a card.
- Going back: tap a stamp with a finger. A small dialog offers "Go to p. 41". It saves and closes the note; when the reader shows that book it moves there (to the xpointer, or the page for PDFs and other page based books), after putting the place it leaves on KOReader's location stack, so KOReader's Back returns there. Otherwise it opens the book at that place. When the file is not there any more, a message says so.

### Cards: drawings on highlights

- Making one: select text in the book. The selection window has Draw note (button key 12_draw_note, added with ReaderHighlight:addToHighlightDialog). It saves a normal highlight the way KOReader's Highlight does (saveHighlight(true), so in EPUBs the selection grows to the sentence segment), gives it the note "Drawing in Draw" when it has no note yet (with the AnnotationsModified event KOReader sends for a new note, and written into the PDF when KOReader writes highlights there), adds a card to the book note and opens it. Draw note from the "..." menu of an existing highlight makes a card for that highlight.
- A card is a column of its own in the book note: left edge x, width the short side of the screen, the next card 240 units to the right of the last. Its header starts at y = 0: a grey label ("Ch. The Abbey, p. 41", 20 units) and the wrapped quote (28 units, originalText keeps the whole quote), both locked text elements. Each header element carries `customData.kobodraw_card = { id, x, w, part, hl }` (part is label, quote or picture; hl is the highlight link `{ datetime, page, pos0, pos1 }`, positions as xpointers in reflowable books and `{ x, y }` in page based ones) and `customData.kobodraw_ref` as a stamp does. The list of cards is read from these elements; nothing else stores it. The drawing area of a card starts 32 units under its header.
- The card screen: the header is pinned at the top, scaled so the column fills the screen width, and cut at 40 percent of the screen with a "More..." mark when it is longer. Under a separator, the drawing pane shows the column at the same scale and scrolls only up and down; pinch zoom, fit and zoom buttons do nothing there, Home goes to the top of the drawing area. The pen does nothing in the header. Drag frames shift only the pane's rows, so the header stays still. Tapping the header offers Go to, Show the whole quote and Whole note; Close (or back) returns to the book, or to the whole note when the card was opened from it.
- Finding a card again: tapping a highlight whose note holds "Drawing in Draw" offers Open drawing, Highlight menu and Show note (the plugin gives the reader's ReaderHighlight its own showHighlightNoteOrDialog, which falls back to KOReader's on any error or when no card matches). A highlight is matched to a card by datetime, or by positions (page too in page based books). Draw note on text that already has a card opens it, also when the selection was grown to the sentence. Draw, Drawings in this book lists the cards with their first words and page. In the whole note, a finger tap on a column's header offers Open drawing and Go to.
- Scanned PDFs: a selection without text gets a card with the label only.
- Stamps are not added inside a card's column, and not on the card screen.

### Picture cards

- Open it: Draw, Picture of this page (while a book is open), or the Dispatcher action "Draw: picture of this page" (kobodraw_page_picture) on a tap or gesture.
- After the menu or gesture is gone the plugin copies the screen into a BlitBuffer of the screen's type (blitFrom, which also undoes KOReader's software night mode inversion) and shows it full screen with a bar: a hint, Whole page and Cancel. Drag a rectangle with the pen or a finger (touch, pan and pan_release, or a fast swipe); a rectangle under 40 pixels on a side is ignored. On release the plugin asks Draw under it, Draw on it or Cancel (drag again).
- The chosen part is written as a PNG (with the BGR flag on screens that have one) into the book note's pictures, as any picture (see Pictures).
- Draw under it: the card's header is the label and the picture (part "picture" of kobodraw_card), scaled to the column width and to at most what fits in 45 percent of the screen on the card screen.
- Draw on it: the header is the label only, and the picture is a locked Excalidraw image at the top of the card's drawing area, as wide as the column inside its padding.

## Mac screen picture

Open the side bar and tap Mac screen. The Mac takes a picture of the screen area the overlay covers and the tablet puts it in the note, so you can draw on top of what the Mac shows. It needs the hub connected, the Hammerspoon overlay running on the Mac and Allow screen pictures turned on in the KoboDraw chooser there (it is off until you turn it on); otherwise a message says what is missing.

Step by step:

1. Mac screen remembers the part of the page the tablet shows right now and sends screenshot to the hub, which passes it to the overlay.
2. The overlay captures the screen inside its frame and posts the PNG to the hub, which keeps it as the note's background and tells the tablet with a background line naming the picture's file id.
3. Once the pen is away the tablet downloads the PNG on a second short encrypted connection (the screen waits, at most about 10 seconds per step) and stores it next to the note.
4. The picture becomes an Excalidraw image element below everything, stretched over the part of the page remembered in step 1. It is locked, with customData.kobodraw_role "screen". An earlier Mac screen picture is removed in the same step, so one undo brings the old one back.
5. The tablet tells the hub it placed the picture (taken), so the hub does not offer it again.

From then on the picture is part of the note like the ink: it moves and zooms with the page, the eraser and hold to select leave it alone, it is saved, synced to the Mac and exported. Hide screen removes it (undo brings it back), and so does Clear tablet background on the Mac. After Turn the picture stays where it was on the page; ask for a new one to match the Mac again.

## Pictures

A note can hold pictures (Excalidraw image elements): the Mac screen picture, pictures added on the computer in the live page or Excalidraw, and pictures added by code (see below). The note file keeps only their metadata in its files map; the bytes sit next to it as <notes folder>/<note id>.files/<file id>.png or .jpg, so saving a note never rewrites them. A picture may be PNG or JPEG, at most 16 MB and 4096 by 4096 pixels, the hub's limits.

- Drawing: each picture is decoded once and scaled once per zoom; panning and zooming show a thin grey outline in its place until the gesture ends. A picture whose bytes have not arrived yet shows as the same outline.
- Pictures are locked: the eraser and hold to select pass through them.
- Sync: the bytes go over a second encrypted connection to the paired Mac with the same token and pinned certificate as the strokes, one picture at a time and only while the pen is away. After every reconnect the tablet sends the pictures the hub says it lacks and fetches the pictures its notes show that it lacks. See server/README.md, Pictures, for the wire format.
- Deleting a note deletes its pictures. A picture no element shows any more is deleted the next time the note is opened.
- Export from the notes list writes the pictures into the .excalidraw file as data URLs, so it opens with them on excalidraw.com.

For code inside the plugin, the open canvas (Canvas.current()) has:

- canvas:add_image(data, opts): adds a picture from PNG or JPEG bytes. opts.box = { x1, y1, x2, y2 } is the canvas box it is stretched over (default: its pixel size, at most 80 percent of the view, centred in the view); opts.at = "bottom" puts it below everything ("top", the default, above); opts.role sets customData.kobodraw_role; opts.replace_role removes the pictures of that role in the same change; opts.file_id reuses a file id; opts.custom adds customData fields. One undoable change that syncs. Returns the element, or nil and why not.
- canvas:add_image_bb(bb, opts): the same from a KOReader BlitBuffer, written as PNG first.
- canvas:remove_pictures(role): removes the pictures of a role as one undoable change.

## Set the hub address and pair

1. Start the hub on the Mac. It prints the addresses the tablet can use, for example 192.168.1.20.
2. On the Kobo, open the Draw menu, then Hub address, then Find the Mac on this network. The tablet asks the Wi-Fi network which hubs are there (about 2 seconds) and lists each one with its name, its address and whether this tablet is paired with it; tap one to make it the hub address. When it finds nothing (an old hub, or a router that keeps broadcasts from a Mac on a cable), tap Type an address instead and type that IP address. Every address you used is kept in the list under it (the last 8); tap one to switch to it. A name like mymac.local also works, but it is looked up once each time a note opens, and the screen waits for that lookup. When Wi-Fi comes back or the lookup failed, it is looked up again only once the pen has been away for a second, retrying after 5, 15 and then every 60 seconds. An IP address avoids all of this. A changed address applies at once.
3. Leave Hub port at 8788 unless you started the hub with another TCP port.
4. On the Mac, open pairing first: pick Pair a tablet in the KoboDraw chooser (Hammerspoon), or run kobodraw-hub pair in a terminal. Pairing stays open for 3 minutes. The hub refuses every pairing request while it is not open, so a tablet that taps Pair with Mac before that says the Mac is not ready to pair.
5. Tap Pair with Mac. With no hub address set, or when the address set does not answer, the tablet first asks the network for a Mac with pairing open: with one it goes on with that Mac without asking, with several it lists them by name and address to pick from, with none it says so and reminds you to open pairing on the Mac first. Once paired, the Mac found becomes the hub address. The tablet shows a code like 7KQ2 M9XD 4RTA W8PN. The Mac asks for it (the Hammerspoon prompt, or kobodraw-hub pair in the terminal). Type it there. The tablet then says "Paired with" and the Mac's name. Cancel stops the request. Pair once with each Mac you use.
6. Tap Test connection. It says how many notes the hub holds, or why it could not connect.

How the connection is protected:

- The connection to the hub is TLS. The tablet pins each Mac's certificate when it pairs with it. On every connection it checks, before it sends anything, that the certificate belongs to one of the paired Macs.
- When pairing works, the hub gives the tablet its own token. The tablet sends the token of the Mac that answered as the first line of every connection.
- The tablet keeps one pairing per Mac. Switching between paired Macs through the hub address list needs no new pairing. Pairing again with the same Mac replaces its old pairing.
- If a certificate that belongs to no paired Mac answers, the tablet stops connecting. It says the Mac's certificate changed when a paired Mac was paired or last seen at that address (for example its hub's data folder was reset), and otherwise that the tablet is not paired with the Mac at that address. Pair with it, or tap the sync cell or pick the address again to try once more.
- If a Mac forgets the tablet, the tablet removes that pairing, says "This Mac forgot this tablet. Pair again." and stops connecting.
- Forget this Mac in the Draw menu forgets the Mac at the address in use: the one last seen there, or else the one paired there. The confirmation names it. The other pairings stay.
- While the tablet cannot connect for one of these reasons, the sync cell on the side bar shows Pair. Tap it to see why.

When the Mac's address changes:

- When a note opens, when Wi-Fi comes up and at every try after the connection failed, the tablet tries the saved address and at the same time asks the network which hubs are there: a UDP broadcast to 255.255.255.255 on the hub port (8788 unless Hub port says otherwise), sent three times within 2 seconds because such datagrams get lost. Every hub answers with its certificate fingerprint, its name, its port and whether pairing is open. The address of a hub is where its answer came from; an answer from another port is dropped, and the port in it is not used: the tablet keeps its Hub port.
- If the Mac in use (the paired Mac at the hub address) answers from another address, the next try goes there. With no paired Mac known at the hub address nothing is switched to, even when only one paired Mac answers: an answer never picks which Mac the tablet talks to. Hubs this tablet is not paired with are ignored.
- Anyone on the network can send such an answer, so it is only a hint. The connection there must show that Mac's pinned certificate, the same check as always. Only when it does is the new address used, and it is saved (as the hub address, first in the history, and as where that Mac last answered) once the pen is away from the screen. If it fails in any way the saved address stays, and the tablet does not stop connecting or show a warning; it simply tries again later, with the usual pauses of 1, 2, 5 and then 10 seconds, asking the network once per try.
- The search waits while the pen is near the screen, and only one search runs at a time. A hub from before this version does not answer, and everything works as before.

The plugin never turns Wi-Fi on by itself. If Wi-Fi is off, notes save on the device only. Tap the sync cell on the side bar to turn Wi-Fi on and connect. A message shows while it connects. When the connection comes back, every note that changed since the hub last saw it is sent again.

## Send notes to the Mac without opening them

The live connection only runs while a note is open. To send notes you finished earlier, tap Sync notes now in the Draw menu (under Notes) or on the second line of the notes list. To send one note, long press it in the notes list and tap Send to Mac.

1. When the tablet is paired with more than one Mac, a list asks which one: each paired Mac by name with its last known address, the one in use first and marked "in use". The Mac you pick becomes the hub address in use, exactly as picking its address under Hub address does. With one paired Mac nothing is asked. Not being paired, or a KOReader without TLS, is said before anything else happens.
2. If Wi-Fi is off, the tap turns it on and KOReader shows "Connecting to Wi-Fi". If it cannot connect, a message says no notes were sent.
3. A message says "Connecting to" the Mac and its address, then "Sending N notes to" the Mac. The screen waits meanwhile: at most about 5 seconds for each step of opening the connection, and about 10 seconds for each note the hub must confirm.
4. At the end a message says which Mac got how many notes, that it already had every note, or why it failed: not paired with the Mac at that address, the certificate changed, the Mac forgot this tablet, the Mac could not be reached (asleep, hub not running, other Wi-Fi), or the connection broke after some notes (tap again to send the rest).

It uses its own short connection with the same protection as the live one: the certificate must belong to a paired Mac before anything is sent, then the token of that Mac goes first. Sync notes now sends every note the Mac does not have or has an older copy of (by the note's last change time). Send to Mac sends its note even when the Mac already has it. The hub confirms every note; when it holds changes made on the Mac that the tablet's copy lacks, it answers with the merged note, which replaces the tablet's copy, and the final message says so.

## Share by email

A note, or the selection of an open note, goes out as one email with two attachments: <name>.png, a picture of it, and <name>.excalidraw, an Excalidraw file that opens on excalidraw.com with its pictures in it. The tablet sends it straight to a mail server over SMTP; the hub and the Mac are not involved. Ways in: Share (the envelope) on the side bar of an open note, Share by email in the selection's menu (the three dots button, for a lasso or a held selection), and Share by email when you hold a note in the notes list. Sharing from an open note sends what the canvas holds, so the latest strokes are in it; the note is also saved first.

1. When email is not set up (mail server, port, account or app password missing), a question says so and offers the email settings, as a list over the note.
2. A window shows To, filled in from Send to. Change it for this one email, or type several addresses with commas, then tap Send. Something that is not an address is said and the window stays.
3. When Wi-Fi is off, a window "Waiting for Wi-Fi to send to ..." with Cancel shows while KOReader turns Wi-Fi on (its own "Connecting to Wi-Fi" message shows on top, and the pen may close that one). The window keeps the pen off the note, so nothing is drawn while it waits and the sending never starts in the middle of a stroke; only Cancel closes it, and after Cancel nothing is sent even when Wi-Fi comes up later. When KOReader is still busy with an earlier connection, or Wi-Fi does not come on, one message says so (KOReader's own when it gave one).
4. "Sending to ..." shows and is painted, then the screen waits while the picture, the file and the message are made and sent. Every network step waits at most 20 seconds, except the server's replies to DATA and to the end of the message, which may take 2 minutes since the server may check the whole message first (the name lookup of the mail server is the system's and has no timeout of its own).
5. A message says it was sent (it goes after 4 seconds) or exactly what went wrong: server not found, no connection, no answer in time, Security not matching the port, a certificate not trusted or not for that name, account or app password refused (Gmail's "app password required" told apart), an address refused, the email too large, or no confirmation after the message went (then it may or may not have been sent).

What is sent:
- Subject: the note name, with " (selection)" after it for a selection. Body: one line with the note name, its last change time and "sent from Draw on the Kobo".
- Attachment names: the note name with letters of any language kept; only what file systems refuse (/ \ : * ? " < > | and control characters) becomes _, spaces and dots at the ends go, at most 100 bytes cut between characters, "note" when nothing is left (share.lua, Share.mail_name). A name that is not ASCII goes as RFC 2231 (filename*, in numbered sections when long) with an ASCII stand-in for mail programs that do not read it. Export keeps its own ASCII names.
- The picture: the elements drawn with the tablet's own renderer on white, cropped to them with a margin of 20 canvas units, without the page pattern, pictures included, in drawing order. At zoom 1, or smaller to keep the long side at most 4096 pixels and the picture at most 4 million pixels (more than a phone screen shows; the Excalidraw file keeps the full detail). The PNG is encoded straight from the picture's buffer, without a copy. Colours come out right also on a screen that takes blue, green, red (share_png.lua).
- The Excalidraw file: the shape of the hub's clips: the elements (for a selection the selected ones and the texts inside selected shapes, with references to elements left out dropped), a white background and the pictures as data URLs in the files map, no kobodraw block, no view and no page pattern.
- The message: multipart/mixed with a UTF-8 text part and base64 attachments (image/png and application/vnd.excalidraw+json), MIME encoded subject and file names when they are not ASCII (a subject too long for one line of 78 characters is encoded and folded too, and a body with a line longer than SMTP's 998 characters goes as base64, so a very long note name cannot break the message), Date and Message-ID. A message over 24 MB is refused before connecting; when the note's pictures alone would make it larger (their stored size, encoded twice: once into the Excalidraw file, once into the email), it is refused before any picture is read or anything is drawn.

The connection: SSL/TLS (TLS from the first byte, usually port 465) or STARTTLS (usually port 587, upgraded before anything else is said); there is no unencrypted choice and the login is never sent without TLS. The server's certificate chain is verified against the CA bundle KOReader uses (data/ca-bundle.crt in KOReader's folder, else the system bundle) and its subject alternative names must match the mail server name (one wildcard label allowed), before anything is sent. Login is AUTH PLAIN, or AUTH LOGIN when PLAIN is not offered. The code is in mail_mime.lua (the message), smtp.lua (the conversation) and share_ui.lua (the dialogs).

The app password is stored in the plugin's settings file on the tablet (koreader/settings/kobodraw.lua), as KOReader stores every setting, so a separate email account for the tablet is the safe choice. The plugin never shows it (the menus say only whether one is set), never writes it to the log (login lines of the SMTP conversation are logged as hidden, and only with Debug logging on) and never puts it in a message, the Speed test report or anything sent to the hub; every email setting is left out of the Speed test report. KOReader's own keyboard is another matter: with KOReader's debug logging on (Tools, More tools, Developer options, Enable debug logging) it logs every key typed, so the app password would land in crash.log one character at a time. The help says to turn it off while typing the app password.

## Settings

All of these are in the Draw menu, below New note, Open last note and Notes. Help at the end of the menu explains each one on the tablet. A setting changed while a note is open (Menu on the side bar opens KOReader's menu over the note) takes effect in that note at once, so refresh modes and widths can be tried one after another without closing it: the note, the view, the selection, undo and the updates that wait for the screen stay as they are. Only Page pattern of new notes and Open notes with the toolbar shown wait for the next note opened or created. Hub address and Hub port apply at once, Export folder at the next export.

- Hub address: IP address of the computer running the hub, with the list of addresses used before. Remove the other addresses, at the end of the list, drops every address but the one in use; the paired Macs are kept.
- Hub port: TCP port of the hub for the tablet, 8788 by default.
- Pair with Mac: shows a one-time code to type on the Mac, then stores the token and the Mac's certificate. Open pairing on the Mac first (Pair a tablet in the chooser, or kobodraw-hub pair).
- Forget this Mac: deletes the pairing of the Mac at the address in use from the tablet.
- Test connection: connects once over TLS, checks the certificate, says hello with the token and waits for the hub's answer.
- Live ink refresh: how fresh ink is pushed to the screen while you write.
  - DU: KOReader's fast refresh. This is the default and the mode confirmed to draw live and smoothly on the Libra Colour.
  - A2: KOReader's own A2 refresh, without the handwriting flag.
  - A2 pen mode: a direct driver update with the A2 waveform and the handwriting flag. On the Libra Colour the driver accepted it but showed nothing; it stays selectable for experiments, and the plugin falls back to DU if the driver refuses it.
  - UI: slower, waits for the driver, shows some colour.
- Refresh every N samples: send a refresh after this many pen samples, 100 by default, so the interval below paces the refreshes. 1 means one refresh per pen sample.
- Refresh interval (ms, 0 = off): also refresh when this much time passed since the last one, 16 by default.
- Clean refresh delay (ms): how long the pen must be away (not touching and not hovering) before the touched area gets a clean refresh. 600 by default. Coloured ink only shows in colour after this refresh. On the Libra Colour it goes straight to the display driver and does not make the plugin wait. It also waits until no update the plugin sent still runs over the area, so it never lands on the last live ink update: with a short delay such as 30 ms the clean refresh follows the last ink by about 225 ms, the time a DU update takes.
- Clean refresh of black ink: how that clean refresh is sent when only black ink is in the area.
  - Full: the default. REAGL (GLR16) as a full update: the sharpest result, but fresh ink briefly disappears and comes back.
  - Gentle: an AUTO partial update, the one KOReader uses for its own menus. Only changed pixels are driven, so the ink does not blink; faint traces of the fast refresh may stay.
  - Off: no clean refresh for black ink.
  Coloured ink, fills and a Mac screen picture always get the full colour refresh (GLRC16), because colour only appears with it.
- Pen width multiplier: device pixels per unit of stroke width at zoom 1 for pen strokes, 4.25 by default. That is how wide Excalidraw draws a pen stroke on the computer, so ink looks as heavy on the tablet as there: the widths 1, 2 and 4 draw as 4, 9 and 17 pixels.
- Shape width multiplier: the same for shapes, lines and arrows, 2 by default: 2, 4 and 8 pixels.
- Eraser radius: size of the eraser in canvas units, 12 by default.
- Default color, Default width, Text size: starting values for the pen and text tools. The toolbar changes them too and remembers your choice.
- Page pattern of new notes: None (default), Lined, Grid, Dots or Millimetre paper. Each note keeps its own pattern, changed with the Page button on the side bar or with Page in the Style panel.
- Pen key that pans: which pen key drags the canvas while held. Key 332 is the default. The other key, key 331, and an eraser end reported as its own tool type erase. See step 2 of the device checks.
- Snap shapes when the pen rests: on by default. Turns a stroke that ends with the pen held still into a line, rectangle, ellipse or diamond (see above). Applies to the next stroke.
- Pen reports no pressure: tells touch from hover with KOReader's contact id instead of pressure. Leave it off on the Libra Colour. It is always on in the KOReader emulator.
- Display power down delay (ms, 0 = off): while a note is open, the display chip stays powered this long after each update (5000 by default) so the first stroke after a pause appears sooner. The driver's previous value (normally 500) comes back when the note closes, the device sleeps, or KOReader exits, restarts or enters USB mode.
- Show pen diagnostics: off by default. Draws a small grey status line under the toolbar and writes the same line to the KOReader log every 2 seconds while the pen is used. See "Reading the pen diagnostics" below.
- Live ink in pure black: on by default. Shows ink black while you write, because the fast refresh cannot show dark grey or colour; the real colour appears with the clean refresh.
- Dither live refresh: asks the driver to dither the fast refresh. Off by default.
- Refresh while dragging the page: what shows while you drag or zoom.
  - A2, fastest (default since 0.5.3): rough frames (all ink black, no fills) sent straight to the driver on MTK Kobos, without the driver's colour processing (CFA_SKIP), which rough frames do not need. The first frame is DU, which turns the page's greys to black or white, then A2 frames. A2 took about 125 ms as an update on its own, so frames could come about twice as often as with Fast. On a Libra Colour it felt faster than Fast once the page moved (one report by hand; its frame time was never measured). If the driver refuses A2 the drag goes on with Fast. Elsewhere, and with Screen updates through KOReader, it is KOReader's DU. The A2 pen mode drag of 0.4.1 is gone; that stored value now means this mode.
  - Fast (DU): every frame is DU sent straight to the driver without the colour processing: the send call returns in about 3 ms instead of 66 ms and a full screen frame takes about 232 ms. The default before 0.5.3. If the driver refuses the flag the frame goes out again without it, and so do later frames. Elsewhere, or once the driver refuses the direct update, it is KOReader's DU.
  - DU through KOReader: the same frames with KOReader's own fast refresh, about 291 ms a frame on the Libra Colour.
  - Off: the page stays still and shows at its new place when you let go.
  Frames follow the panel: the next one goes out as soon as the panel should be done with the one before and with every other update over the page (the first frame often follows ink or a clean refresh), using estimates that the plugin corrects by asking the driver to wait for the previous update. While you only drag, each frame moves the picture already drawn and renders only the strips that came into view. When the drag ends the page is drawn again and the refresh below goes straight to the driver once the last frame is done. The old value A2 counts as Fast.
- Refresh after pan or zoom: Full flashes once and leaves a clean page (default): GC16, or GCC16 when the page holds colour. Partial does not flash but can leave faint traces: GLR16, or GLRC16 with colour. Both go straight to the driver once the last drag frame is done and drive every pixel of the screen, since the driver sends these waveforms as full updates. The Refresh button sends the same Full refresh.
- Debug logging: writes refresh and pen details to the KOReader log. Off by default.
- Boost CPU while drawing: turns on the second CPU core and the performance governor while the canvas is open. Uses more battery.
- Screen updates through KOReader (slower): off by default. On, the canvas does not open the display driver at all, so every update goes through KOReader's refresh calls and UIManager as on other devices: no CFA_SKIP, no direct clean or flashing refresh, no waits for running updates, and A2 pen mode becomes DU. A way out if the direct updates leave something unshown on a device. Switched with a note open it takes effect there at once: the canvas lets go of the driver (and puts its power down delay back) or opens it again, forgets what waited for the screen and shows the whole page again.
- Safe painting (slower): off by default. Paints strokes and fills only through KOReader's own paintRectRGB32, one call per brush square as before raster.lua existed, instead of writing into the buffer memory, and turns off moving the picture in place during drags. A way out if the fast painter crashes KOReader or paints wrong pixels on a device. Can be changed from the menu without a note open; takes effect at the next paint.
- Open notes with the toolbar shown: off by default, so a note opens with only the two arrows in the corner.
- Send pen hover to the Mac: on by default. While the pen floats above the screen, its position goes to the Mac about 30 times a second, so the Mac can show where the pen points. It only sends when the Mac asks for it. Turn it off to never send it.
- Export folder: where the Export action copies .excalidraw files. Empty means a kobodraw folder in your KOReader home folder, or /mnt/onboard/kobodraw, which you can see over USB.
- Email: the settings of Share by email, every one filled in by hand (nothing is guessed from an address). Mail server (empty by default; smtp.gmail.com for Gmail), Port (465), Security (SSL/TLS, the default, usually with 465, or STARTTLS, usually with 587), Account (the login, for Gmail the full address), From address (empty sends from the account), App password (typed in a masked field; spaces are left out, since Google shows app passwords in groups of four; the menu only says set or not set, Save with an empty field keeps it, Remove deletes it), Send to (the address the share window starts with) and Send test email (a short email without attachments to Send to, then the result or the exact problem). For Gmail: a separate Google account for the tablet, 2-Step Verification on, an app password made for it; Help on the tablet walks through it.

## Where things are stored

- Notes: koreader/kobodraw/notes/<id>.excalidraw inside KOReader's data folder (on a Kobo that is .adds/koreader/kobodraw/notes). Each file is a complete Excalidraw document. You can open it on excalidraw.com as it is. Saves are written to a temporary file, synced to storage and then renamed, so a power loss never leaves a broken note. The note also saves when KOReader enters USB mode or the device sleeps, when a dialog opens over the canvas, and at least every 30 seconds while you keep writing without a pause.
- Pictures: koreader/kobodraw/notes/<id>.files/<file id>.png or .jpg, next to their note.
- A small .index.json in the same folder caches note names, dates and picture ids so the notes list opens quickly. Deleting it is harmless.
- Settings: koreader/settings/kobodraw.lua. It also holds the email app password, in plain text like every KOReader setting.

## Run the tests on a Mac

The pure modules (geometry, note model and its spatial index, Excalidraw elements, groups, selection, lasso, shape snapping, page patterns, toolbar layout, write in box, JSON codec, protocol, store, sync client, TLS connector, pairing, the pixel painter, buffer scrolling, drag frame pacing, book notes, cards and the crop rectangle) have tests that run under plain LuaJIT. They do not need KOReader. TLS and sockets are faked. The pairing proofs are also checked against HMAC values computed with openssl, using KOReader's own sha2.lua. That check needs a KOReader clone in vendor/koreader (not included: git clone https://github.com/koreader/koreader vendor/koreader from the project folder); without it, that one test fails with a clear message.

1. Install LuaJIT: brew install luajit
2. From the project folder run: mise run app:test. Or from the plugin folder: luajit tests/run.lua
3. It prints one line per test and exits with a non zero status when any test fails. Pass a word to run only matching files, for example luajit tests/run.lua sync
4. luajit tests/bench_render.lua times rendering a dense note (full screens at three zooms, drag strips, the spatial index). It is not part of the test run. With vendor/koreader it uses KOReader's real BlitBuffer; set KOBODRAW_LIBBLITBUFFER to a libblitbuffer.so built from vendor/koreader/base/blitbuffer.c to use the C blitter as the device does.

The email tests read the messages back with Python's email package (tests/check_mime.py), so they need python3; macOS has it with the developer tools. The SMTP conversation runs against a scripted fake server (tests/fake_smtp.lua), and tests/smoke_share.lua drives Share by email from the side bar, the selection's menu and the notes list over the simulated KOReader.

The tests use the pure Lua JSON file that ships with the plugin. If lua-rapidjson is installed for LuaJIT, the JSON tests also run against it, and the plugin uses it, as it does inside KOReader.

## Measured on a Kobo Libra Colour

From the speed test reports. The driver's own time per update, from its log, for one update with nothing else running, at any size from a pen box to the full screen: A2 120 to 127 ms; DU, and AUTO on black and white, 212 to 223 ms; AUTO when grey levels changed (it picks GL16) 307 to 322 ms; GLR16 314 to 322 ms; GC16 full 401 to 410 ms; GCC16 612 to 621 ms; GLRC16 632 to 642 ms. From the moment the send call returns until the driver reports the update complete it is about 10 ms more, and that time does not grow with the area. The send call itself does the colour processing on the CPU, up to 66 ms for the full screen, and returns in about 3 ms with CFA_SKIP.

Full screen drag frames, from one send call to the next: DU straight to the driver with CFA_SKIP about 232 ms, KOReader's DU about 291 ms, A2 with the colour processing about 197 ms. A DU square and a still A2 square sent with CFA_SKIP showed correctly.

An update sent over an area where another one is still running collides: the driver holds back those pixels and redraws them later with a waveform chosen again, which on the Libra Colour was GCC16, the slowest. The plugin therefore never sends an update over an area it is still driving, except live ink, which goes out at once for latency (it only adds black ink). The update times above are the plugin's first guesses for that and are corrected by asking the driver when an update completed. The tests check the rule with a model of the panel that runs writing, Delete, deselecting, undo, erasing, moving a selection, drags, zoom and the top bar, with clean delays of 30 and 600 ms and dithering on and off, and with those and the drag refresh changed in the menu in the middle of the work, and require the panel to match a full render at the end.

## Things only the device can confirm

These are guesses from kernel sources and from other plugins until someone tries them on the tablet:

- Which tool type values arrive for the pen tip, the eraser end and the side button.
- Which of the two pen keys (key 331 or key 332) is the side button and which is the eraser end. The kernel driver says 331 is the side button and 332 the eraser; another plugin found the opposite on some pens.
- The pressure range. The kernel says 0 to 4095.
- The pen report rate.
- Which refresh mode feels best, and whether the screen keeps up with one refresh per sample.
- Whether the A2 pen mode works at all from a plugin.
- Whether drag frames with CFA_SKIP look right on a moving page (only a still DU square was tried), whether the driver ever refuses the flag, and what frame time the pacer settles on. KOReader's own code has this flag for A2 and DU switched off, with the note that on a 32 bit screen the driver seemed to pick the wrong buffer and showed garbage (framebuffer_mxcfb.lua, refresh_kobo_mtk). With the flag the driver converts the framebuffer itself instead of the colour processed copy, and takes a code path that does not rotate; KOReader sets the framebuffer upright once at start and turns the screen in software, so a turned screen should behave like the upright one, where the square showed. If Fast misbehaves, pick DU through KOReader.
- How long the frames of the A2, fastest drag mode take without the colour processing (about 135 to 140 ms is expected, never measured), and how the page looks in it after many frames. On a Libra Colour it showed a moving page and felt faster than Fast (0.5.1, by hand), which made it the default.
- Whether waiting for running updates, rather than sending over them, removes the collisions the driver log showed, and how much later the clean refresh, toolbar repaints and the first drag frame appear because of the wait. The waits come from the measured times and the driver's answers; the panel model in the tests only checks that no update is planned over a running one.
- Whether a full screen refresh that waits for live ink can be put off too long while the pen keeps writing without a pause.
- How the clean refresh after a coloured stroke looks.
- Whether the Gentle clean refresh leaves black ink clean enough, and whether Full or Gentle should be the default.
- Whether Menu over a note behaves in every case, in particular dialogs that the menu opens and a rotation picked from it.
- Whether a setting changed in the menu over an open note really shows in that note at once on the device, in particular Screen updates through KOReader switched both ways (the driver let go of and opened again, its power down delay put back and raised again), a new drag refresh or live ink refresh, the clean refresh delay while a clean refresh waits, the CPU boost and the pen diagnostics line. The simulated runs check each one; the refresh UIManager sends as the menu closes is not one the canvas knows of, so the first update after closing the menu may still land on it.
- Whether a deleted selection, a dropped selection frame and an undo leave the panel at once. They go out as a fast update followed by the clean refresh, like ink and erasing; before 0.4.1 they went through KOReader's "ui" refresh. That change was made for a report of a selection that stayed on screen after its item was deleted, and it was aimed at the wrong cause: the report was about the frame staying while the item went, which is what happened when a selected item was erased with the eraser end or the eraser key (the erase redrew only the item, and the selection lived on without elements, so the next pen contact only dropped it). Since 0.5.2 the eraser drops the selection when it touches. This is reproduced and fixed in the simulated runs; whether it was the case the report meant is not confirmed on the device.
- Whether 0.6 seconds and 10 pixels feel right for snapping a stroke to a shape, and whether a resting pen jitters more than that; whether the snap thresholds let real hand drawn shapes through and keep handwriting out.
- How the lasso line and the shape preview look with the fast refresh, and whether the area is clean after the pen lifts.
- Whether the grey page pattern (#b4b4b4 lines, #8c8c8c dots) is light enough to write on and dark enough to see after a clean refresh, and how it looks while fast refreshes (live ink, rough drag frames) briefly hide it.
- How millimetre paper looks on the panel: whether its single black pixels read as fine light lines or come out too dark or too busy next to ink, whether the colour filter of the Kaleido panel tints them, and whether it really stays as it is under live ink and in drag frames, as it does in the simulated runs. Lined is still solid grey, so the two ways of drawing a pattern can be compared on the device before one is chosen for all patterns.
- Pictures: decoding, scaling and drawing with KOReader's image code, the memory a large picture takes, and how long a picture transfer holds the screen.
- The menu button of a selection and Send to computer: how the button looks and whether 56 pixels is easy to hit with the pen and a finger, whether the menu opens above the note as in the simulated runs, whether the button is wiped from the panel in every case (select, deselect, Delete, the eraser, a move, undo, a change from the Mac, the bars opening and closing), and the whole trip to a real hub on the Mac with the toast that answers. None of it has run on the device.
- The side bar with Mouse and Mac screen only while connected: that the bar is laid out and refreshed cleanly when the connection comes and goes, also while the pen writes. A pen tap on the side bar at the moment the connection changes lands on the layout drawn at pen up, which may differ from the one under the pen (as with Hide screen before).
- How the new Menu and Clear icons and the trash can of Delete read at 40 pixels on the panel; they were only looked at in a desktop browser.
- The notes list in the note's rotation: how KOReader's Menu lays out sideways on the Libra Colour, whether the screen flashes or shows the wrong rotation for a moment when a note closes for the list, when a note opens from the list and when the list closes and the screen turns back, and how the file browser or a book looks after that. The simulated runs check the order only: the screen turns first, then a full refresh of the whole turned screen is asked for and the widget under the list is repainted in that rotation.
- That Delete on the side bar leaves nothing behind on the device: the note file, its pictures folder and the notes index entry are gone, the notes list shows above whatever lay under the note (the reader, for a book note), and the hub keeps its copy.
- That with Lock on a resting hand's taps really do nothing, and that the bars, the corner arrows, popups and Done still take finger taps.
- Share by email: never sent to a real mail server. The simulated runs use a fake server, and one run against a local test server with its own certificate authority sent a real message over TLS (both 465 and STARTTLS); Gmail itself was not tried. Not known: whether KOReader's LuaSec on the device verifies against data/ca-bundle.crt as expected and accepts Gmail's certificate; how long a large note takes to draw, encode as PNG (lodepng) and send, and whether a picture of 4 million pixels (16 MB, plus what lodepng needs to encode it) fits in memory next to an open note with pictures; whether the Wi-Fi messages and network list show above the note; and whether KOReader reports the Libra Colour's screen as blue, green, red (hasBGRFrameBuffer; KOReader then decodes pictures in that order and the share picture swaps everything back, which the simulated runs check both ways; most likely it reports red, green, blue, since KOReader does not swap its own colours either). The side bar has 20 cells now; sideways they are 55 pixels high, which still fits the 40 pixel icons.
- Finding the Mac on the network (Find the Mac on this network, Pair with Mac without an address, and the switch to a new address while a note is open). It runs in the simulated runs against fake sockets only. Not known: whether the Kobo's Wi-Fi and KOReader's LuaSocket send the broadcast at all (udp4, setoption broadcast, sendto 255.255.255.255; KOReader's Calibre plugin does the same, so it is likely) and receive the answers with timeout 0; whether macOS delivers the broadcast to the hub and whether its firewall asks again to allow the hub, now for UDP; whether macOS's Local Network permission (System Settings, Privacy & Security, Local Network) of the app that starts the hub, Hammerspoon or the terminal, blocks the hub's answers (the hub then logs "discovery: answer to ADDRESS not sent"); whether a home router passes the broadcast between Wi-Fi and a Mac on Ethernet (many do, some do not, and guest or isolated Wi-Fi never does); and whether 2 seconds with three sends is enough on a sleepy Wi-Fi.

## Reading the pen diagnostics

The line looks like: samples 512  contacts 3  pressure 0 max 2900  tool 1  key331 up key332 up  contact pressure  refresh a2_pen  sync ready

- samples: pen samples the plugin received. If it stays 0 while you move the pen, KOReader never hands the pen to the plugin: KOReader is too old, or the pen is not reported as a pen.
- contacts: pen touches the plugin saw. If samples grow but contacts stay 0, the pen is never seen as touching. Look at max: if it stays 0, the driver never reported pressure. After 40 such samples the plugin switches to the contact id by itself and the line shows "contact id, no pressure seen".
- pressure and max: the last raw pressure and the highest seen.
- tool: the tool type the touch driver last reported for the pen's slot (0 finger, 1 pen, 2 eraser). -1 means none was seen yet.
- key331 and key332: whether each pen key is held right now.
- contact: how touch is told from hover: pressure, or the contact id.
- refresh: the live ink refresh in use. "(a2_pen rejected)" means the driver refused the direct pen update and the plugin switched to DU.
- sync: off, offline, connecting, waiting or ready.
- If contacts grow but no ink shows, the drawing works and the screen refresh does not. Report the refresh part of the line and try the other refresh modes.
- Speed numbers, over the last half second, average then max in ms, shown only while there is something to count:
  - pen: time the app spends in one pen sample (the stylus callback).
  - input: age of a pen sample when the app gets it, from the kernel's event time.
  - ink: age of the newest pen sample when the live refresh with its ink goes to the screen.
  - drag: frames per second while dragging or zooming, time to draw one frame, and the frame time the app paces drags to (pacer).
  With the diagnostics off the app keeps none of these and the pen path pays one check per sample.

## Speed test

Draw menu, Speed test (also in the dialog shown when a note closes; over an open note, open the menu first). An open note closes, and opens again at the end. The whole test takes about seven minutes, of which you act for about two and a half: eight Start taps, sixteen answers, three scribbles and three drags. Each part asks first and can be skipped. Version 3 of the report adds the parts marked new below; none of them has run on the tablet yet, so read their numbers with care.

1. CPU work without the screen: full screen renders of a synthetic dense note (2000 pen strokes of 60 points and 120 shapes over three screens) at zoom 1, 0.33, 2 and 4 and a rough first drag frame, a render of the open note, drag frame strips, the in place buffer shift, canvas to framebuffer copies (full screen and a 64x64 pen box), one pen sample through the real live ink path and finishing a stroke (on a hidden canvas with the display calls stubbed), JSON encode and decode of the whole note, writing it to storage with fsync, the spatial query and hit tests, and a toolbar repaint. Each gives median, p95, max and min in ms per item, and the KB the Lua heap grew per item.
2. The display driver (MTK Kobos only), about three minutes of flashing boxes and then ten questions:
   - Every waveform (DU, DU with CFA_SKIP, A2, A2 with CFA_SKIP (new), A2 with FORCE_A2_OUTPUT and dithered, AUTO, GL16, GLR16, GC16 partial and full, GCC16, GLRC16) on a pen box, a quarter screen and the full screen: the time of the send ioctl, until WAIT_FOR_UPDATE_SUBMISSION returned and until WAIT_FOR_UPDATE_COMPLETE returned, five times with changing content. New: before the five runs an untimed update of the same mode paints the area white and is waited for, so the first timed run changes pixels (an update whose pixels did not change completes in about 10 ms and measured nothing in earlier reports). An update that takes longer than 5 seconds is not repeated, and that waveform is left out for the larger areas.
   - Scripted handwriting bursts of overlapping pen box DU updates: 40 updates 16 ms apart, and (new) 100 updates 8 ms apart and 100 updates 4 ms apart. New: each burst starts on an area painted white and waited for. For each: the time until the last one completed, the real time between sends, the driver's time and the updates it redrew with another waveform (collisions). This tells how often live ink may refresh. Then an unpaced drag (six full screen frames 50 ms apart), two updates back to back over the same and over separate areas, the first update after the display chip powered down, the cost of writing fiti_power 1, KOReader's own fast refresh call, and waiting on a finished and on an unknown marker.
   - The driver's log is on for the whole part (echo "log 2" > /proc/hwtcon/cmd) and goes back to 0 at the end. New: it is read after every waveform of the matrix, after every burst and after every experiment, and each read takes only the lines written since the read before, so the kernel's ring buffer (about 5400 lines) no longer loses the first waveforms. From it come the driver's own time per update and, for the matrix, each burst and the experiments (new), a table of the waveforms the driver really used (with count, median and max time) and the three slowest updates with waveform and area. Areas are in panel coordinates.
   - Overlap experiments (new), each on the square near the top of a white screen, each ending in a question shown with its name: X1, the old Delete path (black square as DU, 50 ms later GLR16 full over it, 200 ms later the square white as AUTO; is the square gone?); X2, the 0.4.1 Delete path (as X1 but the white square as DU and 30 ms later GLR16 full again; is the square gone?); X3, the same three updates each waited for (is the square gone?); X4, a small black box sent as DU 50 ms after a GLR16 full started over the square area (is the small box there?). For each update the report gives when it was sent and when the wait for it returned, and its start, end and time from the driver's log, and the waveform changes the driver made. These ask whether overlapping updates left a deleted selection on the panel; the answers decide that, not the test.
   - Last, a black square sent six times, with A2 and DU under several flag sets, each with a yes or no question.
3. Scribble once per live ink refresh mode (new: DU, A2 through KOReader, and A2 pen mode), 5 seconds each on a blank note: pen sample rate and gaps from the kernel's event times, event to handler, handler time, newest and oldest sample to refresh sent, and from the driver's log the time per update, collisions, the waveform table and the slowest updates. After each, the question "Did ink appear under the pen as you wrote?" (yes, sharp / yes but faint or broken / no). Next to the answer stands the driver's median time per update with its reading: about 120 ms means the pixels were driven with A2, about 220 ms DU, about 10 ms means the driver found nothing to draw.
4. Drag once per drag refresh mode (new: fast, A2 fast and DU), 5 seconds each on a dense note: frames per second, each frame's time split into render and copy and the send call (new), time between frames, the pacer's frame time, the finger's input reports and their rate (now in every drag), the driver's log as for the scribbles, and (new) the three longest gaps between frames with how many input reports came inside each (reports inside a gap mean the finger kept moving while no frame went out). After each, the question "Did the page follow your finger while you dragged?" (yes and it looked right / yes but with marks or missing parts / no, it stood still).

The report starts with the device, KOReader version, screen size, bits per pixel, rotation, buffer types, the C blitter, jit.status(), the JSON backend, CPU, memory and every setting except the private ones (hub addresses, pairings, export folder). It shows on screen at the end, is saved as kobodraw/reports/speed-YYYYMMDD-HHMMSS.txt in KOReader's data folder, and when Wi-Fi is on and a paired Mac answers it goes to the hub, which saves it under reports in its data folder and logs the path.

Nothing it does stays: no note or setting is written, the screen ends with a clean full refresh, the display power down delay and the driver's log level are put back, and standby is held off only while it runs.

If the test ever stops with nothing to tap, hold the power button for about three seconds until KOReader says Powered off, and turn the tablet on again. Nothing is lost but that run's report. In 0.4.0 the test stopped at the first question on the device: the question opened underneath the white cover of the display part, so only the black square showed and no touch got through. The display part had never run before that, because it needs the Kobo's driver; the simulated run now has a stand-in driver and presses only what lies on top of the screen, which would have caught it. The same stacking rule hid the final report under the note when the test was started with a note open. Both are fixed in 0.4.1.

## How to test on the device and report back

Do these in order. Send back the answers and the log file.

### 1. Turn on the log

1. In KOReader open the top menu, then the tools tab, then More tools, then Developer options.
2. Turn on Enable debug logging. With it on, KOReader logs every raw input event, which is what tells us the tool types and buttons.
3. Restart KOReader.
4. Debug logging slows input handling down. Turn it off again before you judge speed in step 4, and turn it back on for the rest.

### 2. Check which pen button does what

This decides whether the side button pans and the eraser end erases, so do it before anything else.

With evtest (best). evtest is not part of the Kobo system; it comes with some community packages such as NiLuJe's kobo-stuff. If you have it:

1. Connect to the Kobo over SSH (KOReader's SSH server plugin, under the tools tab, More tools) or open KOReader's Terminal emulator.
2. Run evtest with no arguments and pick the device named Elan Touchscreen from the list.
3. Hold the pen near the screen without touching. Note the ABS_MT_TOOL_TYPE value and whether ABS_MT_PRESSURE is 0 and ABS_MT_DISTANCE is above 0.
4. Touch with the tip. Note the ABS_MT_PRESSURE values (the range) and ABS_MT_TOOL_TYPE.
5. Press and hold the side button. Note the key line: BTN_STYLUS is code 331, BTN_STYLUS2 is code 332. Release it.
6. Flip the pen and touch with the eraser end. Note whether a key line appears (331 or 332) or ABS_MT_TOOL_TYPE changes to 2.
7. Press Ctrl and C to stop evtest. Copy everything into your report.

Without evtest, use the debug log from step 1: do the same four actions (hover, tip, side button held, eraser end) a few seconds apart, then read the log as described in step 12. Key lines show "key event => code: 331" or 332, and ABS lines show ABS_MT_TOOL_TYPE values.

Then on the canvas:

1. Draw a few lines.
2. Hold the side button and move the pen over the screen. It should drag the canvas and never erase.
3. Release the button and write again. It must write, not erase.
4. Flip the pen and rub over a line with the eraser end. It should erase.
5. If the side button erases and the eraser end pans, open Draw settings, Pen key that pans, pick Key 332 and try again (the open note takes the change at once). Report which setting works.

### 3. First stroke

1. Open Draw. A new note opens and the whole screen refreshes.
2. Write a word slowly, then fast.
3. Report: does ink appear? Does it trail behind the pen, and by roughly how much? Do the first few millimetres of each stroke show up, also after a pause of a few seconds?
4. Hover the pen just above the screen without touching. No ink may appear.

### 4. Refresh modes

1. Turn debug logging off for this step. Open Draw settings, Live ink refresh. Try each of A2 pen mode, A2, DU and UI. Change it from Menu on the side bar with the note open; the note uses the new mode as soon as the menu closes.
2. For each, write the same word and report which feels fastest and which leaves the least ghosting.
3. If the log contains "A2 pen update rejected", the direct pen update does not work on this firmware; report that line.
4. If ink lags behind more and more during long fast strokes, set Refresh every N samples to 2 or 3 and report whether that helps.
5. A slow motion phone video of the pen tip (240 frames per second if your phone can) for each mode is the best evidence.

### 5. Colour

1. Pick red from the colour button and write a word.
2. Ink shows black at first. About half a second after you move the pen away from the screen it should turn red. Report how that looks and whether it flashes.
3. Write the next word right away. Report whether the start of that word ever appears late.

### 6. Fingers and palm

1. Rest your palm on the screen while writing. Nothing should move.
2. Keep the palm down and move the pen away from the screen. Then slide the palm. The canvas must not pan.
3. Lift everything, wait a moment, then drag with one finger, pinch, and tap with two fingers. Report anything that does not behave.

### 7. Report rate and pressure

1. Write a long stroke for a few seconds.
2. Read the touch controller counters. Either use the Terminal emulator in KOReader (tools tab, More tools, Terminal emulator), or SSH into the Kobo with KOReader's SSH server plugin, and run:
   cat /sys/bus/i2c/devices/*/elan_ktf/tp_report_info
3. Copy the whole output into your report. The lines tp_down_report_rate and Act_tp_down_report_rate are the ones we need.
4. Do not touch any other file in that folder. Some of them recalibrate or update the touch controller.

### 8. Sync

1. Clear the hub address (Type an address, leave it empty, Save). Tap Pair with Mac before opening pairing on the Mac: the tablet looks for a Mac for about 2 seconds and should say that no Mac on this network has pairing open, and the Mac should show no prompt. Then pick Pair a tablet in the chooser on the Mac and tap Pair with Mac again: it should go straight to the code without asking. Type the code on the Mac. Hub address should now show the Mac's address. Report the messages. If the tablet says no Mac answered, set the hub address by hand and pair as before; with an address set, Pair with Mac before opening pairing says the Mac is not ready to pair. If it says the tablet has no TLS support, stop here and report that.
2. Run Test connection. Report the message.
3. Open a note and write while the hub's web page is open on the Mac. Strokes should appear there as you write, as fast as before.
4. Turn Wi-Fi off, write something, turn Wi-Fi on. The plugin reconnects by itself; tapping the sync button also works. The Mac should catch up.
5. Put the Kobo to sleep with a note open, wake it, and write. The Mac should catch up within a few seconds.
6. Tap Mac screen. The picture should show under the ink and cover what the screen showed. Pan and zoom: it moves with the ink, with a grey outline while the finger drags. Erase across it and rest the pen on it: nothing should happen. Check that it shows on the live page, then tap Hide screen and undo it. Close and reopen the note: the picture should still be there.
7. Forget the tablet on the Mac while a note is open. The tablet should say "This Mac forgot this tablet. Pair again." and the sync cell should show Pair.
8. Give the Mac another address (turn its Wi-Fi off and on, or change the address in the router) while a note is open. The tablet should connect again within a few seconds, and Hub address should show the new one. Then open Hub address, Find the Mac on this network: it should list the Mac with its address and "paired". If nothing is found, look in the hub's log for "discovery: answer to ... not sent" and whether macOS asked about the local network; report both.
9. With a second Mac running the hub, pair with it too, then switch between the two addresses under Hub address. Each should connect without pairing again.
10. With a note open and two Macs paired, tap the sync cell. It should connect to the Mac in use without asking. Then hold the sync cell for half a second, once with the pen and once with a finger. It should list both Macs. Pick the other one: the cell should reconnect to it without closing the note, and its live page should show the note. With only one Mac paired, holding the cell should do the same as a tap.
11. Close the note. In the Draw menu tap Sync notes now. With two Macs paired, pick one; the message should name it and say how many notes went. Tap it again: it should say the Mac already has every note. Long press a note in the notes list and tap Send to Mac. Turn Wi-Fi off and tap Sync notes now: Wi-Fi should come on, then the notes go. Stop the hub on the Mac and try again: it should say the Mac could not be reached.
12. Add a picture to a note in the live page on the Mac. It should show on the tablet after a moment, first as a grey outline. Export the note from the notes list and open the file on excalidraw.com: the picture should be there.

### 9. Groups and writing in a box

1. Draw a rectangle. Rest the pen on its outline until the frame shows, lift, then tap twice quickly inside the frame. The box should fill the screen after one clean refresh, with Done in the top right corner and no frame left over. A single tap or a drag inside the frame must still do nothing new.
2. Write a word at normal size, including a dot (an i). The ink should look as wide as normal ink, a resting pen must not select anything, and with a shape or text tool picked the pen must still write. Flip the pen and erase a letter; tap with two fingers to undo it.
3. Write one stroke across the right edge of the box, then tap Done. The view should come back exactly as before and the box should have grown to hold the ink. Undo once: the box shrinks back. Redo.
4. Rest the pen on the box: the box, its writing and any text in it should be selected together; drag to move them, drag a corner to resize them, change the colour.
5. Enter the mode on the same box again, turn the screen with Turn, write, and press the back key. Then try Done with a finger, and Close from the side bar while in the mode (the note should close with the view from before the mode).
6. On the Mac, the live page should show the strokes as they are written, the zoom while in the mode and the view after leaving it. Select one stroke there: Excalidraw should select the box and its writing as one group. With a Mac screen picture in the note, enter and leave the mode: the picture zooms with the page and the page refreshes in colour.

### 10. Deleting many notes

1. Make a few spare notes, enough for two pages of the notes list. In the list tap Delete notes. Every note should show an empty box in front of its name.
2. Tap some notes on both pages. Each tap should fill or empty the box in front of the name at once, without jumping back to the first page. The title and the delete line should show the count. Report whether the boxes are easy to tell apart and the names line up and stay put. Turn the screen while notes are selected: the title should still say how many are selected.
3. Tap Delete the selected notes, then Cancel in the question: the marks should stay. Tap it again and Delete: exactly the marked notes should be gone, and the list should be back to normal.
4. Try Select all, then Select none, then Cancel. Nothing should be deleted.
5. Open a spare note, tap Menu on the side bar, then Draw > Notes. The note should close (no Draw dialog) and the list show. Delete that note from the list, then tap Open last note in the Draw menu: it should show the notes list, not the deleted note.

### 11. Notes list in the note's rotation

1. Open a note from the file browser and tap Turn, so the screen is sideways. Tap Notes on the side bar. The list should show sideways, with no upright list in between. Report how it is laid out and whether it flashes.
2. Tap another note. It should open sideways at once, without turning upright first. Tap Close. The screen should turn upright once and the file browser look normal.
3. Do it again, and this time close the list with its X. The screen should turn upright once and the whole file browser be clean, with no part of the list left.
4. Open a sideways note, tap Notes, then + New note (and once the plus icon). The new note should be sideways. Close it: upright once.
5. Open a sideways spare note and tap Delete on the side bar, then Delete. The list should show sideways. Open a note from it and close it, or close the list: upright once.
6. Open a sideways note, tap Menu on the side bar, then Draw > Notes. Same as step 1.
7. Go note A (sideways), Notes, note B, Notes, note C, Close. Only the last Close should turn the screen upright.
8. Turn KOReader itself sideways (Rotation in its top menu), open a note, tap Turn so it is upright, then Notes. The list should be upright. Close the list: the screen should be sideways again and the file browser laid out for it.
9. Open a book, open its note (Draw > Note for this book), turn it sideways, tap Notes, then close the list. The book should be back in its own rotation and look normal.

### 12. Capture the log

1. Close Draw, then exit KOReader from its menu so the log is written out.
2. Connect the Kobo with USB and copy .adds/koreader/crash.log, or run mise run app:log from the project folder. Despite the name it is the normal KOReader log.
3. Lines from this plugin start with kobodraw. The line "kobodraw: canvas open" names the KOReader version and whether the stylus callback exists, and "kobodraw diag:" lines repeat the diagnostics line. Lines starting with Input show the raw pen events: look for ABS_MT_TOOL_TYPE values while you use the tip, the eraser end and the side button, and for key codes 331 and 332.
4. Send the file along with your answers.
