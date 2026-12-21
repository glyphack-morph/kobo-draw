# kobo-draw

Handwriting and Excalidraw style shapes on a Kobo Libra Colour with the Kobo Stylus 2, streamed live over Wi-Fi to your Mac. Notes are real Excalidraw files. The Mac shows them live in Excalidraw in the browser and, if you want, as a transparent overlay on top of your screen through Hammerspoon. To draw on a chosen part of the Mac screen there is a movable frame, a hover cursor that follows the pen before it touches, and a Mac screen snapshot placed in the note on the tablet under the ink. Notes can hold pictures (Excalidraw image elements); their bytes sync over the same paired, encrypted connection and they show on the tablet, on the live page and in exports, Obsidian included. A note or a selection can also be shared by email straight from the tablet, as a PNG picture and an Excalidraw file, without the Mac (see Share by email in app/README.md).

## Parts

- app/: the KOReader plugin that runs on the Kobo (app/kobodraw.koplugin). Pen draws, fingers pan and zoom, toolbar on top, notes list, autosave, sync, share by email. See app/README.md.
- server/: the Go hub that runs on the Mac. It receives the stream, stores notes, writes Obsidian .excalidraw.md files (or plain .excalidraw with -obsidian=false) into a folder you pick, and serves the live page. The binary is kobodraw-hub. server/cmd/fakedevice is a fake tablet for testing without the Kobo. See server/README.md.
- hammerspoon/: the KoboDraw Spoon (hammerspoon/KoboDraw.spoon). The screen overlay, the frame, the hover cursor, the Mac screen capture and a chooser on one hotkey with every action. It also starts the hub. See hammerspoon/README.md.

In an Obsidian vault each note becomes a drawing note with properties on top (created, updated, source, kobodraw-id, and book and author for a note written in a book), your own text in the middle, starting with links to the day's daily note and the book, and the drawing data below. The hub only replaces its own properties and the drawing: text and properties you add in Obsidian are kept, and it never writes over a file that is not the note's. Edits to the drawing itself in Obsidian, or in the live page on the Mac, go to the tablet too, pictures included. A book gets one file of its own, its canvas: the book's note on top and the pages you wrote on below. Edits made in it on the Mac go to the tablet too, each to the note it belongs to. Clips sent from the tablet are .excalidraw.md files too, and at start the hub replaces the plain .excalidraw note exports it wrote before. Clips saved earlier stay as they are. See Obsidian in server/README.md.

## Install

### From a release, no build tools

On the Mac, with the Kobo connected over USB if you want the plugin copied too:

```bash
curl -fsSL https://github.com/glyphack-morph/kobo-draw/releases/latest/download/install.sh | bash
```

It downloads the latest release and puts the hub at ~/.local/bin/kobodraw-hub, the Spoon in ~/.hammerspoon/Spoons (when Hammerspoon is installed) and the plugin on the Kobo (when it is connected). Run it again to update. Set KOBODRAW_BIN_DIR to put the hub somewhere else. To install another version of the hub, the Spoon and the plugin, a release or a test version, take the installer from that version's own release and name its tag, so the installer and the files it downloads belong together:

```bash
curl -fsSL https://github.com/glyphack-morph/kobo-draw/releases/download/v0.13.1/install.sh | KOBODRAW_VERSION=v0.13.1 bash
```

The plugin needs USB only once. After that it updates from the tablet over Wi-Fi: Draw menu, Update checks GitHub for the newest release, shows the installed and the newest version, and on your tap downloads it, checks it, replaces the plugin and asks to restart KOReader. Other versions there lists every version to install any of them, test versions of feature branches too. See "Update from the tablet" in app/README.md. The hub and the Spoon still update on the Mac, with the installer above.

To do it by hand, take the files from the [latest release](https://github.com/glyphack-morph/kobo-draw/releases/latest):

- kobodraw.koplugin.zip: unzip it into .adds/koreader/plugins on the Kobo and restart KOReader. Its version.lua holds the release's tag, which Draw > Update compares with the latest release.
- kobodraw.koplugin.zip.sha256: the SHA-256 of that zip (shasum -a 256 -c kobodraw.koplugin.zip.sha256 checks it). Draw > Update checks the download against it.
- kobodraw-hub-macos-arm64.zip: the hub for Apple Silicon Macs. `kobodraw-hub-macos-amd64.zip` is for Intel Macs. Neither is notarized, so a copy downloaded with a browser needs `xattr -d com.apple.quarantine kobodraw-hub` once. The installer above chooses the right one and does not have this problem.
- KoboDraw.spoon.zip: unzip it and double-click KoboDraw.spoon to install it in Hammerspoon.

Then continue with "Hammerspoon" and "On the Kobo" below.

### From source

All commands are mise tasks. The first time, trust the config:

```bash
mise trust
```

Then install the hub, the Spoon and the plugin:

```bash
mise run install
```

This does three things in order:

1. Installs the hub from this folder with go install and puts it at ~/.local/bin/kobodraw-hub.
2. Copies the Spoon to ~/.hammerspoon/Spoons/KoboDraw.spoon. It skips this when there is no ~/.hammerspoon folder.
3. Copies the plugin to /Volumes/KOBOeReader/.adds/koreader/plugins. It skips this when no Kobo is connected over USB.

Each step also runs on its own: mise run server:install, mise run hammerspoon:install and mise run app:install.

To put the hub binary somewhere else, set KOBODRAW_BIN_DIR. Then pass it to the Spoon with hub = { bin = ... }.

## Hammerspoon

mise run install copies the Spoon into ~/.hammerspoon/Spoons. Run it again after you change the Spoon. To get the screen overlay and the chooser, add these lines to ~/.hammerspoon/init.lua and reload the config:

```lua
hs.loadSpoon("KoboDraw")
spoon.KoboDraw:run({
    hotkey = { { "cmd", "ctrl", "alt" }, "p" },
    hub = { export = os.getenv("HOME") .. "/Kobo notes" },
})
```

run starts the hub, starts the overlay hidden and binds the hotkey. The hotkey opens the chooser with every action. hammerspoon/README.md has the details.

## All tasks

Run mise tasks to see the list. The main ones:

- mise run install: the hub, the Spoon and the plugin.
- mise run test: hub tests, plugin tests and the Spoon's tests that run without Hammerspoon (mise run hammerspoon:unit).
- mise run gate: unit, smoke, hub and Spoon tests plus the real KOReader harness on each build folder. Smoke uses KOReader's C blitter and real runs skip idle waits; for example `mise run gate vendor/koreader-emu/<version>/lib/koreader`. Use `mise run gate --release <build> ...` before a release to also run smoke with Lua blitting and the real harness with full waits, then compare both modes' notes. Prints one line per suite and PASS or FAIL.
- mise run server:build: build kobodraw-hub and fakedevice into server/bin.
- mise run server:run: run the hub from server/bin with exports in server/export and open the live page. Extra args go to the hub.
- mise run server:fake: run the fake tablet against the local hub. Extra args go to fakedevice, for example mise run server:fake -loop.
- mise run app:package: zip the plugin without its tests into app/dist.
- mise run app:log: copy KOReader's crash.log from the Kobo.
- mise run hammerspoon:test: load the overlay from this folder into the running Hammerspoon and print its status.

The plugin tests and the Spoon tests need luajit (brew install luajit). mise installs the Go version the hub needs.

## Try the Mac side without the Kobo

1. Run the hub with the live page opening in your browser:

```bash
mise run server:run
```

2. In a second terminal, open pairing on the hub. It stays open for 3 minutes and waits for a tablet:

```bash
server/bin/kobodraw-hub pair
```

3. In a third terminal, pair the fake tablet once. It prints a code; type that code in the second terminal:

```bash
mise run server:fake -pair
```

4. Run the fake tablet so you can see strokes arrive:

```bash
mise run server:fake
```

Both use the default ports 8787 and 8788, so stop a hub that Hammerspoon started first, or pick other ports with -http and -tcp.

5. See which hubs answer the tablet's search of the network:

```bash
server/bin/fakedevice -find 255.255.255.255:8788
```

## On the Kobo

1. Copy the plugin with mise run app:install and restart KOReader.
2. Pair once: on the Mac, pick Pair a tablet in the chooser (or run kobodraw-hub pair in a terminal). Pairing then stays open for 3 minutes. Tap Pair with Mac on the tablet. With no hub address set, the tablet asks the Wi-Fi network for a Mac with pairing open and uses it (with several, you pick one by name). It shows a code; type it into the prompt on the Mac. The hub refuses pairing requests while pairing is not open. If the tablet finds no Mac (some routers keep broadcasts from reaching a Mac on a cable), set the hub address in the plugin settings to the address the hub prints at start, port 8788, and tap Pair with Mac again.
3. The address may change later: when the saved address stops answering, the tablet asks the network where its Mac is now, recognises it by its certificate and switches once a secure connection there works. Hub address, Find the Mac on this network does the same by hand.
4. Open Draw at the top of the tools tab. app/README.md explains the toolbar, the settings and what to check if something feels off.
5. While reading a book, Draw offers three entries. Draw on this page opens the book's one note (named after its title) at the page you are reading; Notes in this book lists what is in it: the free sheet above page 1, the drawings and the pages with notes, and Picture of this page, which makes a drawing from a part of the page; Pen writes on the page turns writing straight on the page on or off. Select text and tap Draw note to draw on a highlight; tap the highlight later to open the drawing again. app/README.md, "Notes for books", has the details.
6. In a book, the pen writes straight on the page (a test version, on by default): the ink goes into that page's note, a finger still turns pages, and the pen does not select text or follow links while it is on. app/README.md, "Pen writes on the page (test version)", has the details.
7. Draw > Draw on this page (or, with Pen writes on the page off, a sideways pen swipe over the page) opens a note beside the page shown, with the page under the ink at the size the book showed it; all pages lie in one column on one canvas, or, with the setting, one page at a time. app/README.md, "Notes beside a page", has the details.

## License

AGPL-3.0, the same license as KOReader. See LICENSE.
