--[[
The help text shown from the Draw menu: how the canvas works and what every
setting does, when to change it and what to expect.
]]

local Help = {}

Help.SECTIONS = {
    {
        "How to start drawing",
        [[
Draw is in the top menu: tap the top of the screen, go to the tools tab, then Draw. In a book, its entries are Draw on this page, New note, Open last note, Notes in this book, Notes, Sync notes now, Pen writes on the page, Settings, Help and Update. Outside a book, Draw shows New note, Open last note, Notes, Sync notes now, Settings, Help and Update.

Your own notes: Draw > New note, or pick one under Draw > Notes.

A book has one note. In a book, Draw > Draw on this page opens it at the page you are reading. Draw > Notes in this book lists what is in it.

To draw about one passage: select the text and tap Draw note, or tap a highlight you made before and choose Draw note there.]],
    },
    {
        "Getting around",
        [[
The pen draws, a finger moves the page. Drag with one finger to pan, pinch with two to zoom, tap with two fingers to undo (the undo waits half a second and does not happen when the pen comes near in that time, so a palm landing as you start to write undoes nothing). With the pen key that pans held, dragging the pen moves the page, a tap of the pen selects what lies under it (see To move or resize something, below), and keeping the pen still for half a second opens the tools beside it. The other pen key and the eraser end of the pen erase; held still on a picture for half a second, they remove the picture. No eraser reaches ink hidden under an open bar, the two corner arrows (and the book button under them beside a book page) or the Done button of writing in a box, not even with the edge of its circle; ink drawn across them passes under them. A finger that touches while the pen is near is ignored, so you can rest your palm.

Two small arrows sit in the top left corner, or in the top right corner with Bars on the right (Draw > Settings > Notes and books). The arrow that points away from the corner opens the top bar with the drawing tools; it then points back to the corner and closes the bar again. The arrow under it points down and opens the side bar with the controls along that edge; it then points up and closes it. Both bars can be open at once, and nothing can be drawn under an open bar. In the note beside a book page a third small button sits under the two arrows: the open book. Tap it, with the pen or a finger, to go back to reading (see Notes beside a page). The first cell of the side bar shows the sync state: On, Off, "..." while connecting, Sync while there is no connection, Pair while the tablet must pair with the Mac first, or the number of changes still waiting to be sent. Tap it to connect now; it turns Wi-Fi on first when it is off and shows a message while it connects. While it shows Pair, a tap says why. To use another Mac, hold the sync cell for half a second, with the pen or a finger: when the tablet is paired with more than one Mac it lists them, and picking another one switches to it without closing the note, and the note is sent there. With one paired Mac, holding it does the same as a tap. When you tap the sync cell and the Mac in use does not answer, the same list comes up, also with one paired Mac. The list also has Find the Mac on this network and Type an address, the same as under Hub address; the Mac or address you pick there becomes the one in use and the sync starts again. Cancel keeps the Mac in use. Your notes are kept on the tablet whatever you pick, and go to the next Mac the tablet reaches. The list only comes up after your own tap, never while the pen writes. A Mac that answers but refuses the tablet gets its own message instead.

The top bar, left to right: pen, Select, eraser (a second button next to it switches between stroke and pixel mode), rectangle, diamond, ellipse, line, arrow, text, the highlighter (only in the note beside a book page, see Notes beside a page), colour, width, Style, Delete, undo, redo. For a shape, drag with the pen from one corner to the other; a tap makes no shape. For text, tap a spot with the pen and type.

The same buttons open beside the pen, so you need not go to the top: hold the pen key that pans and keep the pen still on the page for about half a second, anywhere. Tap a button with the pen or a finger, or keep the pen down, slide onto the button and lift. The menu closes and the next stroke uses the tool; Undo and Redo leave it open, and colour, width and Style show their values first. Touch anywhere else to close it; that touch draws nothing. What is selected stays selected, so you can give it a colour or delete it there. It does not open while Mouse is on.

You can also draw a shape by hand with the pen: draw a line, a rectangle, an ellipse or a diamond, and at the end keep the pen down and still for about half a second. If the stroke looks enough like one of them, it turns into a clean shape in the colour and width of the pen and the current Style. A line then keeps following the pen with its far end, so you can aim it before you lift; a closed shape stays as it is. Lift the pen to keep it; one undo removes it. A shape must be closed (the ends close together) and drawn once round; a stroke that does not fit well stays as you drew it. Short strokes and strokes in a box (write in box mode) never turn into shapes, and holding the pen still without drawing still selects. Turn it off with Snap shapes when the pen rests (Draw > Settings > Pen and tools).

To move or resize something, tap it with the pen while you hold the pen key that pans, or rest the pen on it for half a second without moving. For a shape without a fill, tap or rest the pen on its outline. A dashed frame with a square on each corner appears around it. Drag inside the frame to move it, or drag a corner square to resize it; you can keep the pen down after the frame appears and drag right away, and that first drag always moves. Touch anywhere outside the frame, with the pen or a finger, to drop the selection; that touch draws nothing, and resting the pen there selects what lies under it instead. Nothing can be drawn inside the frame while it shows. A move or resize is one undo step. A long text (more than about 1000 letters) shows as a black bar for each line while you move or resize it, so it follows the pen quickly; the text comes back when you lift the pen. While something is selected, colour, width and Style change it as well (the text inside a shape too: its colour, opacity and, with the text tool picked, its size), and Delete on the top bar removes it (one undo step brings it back); Delete looks grey while nothing is selected. The eraser end of the pen, the eraser key and the pen with the eraser tool picked also drop the selection when they touch the screen, inside the frame too, and then erase as usual. Resting the pen never selects a picture, nor anything locked (the label, quote and picture at the top of a book card, or what was locked in Excalidraw on the computer); select those with a tap with the pen key held, or with a tap of Select (below). Something turned on the computer shows turned here as well, and the pen, the erasers and Select find it where it shows; resizing a selection with a turned item in it keeps the proportions, so the item keeps its shape.

To select several things at once, pick Select on the top bar and draw a loop around them with the pen. A thin line follows the pen; when you lift it, everything inside the loop is selected, with one frame around all of it. The loop does not need to be closed: its ends are joined with a straight line. Only what you can see counts: a loop that runs over an open bar or the corner arrows leaves out what lies hidden under them. A pen stroke, line or arrow counts as inside when at least half of it is; a rectangle, diamond, ellipse or text when its middle is, and a picture only when the loop goes round all of it. Selecting part of a group selects the whole group. A selected picture moves, resizes and deletes like anything else; while a picture is selected, dragging a corner square keeps the proportions. A loop never selects anything locked: the top of a book card (its label, quote or picture) or what was locked on the computer. A tap with Select selects the item under the pen, or else the picture or the locked item under it, and a tap or a tiny loop on empty space drops the selection; a tap on the top of a book card selects that part of it, never what lies under it. Picking another tool drops a selection that holds only pictures, so the pen writes on a picture that fills the screen instead of moving it. Dragging inside the frame or on a corner square still moves or resizes, and a loop drawn outside the frame starts a new selection. Resting the pen on an item selects it with Select too.

While something is selected, a small button with three dots sits just outside the frame, above its top right corner (below the bottom right corner when there is no room above). Tap it with the pen or a finger for the menu of the selection. Send to computer sends just the selected part to the Mac, which saves it as a picture (SVG) and an Excalidraw file in its clips folder, by default Kobo clips in Downloads, or Clips in the export folder. The selection stays as it is, and a message tells you the name the Mac gave the files, or why it could not save them. The tablet must be connected to the Mac: when it is not, nothing is sent and a message says so; nothing is kept to send later. With Lock on, a finger tap on the button does nothing; the pen still opens the menu. Share by email in the same menu sends just the selected part as an email (see Email below). Delete in the same menu removes the selected part, like Delete on the top bar; one undo brings it back.

A locked item, selected with a tap of Select, shows its dashed frame without corner squares. It does not move, resize, take a new colour or style, or go with Delete (Delete looks grey and is not in its menu). Its menu has Unlock instead: after that it is like any other item of its kind. The menu of a selection with nothing locked in it has Lock, which locks it again. Each is one undo step and reaches the computer like any change. Pictures are not locked or unlocked: they always move and resize with Select, so a selection of pictures only has neither entry.

Items grouped on the computer, or by writing in a box (below), act as one, as in Excalidraw: resting the pen on any of them selects the whole group, and a move, a resize, colour, width and Style apply to all of it. The erasers still erase one stroke or one item at a time, and pass over pictures.

To write into a rectangle, diamond or ellipse, select it by resting the pen on its outline, then tap twice quickly with the pen inside the frame. The box zooms to fill the screen and a black Done button appears in the top corner away from the arrows. Write at your normal size: whatever tool is picked, the pen writes, with the colour and width of the pen, and the ink comes out small inside the box. The ink is stored thinner by the zoom, so it looks as wide as normal ink while you write and stays fine when you zoom out. Every stroke joins the box's group, so the box and its writing move, resize and restyle together. The eraser end of the pen still erases your writing, but never the box itself or the text in it. Fingers still pan and zoom, and two fingers still undo. Tap Done, with the pen or a finger, or press the back key to finish: the view goes back to where it was, and if ink went past the outline the box grows to hold it with a small margin; one undo after that shrinks it back, the next ones take back the strokes. Close leaves the box mode and the note at once. Doing it again on the same box adds to the same group.

Style opens a panel under the top bar with the other Excalidraw settings: Fill (none or a colour), Fill style, Stroke (solid, dashed, dotted), Sloppiness, Edges (sharp or round), Opacity, and the arrowhead at the start and at the end of an arrow: none, arrow, triangle, outlined triangle, bar, dot, outlined dot, diamond or outlined diamond. Tap a value to pick it; the panel stays open until you tap Style again or tap below it. A value applies to what you draw next and to the selected item. Each setting only touches the items it means something for: fills go on rectangles, diamonds and ellipses; stroke, sloppiness and edges also on lines and arrows; arrowheads only on arrows, as in Excalidraw; opacity on everything. Excalidraw has no size setting for arrowheads: each kind has its own size, a short last segment makes it smaller, and a thicker width only makes a dot a little bigger. The tablet draws every head bigger by the Shape width multiplier, as it draws the lines. A short arrow gets a smaller head, at most a third of its length. For a bigger arrowhead pick a bigger kind (arrow is the largest) and keep the last stretch of the arrow at least twice as long as the head. The tablet shows fills as a flat colour, dashes, dots and opacity. Fill style, sloppiness and round edges are stored and show on the computer, but look plain on the tablet.

The Page button on the side bar gives the note a pattern to write on. Each tap goes one step: plain, Lined (notebook lines about 8 mm apart), millimetre paper, plain again; the button shows white on black while the note has a pattern. The last row of the Style panel, Page, offers all patterns: None, Lined, Grid or Dots (about 5 mm apart) and mm, the millimetre paper. The pattern belongs to the note and comes back when you open it again; on a book's canvas it belongs to the book and shows everywhere beside the pages; it moves and zooms with the ink, is drawn under it, and is never part of the drawing itself: it is one word in the note's file, so it does not make the note bigger, and the computer does not show it. Millimetre paper has a line every millimetre at normal zoom, a stronger one every 5 mm and a solid one every 10 mm, all made of fine black dots, so it stays as it is while you write and while the page moves; zoomed out it drops its finest lines. Lined, Grid and Dots are light grey: zoomed far out they are left out, and while you write and while the page moves, the fast screen update can hide them for a moment; they come back with the clean refresh.

Lock stops fingers on the page: drags, pinches, two finger taps and single finger taps on the page do nothing until you tap Lock again, so a resting hand cannot shift the note, drop a selection or open a dialog. The button shows black while the lock is on, and the corner dot becomes a ring. The bars, the two corner arrows, the book button of a note beside a page, an open colour, width or Style row and the Done button still answer finger taps; a finger tap on the page does not close an open row, tap its button again instead. The pen works as always, the pen key that pans still pans, and a pen touch outside a selection still drops it. The lock stays on for the next note.

Turn switches the screen between upright and sideways. Tilting the tablet does not turn a note; only this button does. The page itself is not rotated: your writing stays the right way up and the screen shows a wider part of the same page. The next note opens the same way. Notes and Delete keep the screen turned for the notes list, and a note you open from the list stays turned too, so you can go from note to note without the screen turning. The rest of KOReader goes back to its own rotation when you close the note, or close the notes list without opening a note. While the screen is sideways the Mac maps it onto its whole screen instead of the frame, so you can draw anywhere on the Mac. The Mac screen is usually wider than the tablet, so a strip at the bottom of the tablet falls below the Mac screen; tap Mac screen on the side bar to see where it ends. A Mac screen picture stays where it is on the page, so after turning ask for a new one to match the Mac again.
The side bar, top to bottom: the sync state, Lock, Mouse (only while connected to the Mac, or while it is on), zoom in, zoom out, 1:1 (a magnifier with a 1 in it: back to normal zoom without moving the page), Fit (shows the whole note), Home (back to the start position at normal zoom), Up and Down (scroll most of a screen in one step, with one clean refresh), Turn, Page (the page pattern: plain, lined or millimetre paper), Refresh (flashes the screen clean), Menu (a window with a black bar along its top: KOReader's top menu, the same as tapping the top of the screen outside a note; the frontlight and Wi-Fi controls are in it), Mac screen (only while connected to the Mac), Hide screen (only while a Mac screen picture is shown), Notes, Rename (a text box with a cursor: gives the note a new name), Share (the envelope: sends the whole note by email, see Email below; not on the card screen of a book note), Clear (a blank page with a sparkle: empties the note; undo brings it back), Delete (the trash can) and Close. Mouse and Mac screen appear when the tablet connects to the Mac and go when the connection is lost, so the buttons under them move. Tap 1:1 before you write after zooming to look around: what is in the middle of the screen stays there and the zoom goes back to the one the note starts with. This matters for writing because the pen's width and your handwriting are sized on the page, not on the screen: zoomed in, the line looks thicker and the writing comes out small. Beside a book page it goes back to the zoom the note opened with, where the ink matches the page in the book. Delete asks first, then moves the open note to Recently deleted and shows the notes list, like Delete in the notes list; you can restore it there for 30 days, and the Mac keeps its copy. It is not offered on the card screen of a book note; leave it for the whole note first. In the note of a whole book (all pages on one canvas) Rename and Delete act on the book's note, see Notes in this book; beside a single page (one page at a time) neither is offered. Sheet (a sheet above a page with an arrow) is only there in the note of a whole book. Rename works like Rename in the notes list, without leaving the note: type the new name and tap Rename. The notes list, the Mac and email show the new name from then on. A book's note keeps belonging to its book under the new name. Rename is not offered on the card screen either.

The two page buttons on the side of the Kobo scroll the note like Up and Down: back scrolls up, forward scrolls down, one step per press. Holding a button still moves one step. They work in every note, also with Lock on and while writing in a box; on the card screen of a book note they scroll the drawing under the header and stop at its start. When the screen is sideways, forward still moves down the page as you see it. Mac screen asks the computer for a picture of its whole screen and puts it on the page under the ink, fitted into the part of the page the tablet shows with its own proportions. Sideways it fills the width and lines up with where your ink lands on the Mac; upright the whole Mac screen shows smaller across the top, so zoom in on the part you need. The picture is part of the note: it moves and zooms with the page, eraser strokes and a resting pen leave it alone, undo takes it away, and it syncs and exports like the ink. Select can still pick it with a tap on it or a loop round all of it, to move, resize or delete it, and the eraser held still on it for half a second removes it; Hide screen goes when the picture goes and comes back with undo. A new Mac screen picture replaces the earlier one; Hide screen removes it. Close leaves the note. The menu opens over the note; when it closes, the note is back as it was. If you open a book or the file browser from the menu, the note is saved and closed. When the screen is sideways the side bar cells get a little shorter so all of them fit. While the side bar is closed, its arrow shows white on black when Lock or Mouse is on.

Mouse makes the pen work as the computer's mouse. While it is on (the button shows black), hold the pen key that pans to use the mouse: a quick tap with the key held clicks on the computer at that spot, two quick taps make a double click, and dragging with the key held scrolls the computer under the pen instead of moving the note. Without the key the pen draws as always and never clicks, so no stray dots are left. It needs the overlay on the computer to be shown, and it is off again when you open the next note.

You can also change a note on the computer: the page the hub shows is a drawing program, and what you type, draw, move or delete there appears here once the pen is away from the screen. If both sides change the same thing, the later change wins. Undo here only steps through what was done on the tablet. Rotation set on the computer is kept in the file, but the tablet draws the item upright. Named and unnamed frames show as thin grey rounded outlines with a small name above the top left; they mark places without clipping or moving ink and cannot be selected, erased or cleared. Other things made on the computer that the tablet cannot read or draw, such as an embedded web page, stay unchanged in the note and go back to the computer.

A picture larger than the screen, such as a whole Mac screen, stays in the note as it came: sync, export and email send it in full. For drawing, the tablet makes a copy of it the size of the screen once, a moment after the picture arrives or is first shown and only while the pen is away, and draws from that copy from then on, so the note opens, scrolls and zooms faster. Zoomed in further than that copy, or than the picture itself, a picture is drawn by making its pixels bigger: text in it looks blockier than the original, and at normal zoom it looks as before.

The settings are under Settings in the Draw menu, in groups:
- Pen and tools: pen and shape widths, eraser, default colour, width and text size, snapping shapes, parentheses that make a highlight, the pen keys.
- Notes and books: page pattern, toolbar shown, bars on the right, pen writes on the page, pen swipe opens the canvas, notes beside a page, sharp book text when zoomed, Draw buttons on pictures, export folder.
- Screen: how live ink and the page are refreshed.
- Mac: hub address, pairing, test connection, send notes before sleep, pen hover.
- Email: the mail account for sharing.
- Problems and tests: the slower safe ways to update and paint the screen, CPU boost, display power, diagnostics, debug logging, Speed test, Picture speed test and Send logs to the Mac. When the screen or drawing misbehaves, look here first.

Settings changed while a note is open (Menu on the side bar opens the menu over the note) take effect in that note at once, so you can try one refresh mode or width after another without closing it. Only Page pattern of new notes and Open notes with the toolbar shown wait for the next note you open or create. Hub address and Hub port apply at once, Export folder at the next export. A number that a setting cannot use (an empty field, 0 as Hub port, a fraction where a whole number goes) is not saved; a message says what the setting takes, and the window stays open. Such a number saved by an older version counts as not set, so the default is used.]],
    },
    {
        "Places",
        [[
A place marks a spot in a long note so you can jump back to it, like a heading. Write the subject by hand, select it (rest the pen on it, or loop it with Select), tap the three dots button and choose Name this place, then type a name. A thin grey frame with the name appears around it; the selection stays. Or tap Places on the side bar and choose Add a place here: the place goes at the top left of what the screen shows, so you can make it before you write there. A name is 1 to 60 letters, digits, spaces, underscores or hyphens, and each place in a note needs its own name; a name that does not fit says why.

Places on the side bar lists Add a place here and then every place, from top to bottom. Tap one to go there: it comes to the top left of the screen at the zoom you are writing at. Hold one for Rename or Remove place. Remove takes away only the frame, never ink; Undo brings it back. The pen, the erasers and Select never touch a place's frame. Places are frames in the Excalidraw file, so the computer lists them too (Navigate to frame in Obsidian, search on excalidraw.com), and frames made on the computer are in the list as well, an unnamed one as Frame. In a book with all pages on one canvas, the list shows the places of the page you are writing on, or of the free sheet. Places are not offered beside a page shown one at a time, nor on the card screen of a book note.]],
    },
    {
        "Draw on this page, Pen swipe opens the canvas, Notes beside a page",
        [[
Every page of a book can have a note of its own, with the page under the ink. Swipe sideways over the page with the pen: a swipe to the left drags the page left and opens its note with the empty space on the right, a swipe to the right with the space on the left. A stroke that bends on the way counts by where it went overall. Draw on this page in the Draw menu, or "Draw: draw on this page" on a tap or gesture, opens the book's note at the page in the middle of the screen, with the empty space on the right (on the left with Bars on the right). The page keeps the size and height it had in the book. A swipe with a finger still turns the page, and every other pen gesture does what it does in KOReader. Pen swipe opens the canvas, in Draw > Settings > Notes and books, turns the pen swipe off: the pen in the book then does what it does in KOReader.

To open it with a corner tap or a gesture: in the book, open the top menu, Settings, Taps and gestures, Gesture manager, pick a corner tap or a gesture, then Reader and choose "Draw: draw on this page". It does the same as the menu entry.

In an EPUB in scroll mode the canvas shows pages too: it opens with the line at the top of the screen at the top. Close puts the book back exactly where it was, or, when you went to another page, at the first line of that page. The ink does not show over the text while the book scrolls.

In an EPUB with two pages side by side, the page cannot show beside the note. Draw on this page then says so and offers Free sheet (the book's note alone, without its pages), Picture of this page, or Cancel. To write beside the page, set Two Columns to off (bottom menu, first tab). For a few seconds after a change of font or margins, while KOReader lays the book out again, it asks you to wait.

Notes beside a page, in Draw > Settings > Notes and books, picks how the book shows there:
- All pages on one canvas (the default): the pages lie one under the other in one column, with free space left and right of every page. Drag and pinch with your fingers across the whole book. The pen writes anywhere; what you draw belongs to the page it starts beside (from half the gap above that page to half the gap below it), and undo, selection and the eraser act on the page they start on. The page buttons move the view by one page. A page that is still being drawn shows as a thin outline for a moment after a pan or zoom. Close goes back to the book at the page in the middle of the screen, and the book also opens there when the tablet went to sleep or restarted with the canvas open.
- One page at a time: one page shows, and the page buttons go to the next or previous page with its own note, at the same place and zoom. Close goes back to the book at the last page shown.

The note of a page you leave is saved; when that fails a message says so and the note stays open. A page you only looked at leaves nothing behind. Notes in this book lists the pages that have one.

In books that flow their text (EPUB and the like) the pages depend on the font, its size, the margins and the like. Your ink remembers the word you drew it at. Change the font size and the text moves, and the ink moves with it: a circle round a word is round that word again, on whatever page it is now, and a remark or a line in the margin stays in the margin, beside its line. While KOReader lays the book out again, for a few seconds after the change, no ink shows; then it is back. Ink over several words goes by the word in its middle. Words you write in one go stay in one piece, line by line. Pictures do not move with the text, nor does ink on a footnote at the bottom of the page or on a picture; a message says so after you change the font. Set the font back and everything is exactly where you drew it.

The note itself still belongs to the page as it was when you wrote it, and that is where you change or erase that ink. The page that now holds the start of the old page shows a small grey flag at its right edge, under the blue one, and Notes in this book lists the note at that page, marked "(written in another layout)". Draw on this page there first asks whether to open the page's own note or the old one, which opens over a picture of its page as it was. What you write on the page now goes into a note of its own. With One page at a time, notes do not show the ink that moved; the book does.

Ink from before this version learns its words the next time the book shows it in its own layout: set the font back once and it follows from then on. Until then it cannot move with the text, and a message says so after you change the font. It is kept, and Notes in this book lists it. The same goes for what you or the Mac add to a page while the book shows another layout, unless it goes on with ink that is already there.

With all pages on one canvas this is the note of the whole book: the free sheet (the book's own note, see Notes in this book) lies above page 1. Scroll up past page 1, press the back page button on page 1, or tap Sheet on the side bar (a sheet above a page with an arrow) to get there; tap Sheet again to go back to the page you came from. What you write above page 1 goes to the sheet. The sheet shows at the size it has when opened alone; it does not grow while the note is open, so ink you add below its end runs over page 1 until the next time you open the note. The highlighter makes nothing on the sheet, and the page buttons go from the sheet to page 1.

In the note beside a page the page buttons move through the book, so there is a quick way back: the small open book under the two corner arrows. One tap, with the pen or a finger, does what Close does: the note is saved and you are back in the book, where the page buttons turn pages again, at the page in the middle of the screen (all pages on one canvas) or the last page shown (one page at a time). It stays at the same place when a bar opens, so with the side bar open its buttons start under it. The pen never draws under it.

To highlight text, pick the highlighter on the top bar (a marker over a line) and draw over the words with the pen, from the first word to the last. When you lift the pen, the words from the one under the start of your stroke to the one under its end, in reading order, get a highlight. It is a real KOReader highlight: the book shows it, it is in the list of highlights and notes, and you can change or delete it there like one you made yourself. The colour follows the pen colour: red, blue or green give that highlight colour, black and grey give yellow. A stroke over no text (the margin, a picture, a scanned page without text) makes nothing and says so; the same words again make no second highlight. Undo takes the highlight away again, in the book too, and redo brings it back. A highlight belongs to the page where your stroke starts. Parentheses written with the pen do the same, without changing tools (see Parentheses make a highlight).

Every highlight of the page shows beside it, also the ones you made in the book by holding and dragging: a see-through band of colour over each line, under your ink, or a line under or through the words for KOReader's underline and strikeout styles. What you change in the book (the colour, the style, the start or end, a note you type on it) shows the next time you open the page here, and a highlight you delete in the book is gone then. To remove one here, pick Select, tap the highlight and choose Remove highlight in its menu (the button with three dots): it goes from the book too, and undo brings it back with its note. Show the text there shows the words and your note on them. The eraser and Clear pass over highlights. A page with highlights and no ink does not count as a page with notes, and Notes in this book does not list it, but it goes to the Mac (see Notes in this book). The highlighter and Remove highlight are only there beside a page as the book shows it now, not in other notes and not on a note of another layout, which shows its highlights as they were.]],
    },
    {
        "Pen writes on the page",
        [[
Test version. While you read, the pen writes straight on the page: underline, circle, a few words in the margin. No note opens. What you write goes into the note of that page, the same note Draw on this page opens, where you can see it and change it like any other ink. The eraser end of the pen erases the strokes it touches when you lift it. A finger still turns pages and opens the menus. You can rest your palm on the page: hands are ignored while the pen is near, and a resting hand until it lifts.

It is on from the start. Turn it off or on in the Draw menu of a book (Pen writes on the page), in Draw > Settings > Notes and books, or with "Draw: pen writes on the page on or off" on a tap or gesture in the gesture manager (Reader).

While it is on, the pen does not select text, follow links or open the menu: use a finger for those. A pen swipe does not open the canvas then; hold the pen key that pans in notes (Draw > Settings > Pen and tools, Pen key that pans) while you swipe, or use Draw on this page in the Draw menu. With that key held the pen does what it does in KOReader.

In an EPUB in scroll mode, with two pages side by side, or while the book is laid out again after a change, and in a PDF shown reflowed, the pen cannot write on the page: it says so once and does what it does in KOReader. In scroll mode, Draw on this page opens the note of the page to write in.

Pen highlights on the page, under it in the Draw menu of a book (or "Draw: pen writes or highlights on the page" on a tap or gesture), makes the pen a highlighter: draw over the words, from the first to the last, and when you lift the pen they get a KOReader highlight in the colour of the pen (red, blue or green; black and grey give yellow). No ink is written then. It stays on its words through every change of the font. Change or delete it as any highlight in KOReader, with a finger. The eraser end still erases ink. Tap the entry again to write. While the pen writes, parentheses around the words highlight them too (see Parentheses make a highlight).

In an EPUB, what you write stays with the word you wrote it at when you change the font or the margins (see Draw on this page).

What you write is saved a moment after you lift the pen, and at once when you turn the page, close the book, the tablet sleeps or a note opens. There is no undo, no colour choice and no toolbar here yet: the pen uses the colour and width set in Draw > Settings > Pen and tools.]],
    },
    {
        "Notes in this book",
        [[
A book has one note. It holds the pages of the book with what you wrote beside them (see Draw on this page), and above the first page a free sheet for everything else: your drawings, the drawings of highlights, pictures of pages.

In a book, Draw > Notes in this book lists what is in the note:
- Free sheet, always first: opens the note at the free sheet. The first time, it makes the book's note.
- The drawings of highlights and pictures, each with its chapter and page. Tap one to open it.
- The pages with notes, in page order: the pages you wrote on, not the ones that only have highlights. Tap one to go to that page in the book. Pages written with another font or layout show their ink at its words, and are listed at the page that now holds their text, marked "(written in another layout)"; those whose place is not known come last, marked "(other layout)". See Draw on this page.
- When there is nothing yet, a line says how to start.
- Picture of this page, last (see Picture of this page).

From the free sheet, scroll down to reach page 1 and the pages after it, or tap Sheet on the side bar (a sheet above a page with an arrow) to go to the page you were on before and back. The sheet gets a name after the book's title (or its file name, when it has no title) the first time you write on it; after that the same note opens, also when the book file was moved or renamed. Close (or the back key) brings you straight back to the page you were reading. The book's title and author go to the Mac with the note. On the Mac a book has one file, named like the note: the free sheet on top and under it the pages you wrote on and the pages with highlights, in page order. Each page shows with its text under your notes and highlights: for a PDF, when the PDF is in your Obsidian vault; for other books, as a picture of the page, which the tablet makes a moment after you write on it or make the highlight. A highlight you make, change or delete in the book reaches that file too, also on pages you never opened in Draw; a page whose last highlight you delete leaves it, unless you wrote on it. Only a book you wrote in with Draw, or opened its free sheet, has a file on the Mac: highlights alone make none. You can change that file on the Mac: move, change or delete what is in it, or add to it, and the change comes back to the tablet, into the sheet or the page it belongs to. What you add goes to the page it lies on or beside, or the nearest one that has notes. New page notes and the free sheet start on the tablet: the Mac only changes notes that are there. The highlights and the pages themselves are not changed from the Mac. When the hub cannot tell where a change belongs, it keeps the file as a copy named "(Mac edits ...)" beside it, so nothing is lost.

The notes list has one line for the book. Rename there or on the side bar renames the book's note. Delete there or on the side bar deletes the whole note of the book from this tablet: the free sheet and the notes of every page of the book. It asks first and says how many pages have notes. The book is then one line in Recently deleted and comes back from there as a whole. Highlights stay in the book. Nothing else deletes the notes of pages.

With Notes beside a page set to One page at a time, in an EPUB with two pages side by side, and for a few seconds while KOReader lays the book out again, Free sheet opens the free sheet alone, as an ordinary note.

A corner tap or gesture set to "Draw: note for this book" in an older version still works: the gesture manager now shows it as "Draw: free sheet of this book", and it opens the free sheet. For a new one, use "Draw: draw on this page".

A new book note starts with an empty page above the place where drawings for highlights go (below). Draw as in any note. The first thing you draw after opening the note from the book gets a small grey label just above it, such as "Ch. The Abbey, p. 41": the chapter and page you were reading. Where the book has its own page numbers (KOReader's reference pages), the label uses them. Only one label is added each time you open the note, and none when you draw nothing. Tap a label with a finger later: a small window offers "Go to p. 41". That saves and closes the note and turns the book to that place; when another book is open, or none, the book is opened there. KOReader's own Back (the back key, or the Go back action in the gesture manager) then returns to where you were before. A book that was moved opens from its new place, once you have opened its note from the book there. If the book file is gone, a message says so.]],
    },
    {
        "Draw note on a highlight",
        [[
Select text in the book (hold a word, then drag). The window over the selection has a Draw note button. It saves the text as a normal highlight, with the note "Drawing in Draw" so you can see it has one, and opens its drawing: the chapter and page and the quoted text stay at the top of the screen, and you draw in the space under it, which scrolls up and down with two fingers (it does not zoom). A very long quote is cut at about 40 percent of the screen; tap it to read it all. The pen does nothing on the quote. Close brings you back to the page.

A highlight you made before gets a drawing too: tap it and choose Draw note, under KOReader's own buttons. A note you typed on the highlight stays as it is; tapping such a highlight shows that note first, and Highlight menu there leads to the buttons. When the highlight has a drawing already, Draw note opens it.

To get back to a drawing: tap the highlight in the book and pick Open drawing (Highlight menu and Show note give KOReader's own choices). Draw note on the same text opens the same drawing. Or open Draw > Notes in this book, which lists them all.

All drawings of a book live in the book's note, side by side from y = 0 down, one column each. Opened as a whole (Free sheet in Notes in this book), tap the top of a column with a finger: Open drawing shows it on its own, and Close or the back key goes back to the whole note; Go to turns the book to its page. On the drawing screen, tap the quote for Go to, Show the whole quote and Whole note. A highlight in a scanned PDF has no text, so its drawing shows only the chapter and page.

The chapter and page, the quote and a picture at the top of a drawing are locked. To change one, open the whole note, pick Select, tap it, and choose Unlock in its menu (the button with three dots). It then leaves the top of the drawing: the drawing screen keeps at the top only what is still locked, and the unlocked part becomes an ordinary text or picture you can move, resize, erase or delete. The drawing stays linked to its highlight as long as one of these parts is left, locked or not. When all of them are deleted, tapping the highlight shows KOReader's own menu, and Draw note on its text makes a new drawing. Select the part again and choose Lock to put it back at the top, where it then lies: moved far down, it makes the top that much taller. Undo takes back each step.]],
    },
    {
        "Picture of this page",
        [[
Makes a drawing from a picture of the page, for a figure, a map or a scanned page. In the book, open Draw > Notes in this book > Picture of this page, or put "Draw: picture of this page" on a corner tap or gesture in the gesture manager (Reader).

The page shows with a bar at the bottom. Drag over the part to keep, with the pen or a finger; Whole page keeps all of it, Cancel goes back to the book. Then pick:
- Draw under it: the picture stays at the top of the screen, with the chapter and page, and you draw under it, as with a highlight.
- Draw on it: the picture goes at the top of the drawing space, as wide as the screen, and you draw over it. Eraser strokes and a resting pen leave it alone; a tap with Select, or a loop round all of it, selects it to move, resize or delete it, and the eraser held still on it for half a second removes it.
Cancel drags again. The drawing is kept in the book's note and listed under Notes in this book.]],
    },
    {
        "Sharp book text when zoomed",
        [[
At the size it has in the reader the page of an EPUB under your notes is exactly the reader's. Zoomed in or out Draw has to draw its words again, and that takes a moment. After every zoom does it each time, right after you let go. When you tap Clean leaves the page stretched, with jagged letters, until you tap Clean on the side bar; the pages on the screen then turn sharp and stay so until you zoom again. Never always leaves them stretched. PDF pages are always sharp.]],
    },
    {
        "Draw buttons on pictures in books",
        [[
Hold your finger or the pen on a picture in a book: a figure, a worked example, an equation. The picture opens full screen, as in KOReader, with a row of buttons above KOReader's own (Scale, Rotate, Close):
- Draw on it: the picture goes at the top of the drawing space, as wide as the screen, and you write on it, for example to work through the example with its numbers.
- Draw under it: the picture stays at the top of the screen, with the chapter and page, and you draw under it.
- Open drawing: only when you made a drawing of this picture before; it opens the newest one.
Close goes back to the book. The drawing is kept in the book's note and listed under Notes in this book.

In a PDF the picture is found around the place you hold. A picture made of drawn lines, such as a diagram or an equation, is found by its lines and by the labels and text that touch them. The viewer shows what was found, so you can check it before you draw. Holding text still selects text, also text over a picture, such as the text of a scanned page or a label on a figure. When the picture is not found the way you want, use Picture of this page, which lets you keep any part of the page.

This is on by default. Off, a long press does what KOReader does: the plain picture viewer in EPUB and other reflowable books, and nothing new in PDFs.]],
    },
    {
        "Hub address, Hub port, Pair with Mac, Forget this Mac, Test connection",
        [[
The address of the computer that runs the hub. Tap Hub address to type a new one or pick one you used before; the last 8 are kept. Remove the other addresses, at the end of that list, drops every address but the one in use; your pairing with the Mac is kept. Use the IP address, not a name: a name is looked up every time a note opens and the screen waits for it. The port is 8788 unless you started the hub with another one.

Find the Mac on this network, under Hub address, asks the Wi-Fi network which hubs are there and lists each with its name, address and whether this tablet is paired with it. Tap one to use its address. When the address of a paired Mac changes, the tablet finds it this way by itself: while the saved address does not answer, it asks the network, and it switches to the new address once the Mac proves itself there with the certificate it showed at pairing. An answer alone never changes anything. Some routers keep these questions from a Mac on a cable; then type the address.

Before the first sync with a Mac, open pairing on the Mac: choose Pair a tablet in the KoboDraw panel, or run kobodraw-hub pair in a terminal. It stays open for 3 minutes. Now tap Pair with Mac. With no address set, or when the address does not answer, the tablet looks for a Mac with pairing open and pairs with it; if several have it open, pick one. The tablet shows a code of 16 letters and digits. The Mac asks for it; type it there. If the tablet says the Mac is not ready to pair, open pairing on the Mac and tap Pair with Mac again. When the code matches on both sides the tablet says which Mac it paired with, and from then on it connects by itself. The connection is encrypted, and the tablet only talks to Macs it paired with. Pair once with each Mac; after that, switching between them is just picking the address under Hub address.

If the tablet says it is not paired with the Mac at an address, or that the Mac's certificate changed, it stops connecting. Pair with that Mac, or tap the sync cell or pick the address again to try once more. If it says the Mac forgot this tablet, it stops connecting until you pair again. The sync cell shows Pair while the tablet waits for one of these. Forget this Mac removes the pairing of the Mac at the address in use from the tablet and keeps the others; to remove the tablet on the Mac as well, forget it there too.

Test connection tells you right away whether the tablet can reach the hub. When Wi-Fi is off, Pair with Mac, Test connection and Find the Mac on this network turn it on first, while a window with Cancel waits for it. Notes are always saved on the tablet first, so drawing works without a hub; changes are sent when the connection comes back.]],
    },
    {
        "Notes",
        [[
The notes list shows your notes, newest first. Tap a note to open it. Long press a note to rename, delete or export it, to send it to the Mac, or to share it by email (see Email). The first lines of the list are + New note, Sync notes now, Delete notes and, when there is something in it, Recently deleted.

A book has one line, named after the book, also when only its pages have notes. Tap it to open the book at its note: the free sheet, or the page you wrote on last when the free sheet is empty; when the book is not open, it opens first. When the book is no longer on the tablet, the free sheet opens alone and a message says so. Open last note opens a book's note the same way. Delete on a book's line deletes the whole note of the book: the free sheet and the notes of all its pages (see Notes in this book). Export, Send to Mac and Share by email on a book's line take the free sheet only. A line of a book whose pages alone have notes offers only Delete.

Opened from a note (Notes or Delete on the side bar, or Draw > Notes in the menu over the note), the list is turned the way the note was, and the note you open from it opens that way too. Closing the list without opening a note turns the screen back to KOReader's own rotation.

Delete notes lets you delete many notes at once. Tap notes to select them: a selected note has a filled box in front of its name, the others an empty box. Tap a selected note again to unselect it. Select all selects every note (it reads Select none when all are selected). The title says how many notes are selected. Tap Delete the selected notes, then Delete in the question. Cancel leaves without deleting. The notes go to Recently deleted; the Mac keeps its copies.

Recently deleted holds the notes you deleted on the tablet and the ones whose file was deleted on the Mac (see Sync notes now), each for 30 days, then they go for good. Each line says how many days are left. Tap one and pick Restore to put it back in the notes list and on the Mac, or Delete for good. Delete all for good, the first line, empties the list. A book is one line, with all its pages.

A note whose file cannot be read (cut short or damaged, for example after the storage failed, or saved by a newer version of Draw) stays in the list, at the top, under the name it last had, with "cannot be read" where the date goes. Tap it to see what is wrong and where its file is. Draw never changes or replaces such a file. Delete in that window moves it to Recently deleted as it is, after asking once more, and Delete of the whole note of a book takes the notes of its pages that cannot be read along too. Copy the file to a computer over USB to look at it; if the note went to the Mac before, the hub there keeps a copy. A note saved by a newer Draw opens again after Update. Delete notes shows such a note greyed out and never selects it. When the note of a book cannot be read, Free sheet and Draw note say so, Notes in this book has a line that says so, and no second note is made for the book.]],
    },
    {
        "Sync notes now",
        [[
Notes go to the Mac and changes come from it by themselves while Wi-Fi is on: at once while a note or the canvas of a book is open, otherwise a few seconds after you wrote on a page, closed a note, opened a book or Wi-Fi came on. Sync notes now does it right away, turns Wi-Fi on when it is off, and tells how it went. A change made on the Mac while you read, with no note open, waits for one of these moments or this tap. It is in the Draw menu under Notes and on the second line of the notes list. It makes your notes the same on the tablet and on the Mac: it finds every note that is not the same on both, sends it and brings back what changed on the Mac. Then it says to which Mac and how many notes went, or why it could not: not paired, or Wi-Fi did not connect. When the Mac does not answer, it asks where to sync instead (see below). When Wi-Fi is off, the tap turns it on first, while a window says the notes wait for Wi-Fi; nothing can be drawn meanwhile, and Cancel there stops the sending. To send just one note, long press it in the notes list and tap Send to Mac; that note goes even when the Mac already has it, and other notes that differ go along.

When the tablet is paired with more than one Mac, it first asks which one, listing each Mac by name with its last known address and the one in use first. The Mac you pick becomes the hub address in use, as if you had picked its address under Hub address. With one paired Mac it does not ask. On an open note the same list comes up when you hold the sync cell. When the Mac does not answer, the list comes up again, also with one paired Mac, titled with the Mac that did not answer. The list also has Find the Mac on this network and Type an address, the same as under Hub address; the Mac or address you pick there becomes the one in use and the sync starts again. Cancel sends nothing; the notes stay on the tablet.

The screen waits while the notes go, with a message that names the Mac. If the Mac holds changes made there, it sends the merged note back and the tablet keeps both sides' changes.

Deleting a note on the tablet never deletes it on the Mac. The other way round it does: when you delete the file of a note in Obsidian, or move it out of the folder of your drawings, the next sync moves the note on the tablet to Recently deleted, and the message says how many went. A note you wrote in on the tablet since stays, and goes back to the Mac. An open note stays until it is closed and the tablet syncs again. Put the file back in Obsidian and the note comes back on the tablet by itself at the next sync.]],
    },
    {
        "Speed test",
        [[
Measures how fast the tablet and this app are, and writes a plain text report. It is in Draw > Settings > Problems and tests and in the dialog shown when a note closes; from an open note, open the menu over it. An open note closes for the test and opens again at the end as it was, a book note with its book and on the drawing it showed.

The whole test takes about seven minutes. It runs in parts and asks before each one, so any part can be skipped. First it times drawing work without the screen. Then it times every kind of screen update; the screen shows flashing boxes for about three minutes, so do not touch it until it asks a question. It asks ten: four after experiments where updates overlap on a square near the top (is the square gone and the screen all white, or is a small black box there), then six about a black square sent with different settings. Then a blank note opens three times, once per live ink refresh mode (DU, A2, A2 pen mode): scribble with the pen for 5 seconds each time, then say whether ink appeared under the pen (sharp, faint or broken, or not at all). Last, a dense note opens three times, once per drag refresh mode (fast, A2 fast, DU): drag it with one finger for 5 seconds each time, then say whether the page followed your finger (and looked right, or with marks or missing parts, or stood still). Nothing is drawn into your notes and no setting changes. The experiments, the new modes and the questions are new in version 3 of the report and not yet tried on the tablet.

The report shows on the screen at the end. It is saved in the kobodraw/reports folder of KOReader's data folder. If the Mac is not reachable, it stays on the tablet; a later successful Sync notes now sends waiting reports. When Wi-Fi is on and a paired Mac answers, the hub saves it and the tablet records that it was sent.

If the test ever stops with nothing to tap, hold the power button for about three seconds until the tablet says Powered off, then turn it on again. Only that run's report is lost.]],
    },
    {
        "Send logs to the Mac",
        [[
Use this after turning on Debug logging and doing the thing that went wrong. It sends reports waiting on the tablet, then the end of KOReader's crash.log with the device, KOReader and plugin versions and the reportable settings. Settings marked private, including pairing details, email account values and folders, are left out. It is in Draw > Settings > Problems and tests, under the two speed tests. If the Mac does not answer, the log stays in the tablet's kobodraw/reports folder and Sync notes now tries saved reports again after the notes sync succeeds.]],
    },
    {
        "Picture speed test",
        [[
Measures how the tablet handles notes with pictures, and writes a plain text report like the Speed test. It is in Draw > Settings > Problems and tests, under Speed test. An open note closes for the test and opens again at the end.

After you tap Start it runs by itself for about ten minutes: do not touch the screen. It uses nine pictures that come with the plugin (screenshots of a text editor, a code editor, a terminal, web pages and whole Mac screens, a window with a see-through shadow, and a photo as JPEG): it times reading and decoding each and making the screen-sized copy of the large ones, then on throwaway notes with ink and shapes it adds 0, 1, 3, 6 and 10 pictures, a mix of kinds and 8 large ones, opens the note again, drags it with a made up finger, also once right after the drag before and once right after writing, zooms it and drags it zoomed, selects a picture with the lasso and moves and resizes it (and in the note without pictures moves a few lines of ink), and reads how much memory the pictures take. Between steps a window with Cancel shows for a moment; tap Cancel to stop early and get the report of what was done.

The throwaway notes are kept apart from yours and deleted at the end; no setting changes. The report shows on the screen, is saved in the kobodraw/reports folder of KOReader's data folder as a pictures file, and when Wi-Fi is on and a paired Mac is reachable it also goes to the Mac. If it cannot be sent, a later successful Sync notes now tries it again.]],
    },
    {
        "Update",
        [[
The last entry of the Draw menu. Asks GitHub for the releases of Draw and shows the installed version and the newest release. Nothing is checked at any other time. When Wi-Fi is off it is turned on first. A newer release is installed only when you tap Update. With the latest version already installed you can Install again, to repair a damaged installation; when the installed version is newer, or is a development build without a version number, the question says so and installs the release only when you tap Install.

Other versions lists every version on GitHub that can be installed, newest first, with its size; tap one to install it. Test versions (a version with a dash, like v0.14.0-book.1) are early builds of a feature, listed there too. When a test version is installed, Update also offers newer test versions of the same kind (pdf), and then the release that follows.

The download goes over a secure connection to GitHub only, with GitHub's certificate checked, and the files are checked before the plugin is replaced: the checksum the release publishes, the files in the zip, and the version inside it. The screen waits meanwhile with a message and the progress. When anything fails a message says what, and the installed Draw stays as it was. When GitHub's limit of 60 checks an hour from one network is used up, the message says when to try again.

At the end KOReader asks to restart; an open note is saved and closed first. Until KOReader restarts the old version keeps running, so restart before you go on drawing. The update works in the folder kobodraw-update next to KOReader's plugins folder and deletes it when done; leftovers of an update that stopped halfway go at the next Update.]],
    },
    {
        "Live ink refresh",
        [[
The screen update used while the pen moves. DU is the default and the one known to work. A2 is KOReader's other fast update. A2 pen mode sends the update straight to the display driver with its handwriting flag. It is meant to be the fastest, but it is an experiment that may show no ink at all; if the driver refuses it the app falls back to DU by itself. UI is slower but can show some colour while you write. If live ink looks broken or does not show, go back to DU.

Where you write on a picture, every mode uses the UI update instead, so the picture stays as it is around the pen rather than turning into black and white boxes until the clean-up; the ink there takes about a tenth of a second longer to finish. The lasso line and the eraser do the same over a picture.]],
    },
    {
        "Refresh every N samples, Refresh interval",
        [[
How often live ink is pushed to the screen. An update goes out after N pen samples or after the interval in milliseconds, whichever comes first. The defaults, 100 samples and 16 milliseconds, mean updates are paced by time, about one per screen frame. Lower the interval for ink that follows the pen more closely; raise it if the screen cannot keep up and ink arrives in bursts. An interval of 0 turns the timer off so only the sample count decides.]],
    },
    {
        "Clean refresh delay",
        [[
Live ink is drawn with a fast, rough update. After the pen has been away from the screen for this many milliseconds (hovering counts as near) the touched area is redrawn sharp and in its real colour. A short delay such as 30 makes ink turn sharp almost at once but can flicker between quick strokes. The default of 600 waits until you pause writing. The clean refresh also waits until the screen is done with the last fast update over that area, so with 30 it comes about a quarter of a second after the last ink.]],
    },
    {
        "Clean refresh of black ink",
        [[
How that clean refresh is done when the touched area holds only black ink. Full is the default: the sharpest result, but fresh ink briefly disappears and comes back. Gentle only updates the pixels that changed and does not blink; it can leave faint traces of the fast update. Off skips it: black ink stays as the fast update drew it. Coloured ink, fills and pictures in the touched area always get the full refresh, because colour only shows with it; black ink away from them does not, even when the note holds pictures elsewhere.]],
    },
    {
        "Pen width multiplier, Shape width multiplier",
        [[
How many screen pixels one unit of stroke width takes at normal zoom. Pen strokes use 4.25, which is how wide Excalidraw draws them on the computer, so the thin, medium and thick pens draw 4, 9 and 17 pixels wide and look as heavy on the tablet as on the computer. Shapes, lines and arrows use 3: 3, 6 and 12 pixels, and arrowheads are drawn that many times bigger than Excalidraw draws them, so a head keeps its size next to its line. These only change how things look on the tablet, not what is saved.]],
    },
    {
        "Eraser radius",
        [[
Size of the eraser, in screen pixels at normal zoom. A bigger radius erases more with each pass. The default is 12.]],
    },
    {
        "Default color, Default width, Text size",
        [[
The colour, the stroke width and the text size the toolbar starts with. Picking another one in the toolbar changes these too.]],
    },
    {
        "Page pattern of new notes",
        [[
The pattern a new note starts with: None, Lined, Grid, Dots or Millimetre paper. Each note keeps its own pattern, and each book one for its whole canvas; change it inside a note with the Page button on the side bar or with Page at the bottom of the Style panel. The pattern stays on the tablet: the computer and the exported file do not show it.]],
    },
    {
        "Pen key that pans",
        [[
The stylus has two keys. One pans while held, selects with a tap and opens the tools beside the pen when the pen rests; the other erases. If your pen erases when you expect it to pan, pick the other key here.]],
    },
    {
        "Snap shapes when the pen rests",
        [[
On by default. Draw a line, rectangle, ellipse or diamond with the pen and keep the pen down and still at the end for about half a second: the stroke turns into that shape. Turn this off if strokes turn into shapes when you do not want them to. It applies to the next stroke.]],
    },
    {
        "Parentheses make a highlight",
        [[
Write ( before the first word and ) after the last one with the pen, in either order: when you lift the pen from the second one, the words between them become a KOReader highlight and the two marks go. It works the same on the page of a book (while Pen writes on the page is on) and in the note beside the page, also with one mark written in each. The highlight has the colour the pen's ink gives with the highlighter: red, blue or green, and yellow for black and grey.

Write each mark in one stroke, about as high as the line or up to twice that, clearly bent and close to its word. Both must be on the same page. One mark alone stays ink, and so do both when there are no words between them or the words have this highlight already. A bar, a slash or a bracket over several lines never counts. In the note beside the page, undo takes the highlight away and brings the two marks back. On the page of the book there is no undo: tap the highlight and delete it. On the free sheet, in a drawing and in your own notes parentheses are ordinary ink.

Turn it off when you want to write parentheses around the text itself.]],
    },
    {
        "Pen reports no pressure",
        [[
Turn this on only for a pen that never reports pressure, when touching the screen draws nothing. The app then tells touch from hover in another way. It also switches by itself after 40 samples without pressure, so you rarely need it.]],
    },
    {
        "Live ink in pure black",
        [[
The fast update can only show black and white, and dark grey ink would stay invisible until the clean refresh. With this on, ink is shown black while you write and gets its real colour at the clean refresh. Leave it on unless you use the UI refresh mode.]],
    },
    {
        "Dither live refresh",
        [[
Asks the display driver to dither the fast update. It can make grey and coloured ink visible while writing, at the cost of a grainier line. Off is the normal choice.]],
    },
    {
        "Refresh while dragging the page",
        [[
What you see while you drag the page with a finger or with the pen key held, and while you pinch. A2, fastest, the default, shows the page moving in rough black and white frames sent straight to the screen, each one as soon as the screen is done with the one before: the first with the same quick update live ink uses, the rest with a still quicker one; colours and fills come back when you let go and the page is redrawn cleanly a moment later. Fast (DU) sends every frame with the update live ink uses: a little slower, pick it if A2 looks smeared. DU through KOReader sends the same frames the way older versions did, slower again; pick it if the others leave the page still while you drag. Off leaves the page still while you drag and shows it at its new place when you let go, with one clean redraw and no rough frames at all. The Up and Down buttons on the side bar scroll without any drag. While you drag, each picture shows as a white box with a black border and a cross, at the place the picture moves to, and the picture is drawn there when you let go. While you pinch, a picture shows roughly stretched from the size it had and is drawn sharp when you let go; a picture not shown before stays a thin grey outline until then. Should stretching the pictures slow the frames down, the rest of that pinch shows outlines instead. A drag that turns into a pinch shows the pictures again from then on. Moving or resizing a selection with the pen shows it the same way, in rough black and white frames each sent as soon as the screen is done with the one before (with A2, fastest the same quick update as Fast, never A2); a picture in it shows as the same box until you lift the pen, and then the picture and the colours come back.]],
    },
    {
        "Refresh after pan or zoom",
        [[
What happens when a drag or zoom ends. Full flashes once and leaves a clean page, also with a picture on the screen. Partial does not flash but can leave faint traces of the old position. Pick Partial only if the flash bothers you.]],
    },
    {
        "Show pen diagnostics, Debug logging",
        [[
Diagnostics draws a line of pen and refresh numbers under the top bar while the top bar is open, and adds that line to the log when Debug logging is on too. While the pen or a drag is in use the line also shows speed numbers over the last half second: pen (time the app spends per pen sample), input (how old a pen sample is when the app gets it), ink (how old the newest sample is when its ink goes to the screen) and drag (frames per second, time to draw a frame, and the frame time the app paces drags to), each as average and max in ms. Debug logging writes refresh, pen and screen details to the KOReader log. Both are for finding problems; leave them off for normal use, since they cost a little speed.]],
    },
    {
        "Display power down delay",
        [[
How long the display chip stays powered after an update while a note is open. With a higher value the first stroke after a pause appears sooner, and the battery drains a little faster. 5000 is a good balance. 0 leaves the device default alone.]],
    },
    {
        "Boost CPU while drawing",
        [[
Turns on the second processor core and runs the processor at full speed while a note is open. Try it if ink lags behind the pen. It uses more battery.]],
    },
    {
        "Safe painting",
        [[
Off, the normal choice: strokes are painted by writing straight into the screen memory, which is the fastest way, and a page drag moves the picture already drawn. On: everything is painted through KOReader's own drawing calls, one small square at a time, as older versions did, and every drag frame is drawn in full, with grey outlines for the pictures while you pinch (boxes while you drag, as always). Drawing and dragging get slower. Turn it on only if KOReader crashes while you draw or ink shows up in wrong places, and tell the developer. It applies from the next drawing on, also with a note open.]],
    },
    {
        "Screen updates through KOReader",
        [[
Off, the normal choice: on this Kobo the app sends its screen updates straight to the display driver and holds each one back until the screen is done with the update before it on the same spot, because the driver redraws overlapping updates with a much slower one. On: every update goes through KOReader instead, as on other devices and in older versions; pages and menus still work, but drags and the clean-up after writing get slower, and live ink in A2 pen mode becomes DU. Turn it on only if the screen does not show what you did (a button that does not change, a page that stays rough after a drag, ink that does not get cleaned), and tell the developer. It is in Draw > Settings > Problems and tests. With a note open it takes effect there at once, either way, and the whole page is shown again.]],
    },
    {
        "Open notes with the toolbar shown",
        [[
Off: a note opens with only the two arrows in the corner, leaving the whole page free. On: the top bar is open from the start.]],
    },
    {
        "Bars on the right",
        [[
Off: the two arrows and the bars they open sit in the top left corner. On: they sit in the top right corner, so a left hand that holds the pen does not cover them. The top bar then opens to the left, with its buttons in the same order seen from the corner, and the side bar runs down the right edge; the Done button of writing in a box moves to the top left. With a note open the bars move at once.]],
    },
    {
        "Send notes before sleep",
        [[
Off: notes go to the Mac by themselves while the Kobo is awake and Wi-Fi is on, and when you tap Sync notes now. On: also each time the Kobo goes to sleep, if Wi-Fi is on and the Mac answers, the same sync as Sync notes now runs first: notes that differ go to the Mac, and changes made on the Mac come to the tablet. Turn it on when you often put the Kobo to sleep right after writing. Wi-Fi is never turned on for it and nothing is asked; with Wi-Fi off the Kobo sleeps at once.

A message shows only while notes really go. When the Mac does not answer, for example away from home, the Kobo sleeps about 2 seconds later. With many notes it stops after about 10 seconds and sends the rest at the next sleep. Notes that did not go stay on the tablet and go the next time. With a note open it does the same; only when the pen touched the screen in the last second it sleeps without a sync. Powering off or restarting sends nothing. With a name instead of a number as Hub address, looking up the name can take longer.]],
    },
    {
        "Send pen hover to the Mac",
        [[
While the pen floats just above the screen its position is sent to the computer, which shows a crosshair there. This lets you aim before you touch down. It only sends anything when the computer has asked for it. Turn it off to save a little battery and network traffic.]],
    },
    {
        "Export folder",
        [[
Where Export in the notes list puts .excalidraw files, named after the note. A file there is replaced only by a new export of the same note; another note of the same name gets a name with (2), (3) and so on. Empty means a kobodraw folder in the KOReader home folder, or /mnt/onboard/kobodraw when no home folder is set.]],
    },
    {
        "Email",
        [[
Share by email sends a note, or the selected part of one, as an email with two files: a picture of it (PNG) and an Excalidraw file that opens on excalidraw.com, pictures included and unlocked, so they can be moved and resized there. The tablet sends it straight to your mail service over Wi-Fi; the Mac is not needed. Share it with the envelope button on the side bar of an open note, with Share by email in the menu of a selection (the button with three dots), or by holding a note in the notes list. A window shows the address it goes to, taken from Send to; change it there for this one email, or type several addresses with commas between them, then tap Send. When Wi-Fi is off it is turned on first, while a window says the email waits for Wi-Fi; nothing can be drawn meanwhile, and Cancel there stops the email. The window also goes when KOReader gives up on Wi-Fi, which it says itself after about 45 seconds; the same holds for every window that waits for Wi-Fi. The screen waits while the email goes, which can take a few seconds for a large note, and a message then says it was sent or what went wrong. The subject is the name of the note, with (selection) after it for a selection.

The settings, in Draw > Settings > Email (the same list opens from the share window when email is not set up yet):
Mail server: the address of the mail service's sending server, for Gmail smtp.gmail.com. Nothing is guessed from your address; fill it in yourself.
Port and Security: SSL/TLS goes with port 465, STARTTLS with port 587. Both are encrypted, and the tablet checks the server's certificate before it sends anything; there is no unencrypted choice.
Account: the name you log in with, for Gmail the full email address.
From address: the sender shown on the email. Leave it empty to send from the account.
App password: the password the tablet logs in with. The menu only says whether one is set; it never shows it. It is stored on this tablet in KOReader's settings, which is why a separate email account for the tablet is the safest choice. Turn KOReader's debug logging off while you type it (file browser top menu, Tools, More tools, Developer options, Enable debug logging): while it is on, KOReader's keyboard writes every key you type to its log.
Send to: where shared notes go unless you change it when sharing.
Send test email: sends a short email without files to Send to and says whether it worked, or exactly what went wrong.

Setting up Gmail: make a new Google account just for the tablet, so the tablet never holds the password of your own account. In that account turn on 2-Step Verification (Google Account, Security). Then make an app password (Google Account, Security, App passwords; search for App passwords if you cannot find it) and name it Kobo. Google shows 16 letters once. On the tablet set Mail server smtp.gmail.com, Port 465, Security SSL/TLS, Account the full Gmail address of that account, App password the 16 letters (type them with or without the spaces Google shows; spaces are left out), and Send to your own address. Then tap Send test email. An app password can be deleted in the Google account at any time, which locks the tablet out.

Gmail takes emails of up to 25 MB; the tablet refuses larger ones before sending. Share a selection, or a note with fewer or smaller pictures, when a note is too large.]],
    },
}

-- The whole help as one text, a heading line followed by its paragraph.
function Help.text()
    local parts = {}
    for __, section in ipairs(Help.SECTIONS) do
        parts[#parts + 1] = section[1]:upper() .. "\n" .. section[2]
    end
    return table.concat(parts, "\n\n")
end

return Help
