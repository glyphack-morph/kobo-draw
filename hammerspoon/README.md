# KoboDraw Spoon for Hammerspoon

KoboDraw draws the pen strokes from the kobo-draw hub on top of your Mac screen. The overlay is transparent and click-through. You keep using your apps while the drawing sits on top.

It connects to the hub at ws://127.0.0.1:8787/ws as a viewer (protocol version 3), with the hub's local token. It shows the note the tablet is showing, and it draws strokes live while you write. It also opens pairing on the hub (Pair a tablet), shows the prompt when a tablet asks to pair, and holds two switches that decide whether the tablet may click on the Mac and ask for screen pictures. Notes arrive as Excalidraw documents and elements, so the overlay draws freedraw, rectangle, ellipse, line, arrow and text elements. Other element types are skipped.

Tested with Hammerspoon 1.1.1.

## Install

mise run install copies the Spoon to ~/.hammerspoon/Spoons/KoboDraw.spoon when ~/.hammerspoon exists. To copy only the Spoon, run:

```sh
mise run hammerspoon:install
```

Run it again after you change the Spoon, then reload the config. The hub binary comes from mise run server:install.

## Add it to init.lua

Add these lines to ~/.hammerspoon/init.lua and reload the config:

```lua
hs.loadSpoon("KoboDraw")
spoon.KoboDraw:run({
    hotkey = { { "cmd", "ctrl", "alt" }, "p" },
    hub = { export = os.getenv("HOME") .. "/Kobo notes" },
})
```

run is the only function. It does four things:

- Starts the hub as a detached process.
- Starts the overlay hidden and connects to the hub. Show it with Toggle overlay in the chooser.
- Binds the hotkey to the chooser. Here it is hyper P (cmd, ctrl and alt held, the same hyper key the Clay spoon uses).
- Waits for the hub and then prints a ready block in the Hammerspoon console: the live page URL, the address and port to type into the tablet for each network interface, the export folder, whether a tablet is connected and the overlay state.

Everything else is in the chooser.

The options of run, all optional:

- hotkey: { mods, key } that opens and closes the chooser. Default hyper P.
- hub: options for the hub process, see Starting the hub. Set it to false if you run the hub some other way.
- overlay: options for the overlay, see Overlay options.

### hs.ipc

If you never use the hs command line tool, remove require("hs.ipc") from your init.lua. Any program running as you can run Lua inside Hammerspoon through it, and Hammerspoon holds the Screen Recording and Accessibility permissions. Removing it closes that one local route. Programs running as you can still edit init.lua, so it narrows the risk, it does not remove it. The hs examples under Test it need hs.ipc.

## Local token

Every request to the hub's local port 8787 carries the local token. The hub makes it on its first start and keeps it in <data-dir>/local-token, by default ~/Library/Application Support/kobo-draw/local-token.

- The overlay reads the file every time it connects, with white space at the ends trimmed. It sends the token as the first WebSocket frame, {"t":"auth","token":"..."}, before anything else.
- Every /api request (the screen picture upload and delete, the status check in announce, the paired tablets list, opening pairing) sends it as Authorization: Bearer <token>. Those read the file each time too.
- When the file is missing the console says so once, with the path, and the overlay tries again every 2 seconds.
- When the hub closes the connection before it sent anything, the console says the token may not be the one the hub uses. This happens when the overlay reads the token from another data folder than the hub uses. Pass the same folder to run with hub = { data = ... }.
- kobodraw-hub token prints the token. kobodraw-hub token -new makes a new one. The hub then closes every WebSocket and the overlay reconnects 2 seconds later with the new token, without a reload.

## Starting the hub

run starts ~/.local/bin/kobodraw-hub detached through the shell with nohup, so it keeps running when Hammerspoon quits or reloads its config. When a hub from that binary is already running nothing happens, so a config reload never starts a second copy, with two exceptions. A hub that started before its binary was last written (an update installed while it ran) is restarted, as with Restart hub. And when a Restart hub still waits for the old hub to exit, the reloaded Spoon takes over the wait and starts the new hub once the old one has exited. Only the hub itself counts as running: kobodraw-hub pair and the other subcommands are never taken for it, nor stopped.

A kobodraw-hub from another path that listens on the hub's ports (an old install location, say) would keep the hub from starting. run and Restart hub find it (lsof on the http and tcp ports, then only a process that is a kobodraw-hub from any path), say in the console which process and command line it is, tell it to stop the same way as the hub's own (SIGTERM, so it saves and exports first; it is never killed), and start the hub once it has exited. Another program on those ports, and a hub on other ports, are left alone. Up to 0.12.5 Restart hub only stopped hubs from the configured binary, so the old one kept the ports and the new hub could not start.

When the hub the Spoon started exits at once, an alert (for 10 seconds) and the console say why, with the last line it wrote to its log: for one, that another hub runs with its data folder, and which process that is, or that a port is taken. Up to 0.12.5 the console only said, 30 seconds later, that the hub did not answer.

The hub options of run:

- data: the hub's data folder, passed as -data. The overlay reads the local token from this folder. Leave it out for the hub's default, ~/Library/Application Support/kobo-draw.
- export: folder for exported files. Leave it out to turn export off.
- clips: folder for selections the tablet sends with Send to computer, passed as -clips. Leave it out for the hub's default: Clips inside the export folder, or ~/Downloads/Kobo clips without export.
- obsidian: notes and clips are written as the Obsidian Excalidraw plugin's .excalidraw.md files by default. false passes -obsidian=false, so they are plain .excalidraw files instead. Only this option sets the format. With .excalidraw.md, the hub replaces its own .excalidraw exports with .excalidraw.md files at its next start (Restart hub in the chooser); see Obsidian in server/README.md.
- book_pages: "all" passes -book-pages all, so the canvas of each book shows every page of the book, not only the pages with notes. Leave it out for the hub's default, noted. See Book canvases in server/README.md.
- http and tcp: listen addresses, passed as -http and -tcp. Left out, the hub uses localhost:8787 and :8788. The hub refuses an http address that is not this Mac (localhost, 127.0.0.1 or ::1), so :8787 does not work. With another http port, give the overlay the same port in its url.
- no_discovery: true passes -no-discovery, so the hub does not answer the tablet's search of the network and the tablet needs the address typed. Default false. macOS may ask whether Hammerspoon may find devices on the local network; without that the tablet may not find the hub (see Finding the hub in server/README.md).
- bin: another hub binary.
- log: file for the hub's output, default ~/Library/Logs/kobo-draw/hub.log.

After mise run server:install, pick Restart hub in the chooser to pick up the new binary, or reload the Hammerspoon config, which restarts a hub older than its binary.

## The chooser

Press the chooser hotkey (hyper P with the snippet above) to open a searchable list of every action. Press it again to close it. Type a few letters to filter; the search is fuzzy, so "frm rst" finds Reset frame. It uses the fuzzy chooser from the Clay spoon when ~/.hammerspoon/Spoons/Clay.spoon/fuzzy_chooser.lua exists, and a plain Hammerspoon chooser otherwise. The list is built each time it opens, so the labels show the current state.

- Open live page: opens the hub's live Excalidraw page as http://localhost:8787/#t=<local token>. The page saves the token and removes it from the address bar. The part after # never reaches the server. The line below the entry shows the address without the token. When the token file cannot be read, the page opens without it and asks for the token itself.
- Show frame or Hide frame: shows or hides the frame outline and its two handles.
- Reset frame: puts the frame back to the largest tablet shaped area centred on the screen.
- Send Mac screen to tablet: captures the whole screen (scaled to fit the tablet's screen on its side, whichever way the tablet is turned) and sends it to the tablet, which places it in the note as the Mac screen picture.
- Clear tablet background: removes the Mac screen picture from the note.
- Hover cursor: on or off: asks the tablet to start or stop sending the pen's hover position. The label shows the state the hub last reported.
- Allow tablet mouse: on or off: whether pen taps and pen scrolls from the tablet click and scroll on the Mac. Off by default. See Mac switches.
- Allow screen pictures: on or off: whether the tablet may ask for the screen. Off by default. See Mac switches.
- Pair a tablet: opens pairing on the hub for 3 minutes (POST /api/pair/arm with the local token). An alert says to tap Pair with Mac on the tablet now. While pairing is closed after failed tries, the alert says so and for how long. See Pairing a tablet.
- Paired tablets: the tablets that may connect to this hub. The line below the entry shows how many are paired and connected, from the list fetched when the chooser opened. Picking it fetches the list again and shows each tablet with its name, the day it was paired and whether it is connected now. Picking a tablet asks "Forget <name>?" and, after Forget, tells the hub to forget it. The hub closes that tablet's connections and it must pair again. Cancel is the default button.
- Toggle overlay: shows or hides the ink on the Mac screen. The text is always the same, so typing "toggle" finds it; the line below it says whether the overlay is shown now.
- Clear overlay: empties the Mac overlay. The note itself does not change.
- Follow tablet: show whatever note the tablet shows.
- Overlay to next screen: moves the overlay and the frame to the next screen. The frame keeps its relative position and size.
- Restart hub: stops the hub, and a hub from another path that has its ports (see Starting the hub), and starts it again with the hub options of run once they have exited, then prints the ready block. The old hub saves and exports pending notes first, which can take a while in a cloud folder: after 15 seconds the console says it still saves, and the wait goes on, also through a config reload, until it exits. After 10 minutes the old hub must be stuck: the console says to quit kobodraw-hub in Activity Monitor and pick Restart hub again. Up to 0.12.4 the wait ended after 15 seconds without a new hub, so a hub that saved longer left no hub running at all, and a config reload during the wait did the same. With hub = false in run it does nothing and says so in the console.
- Status: shows a one line summary (connection, note, element count, frame size) and prints the full status table in the console.

## The frame

The frame is the rectangle on the Mac screen that the tablet screen maps onto. It always has the tablet's shape, 1264 by 1680. Whatever the tablet shows lands inside the frame on the Mac. Send Mac screen to tablet always captures the whole screen, not only the frame.

- By default it is the largest tablet shaped area centred on the screen.
- Show it from the chooser. A thin grey outline with a small "Kobo" label appears, plus two handles of the same size, 26 by 26 points.
- Drag the handle in the middle of the top edge to move the frame anywhere on the screen.
- Drag the handle in the bottom right corner to resize it. The top left corner stays put and the shape stays the same. The smallest width is 200 points.
- A new frame is centred and three quarters of the largest size, so it has room to move. Grow it with the corner handle when you want the whole screen height.
- The frame stays inside the screen. The ink follows live while you drag.
- While the overlay is hidden nothing is drawn into its canvases and no redraw timer runs. Changes that arrive meanwhile are drawn in one pass when the overlay is shown again.
- While Mouse is on at the tablet and Allow tablet mouse is on in the chooser, a pen tap with the pen key that pans held arrives as a mouse message and the overlay posts a left click at the screen point the hover cursor would show; taps that follow within the system double click time and 8 points count as a double click. A pen scroll puts the pointer at that point and posts a pixel scroll event, so the content follows the pen. Both are ignored while the overlay is hidden. A click or scroll whose point falls outside the visible frame (the part of it on the screen) is dropped, not moved to the edge, so the tablet can only click inside the frame. With the tablet on its side that is the whole screen; with mapping = "canvas" it is the area the tablet view covers from the top left of the screen. Posting events needs the Accessibility permission for Hammerspoon.
- While the tablet screen is turned on its side (Turn on its side bar) the frame is not used: the tablet maps onto the whole screen from the top left corner, at one scale, so every point of the screen can be reached. The part of the tablet that does not fit, usually a strip at its bottom, maps below the screen. The frame outline then shows the whole screen without handles, and the saved frame comes back when the tablet is upright again.
- The frame is saved after every change (hs.settings key kobodraw.frame) and comes back after a reload, as long as that screen is still connected. Otherwise it starts centred on the main screen.
- When the overlay moves to another screen, or a screen changes size, the frame moves along and keeps its relative position and size.
- Hiding the frame only hides the outline and handles. The tablet still maps onto it.

## Close button

A small button with a cross sits inside the top right corner of the frame whenever the overlay is shown, also while the frame outline is hidden. Clicking it hides the overlay, exactly like Toggle overlay. Bring the overlay back from the chooser.

## Pairing a tablet

A tablet pairs once. It shows a one-time code of 16 letters and digits, like 7KQ2 M9XD 4RTA W8PN, and you type it on the Mac.

1. On the Mac, pick Pair a tablet in the chooser. The hub then accepts a pairing request for 3 minutes; kobodraw-hub pair in a terminal does the same. Without this the hub refuses every request at once, shows no prompt, and the tablet says to choose Pair a tablet on the Mac first.
2. On the Kobo, tap Pair with Mac.
3. The Mac shows a prompt: "<tablet name> (<its address>) wants to pair", with a code box and two buttons, Pair and Not now. Hammerspoon comes to the front for it, and the app you were in comes back afterwards.
4. Type the code and press Pair, or Return. Spaces, dashes and upper or lower case do not matter. I and L count as 1 and O counts as 0.
5. A code that is not 16 characters of the code alphabet shows the prompt again with a short hint and what you typed. It is not sent and does not use up a try.
6. Not now, or Escape, declines the request.
7. An alert says how it ended: paired, the code did not match, declined, timed out, or the tablet went away.

- The prompt opens on its own turn of the run loop, not inside the WebSocket callback, since it waits for you.
- The hub sends the request again when the overlay reconnects while it is open. A prompt that is already open, or a request this Mac already answered, opens no second prompt. A request that comes back with an error from the hub opens the prompt again and shows the error.
- If the request ends while the prompt is open, for example because kobodraw-hub pair in a terminal answered first, the answer is not sent. The prompt cannot close itself, so close it with either button.
- Pairing, declining or a request that times out closes pairing again; pick Pair a tablet again for the next tablet or try.
- The hub allows one request at a time and one prompt per minute. After 3 requests in a row that do not end in paired (a tablet that goes away after the prompt opened counts too), it stops pairing for 10 minutes.

## Mac switches

Two switches in the chooser, saved with hs.settings so they survive a reload:

- Allow tablet mouse (key kobodraw.allowMouse). Off by default. While it is off the overlay ignores every mouse message from the tablet.
- Allow screen pictures (key kobodraw.allowScreen). Off by default; a choice saved before keeps its value. While it is off the overlay answers a screenshot request from the tablet with {"t":"background","note":<id>,"error":"Screen pictures are off on the Mac. Turn on Allow screen pictures in the KoboDraw chooser there."}, which the tablet shows, and captures nothing.

## Hover cursor

When hover is on, the tablet sends the pen's position while it floats above the glass. The overlay shows it as a small crosshair: a ring with four ticks, dark grey with a thin white edge so it shows on light and dark content. It keeps its size at any zoom. It hides when the pen leaves hover range, when a stroke starts, or when no position arrives for 0.4 seconds.

Hover is on by default. Turn it on and off from the chooser. The choice is saved with hs.settings (key kobodraw.hover; no saved value means on) and sent to the hub every time the overlay connects, so it survives a reload and a hub restart. The hub also starts with hover on. The tablet can still refuse it with its own setting.

## Selections from the tablet

When the tablet sends a selection with Send to computer, the hub saves it as an SVG and an .excalidraw file in its clips folder (an .excalidraw.md file with the obsidian option) and tells the overlay, which shows the alert "Kobo selection saved: <name>" for 4 seconds and logs the full path in the console. Not tried in Hammerspoon yet.

## Mac screen to tablet

Send Mac screen to tablet, or the screenshot button on the tablet, does this:

1. Hides every overlay window for a moment.
2. Captures the whole screen and scales it to fit the tablet's screen lying on its side, also on a Retina screen and also while the tablet is upright: 1680 pixels wide on a screen that is wider in shape than the tablet (1680 x 1050 for 16:10), 1264 high on one that is narrower. With the tablet on its side that is the tablet's own scale, so the picture lines up with the mapping. Up to 0.11.0 an upright tablet got only the screen inside the frame.
3. Shows the overlay again.
4. Flashes the whole screen white with a blue edge for a moment and shows the alert "Sending screen to tablet". This happens on every capture, also while the overlay is hidden, so a capture never goes unnoticed.
5. Posts the PNG to the hub at /api/notes/<note id>/background with the local token. The hub sends it to the tablet, which puts it in the note as a locked picture (an Excalidraw image element) below the ink, fitted with its own proportions into the part of the page it showed when it asked (or shows now, when you sent it from the chooser), from the top left corner. A new one replaces the earlier one. The picture is then part of the note: the live page shows it and it is saved and exported with the note. The overlay does not draw pictures; it skips image elements like other unknown types.

- A request from the tablet is only served while Allow screen pictures is on. Send Mac screen to tablet in the chooser works either way, since you start it yourself.
- When no note is open on the tablet it shows "No note open on the tablet".
- When the capture or the upload fails, an alert says so and the console shows why. When the tablet asked for the picture, it also gets {"t":"background","note":<id>,"error":"The Mac could not send its screen"}.
- Hammerspoon needs the Screen Recording permission in System Settings, or the capture shows only the desktop.

## Overlay options

The overlay table of run. All optional.

- url: hub WebSocket address. Default ws://127.0.0.1:8787/ws.
- screen: hs.screen, index, or name. Default is the main screen.
- alpha: opacity of the whole overlay from 0 to 1. Default 1.
- mapping: "fit" (default) or "canvas".
  - fit: the area the tablet shows right now is scaled to fill the frame (see The frame). That area starts at the scene point (-scrollX, -scrollY) and is 1264 / zoom by 1680 / zoom scene units. When you pan or zoom on the tablet, the overlay follows.
  - canvas: 1 scene unit is 1 screen point. The top left of the tablet view sits at the top left of the screen. Panning on the tablet moves the drawing. Zooming on the tablet does not change the size on the Mac.
- strokeScale: multiplies line widths and text size. Default 1. Excalidraw widths are 1, 2 or 4 scene units, which look thin on a big screen, so the overlay always draws them twice as wide and then applies strokeScale.
- colorOverride: draw everything in one color. A hex string like "#e03131" or an hs.drawing color table. Default off.
- background: a color for a layer behind the drawing, for example { white = 1, alpha = 0.3 } to fade the screen. Default none, fully transparent.
- level: window level name or number. Default "screenSaver".
- onStatus: function called with "connecting", "connected" or "disconnected".

## Test it

The parts that need no Hammerspoon (where a tablet click or scroll may land, and starting and restarting the hub, with a fake hs) have tests that run with luajit:

```sh
mise run hammerspoon:unit
```

To try the Spoon itself:

1. Start the hub (see server/README.md) and, if you have no tablet, the fake device. The hub writes the local token on its first start, and the overlay needs it to connect.
2. From the project folder run:

```sh
mise run hammerspoon:test
```

   The test loads the Spoon from this folder, not from ~/.hammerspoon/Spoons. It starts only the overlay, without the hub or the hotkey.

3. The console prints the connection state and then the status every 2 seconds, five times. Strokes appear on the main screen. A small dot in the bottom right corner is green when connected and gray when not.
4. Stop it in the Hammerspoon console with:

```lua
kobodrawTest.stop()
```

To point the test at another hub address, set this in the console before step 2:

```lua
KOBODRAW_TEST_OPTS = { url = "ws://127.0.0.1:8787/ws" }
```

The test task uses the hs command line tool, so your config must load hs.ipc. It passes -t, since a plain hs -c can hang.

## How it draws

Hammerspoon redraws every element of a canvas whenever one element changes. Measured on this Mac, a redraw costs about 1 ms plus about 0.2 ms for every element and 0.01 ms for every point on that canvas. So the ink is split over three canvas windows by age:

- live: strokes still being drawn, one line each. On every redraw the points of that line are replaced. Once the line holds 100 points it moves to the recent canvas and the live line starts again at its last point, so a long stroke never makes a redraw slower.
- recent: elements finished since the last settle. It is redrawn when a stroke ends or a part of a long stroke moves there.
- ink: everything else. It is only redrawn when elements settle, change or are removed, never while the pen moves.
- Recent elements settle into the ink canvas in one batch once no stroke has started for 1 second, or when they get heavy. The weight of an element is its point count plus 25. The limit is 700, or 14 times the square root of the weight on the ink canvas when that is more, so a large note settles less often.
- Incoming messages are collected and drawn every 30 ms, so a burst of messages costs one redraw.
- Every line has a fixed frame in points. Without one Hammerspoon parses its default frame, written as percentages, on every redraw of every line, which made a redraw about six times slower.
- Messages are decoded by a small JSON reader in plain Lua (KoboDraw.spoon/json.lua). hs.json.decode slows down sharply with the number of lists in a message: a 514 KB note with 192 strokes and 15000 points took 34 seconds, the Lua reader takes 76 ms. Its time grows in step with the message size, about 150 ms per MB. It refuses values nested deeper than 64 levels.
- A full note for the note already shown only redraws the elements that look different. Elements are compared by type, position, size, color, width, text, point count and last point.
- Coordinates stay in Excalidraw scene units. A transformation on the canvas maps them to the screen, so a pan or zoom on the tablet is one cheap update and line widths scale with it.
- The hover cursor is one image in a window that covers the screen and never moves. Each hover position shifts the image with the canvas transformation. Moving a small window instead cost about half as much again, because every window move goes through the window server.
- Strokes, lines and arrows are segments with round caps and joins. Rectangles, diamonds and ellipses are outlines. Text is drawn at its top left corner.
- Pen pressure is ignored. A stroke has one width.
- If the connection drops, it tries again every 2 seconds, and reads the local token again each time.

## Limitations and findings

### Click-through

- Clicks pass through the overlay to the app below. Hammerspoon creates canvas windows that ignore the mouse unless a mouse callback is set, and none of the overlay windows has one. While the overlay is shown, an event tap watches mouse presses: a press inside the close button (22 by 22 points) or one of the two handle windows (26 by 26 points each) is swallowed together with the moves and the release that follow, and every other press passes through untouched. The close button hides the overlay on release; a handle moves or resizes the frame. While the overlay is hidden the event tap is off. Verified on this Mac by posting mouse events: a press on the move handle moved the frame, a press and release on the close button hid the overlay, a press elsewhere did nothing.
- clickActivating(false) is set too, so Hammerspoon never comes to the front, but it only matters when a callback exists.
- Scrolling and hovering should pass through too, since the window ignores all mouse events. Only clicks were tested.

### Window level and full screen apps

- The default level is screenSaver (1000). It sits above normal windows, the menu bar, the Dock and overlay level (102) windows.
- The windows use canJoinAllSpaces and stationary. They show on every Space and stay put during Mission Control.
- Over full screen apps: canJoinAllSpaces with a high level is the usual way to show above full screen apps, and this was not tested here because it would switch your Spaces. If it does not show over a full screen app on your Mac, try level = "cursor" or check the Hammerspoon console for errors.
- Screen recording and screen sharing capture the overlay like any window.

### Multiple screens

- The overlay covers one screen. Use Overlay to next screen in the chooser to move it.
- If screens are plugged in or removed, the overlay stays on the same screen when it still exists, and moves to the main screen otherwise.
- With only one screen, Overlay to next screen does nothing.

### Performance

Measured on this Mac with fakedevice at 200 points per second, with the overlay shown, as the Hammerspoon CPU share in top:

- Nothing happening: under 0.1%.
- Writing short strokes with hover between them (-load): about 9.5%.
- Hover positions only, 30 per second: about 5.7%.
- Replaying a 192 stroke note with 15000 points: about 7.5%.
- Long strokes of 1500 points each: about 9%.

Where the time goes while writing with hover: about 2% is receiving 50 messages per second over the WebSocket, about 3% is the hover cursor, and the rest is redrawing the live and recent canvases. Each redraw has a fixed cost of about 1 ms inside Hammerspoon, so 20 redraws per second cost 2% before any ink is drawn.

- Deleting or erasing rebuilds the whole ink canvas, which is fine for normal notes but gets slower with thousands of strokes.
- A settle redraws the whole ink canvas once. With 15000 points that takes about 0.15 seconds, during which Hammerspoon does nothing else.
- A pan or zoom changes one transformation, but Hammerspoon still redraws every element, so very large notes may lag while panning.

### Other

- Text uses the system font at fontSize, not Excalidraw's hand drawn font, so it is a bit narrower. The text box is made larger than the element's width and height so text is not cut off.
- Rectangles, diamonds and ellipses are drawn as clean outlines, not rough hand drawn ones. Fill, stroke style and angle are ignored.
- Clear overlay only affects the Mac overlay. It does not change the note.
- Events for a note other than the one shown are ignored.
