# kobo-draw

Handwriting and Excalidraw style shapes on a Kobo Libra Colour with the Kobo Stylus 2, streamed live over Wi-Fi to your Mac. Notes are real Excalidraw files. The Mac shows them live in Excalidraw in the browser and, if you want, as a transparent overlay on top of your screen through Hammerspoon 2. To draw on a chosen part of the Mac screen there is a movable frame, a hover cursor that follows the pen before it touches, and a Mac screen snapshot placed in the note on the tablet under the ink. Notes can hold pictures (Excalidraw image elements); their bytes sync over the same paired, encrypted connection and they show on the tablet, on the live page and in exports, Obsidian included. Named Excalidraw frames show as non-interactive place markers on the tablet; name a place around a selection or add one from the Places list, then jump back to it without changing zoom. A note or a selection can also be shared by email straight from the tablet, as a PNG picture and an Excalidraw file, without the Mac (see Share by email in app/README.md).

## Parts

- app/: the KOReader plugin that runs on the Kobo (app/kobodraw.koplugin). Pen draws, fingers pan and zoom, toolbar on top, notes list, autosave, sync, share by email. See app/README.md.
- server/: the Go hub and command line tools for the Mac. The command reference is below; server/cmd/fakedevice is a fake tablet for testing without the Kobo. See server/README.md for the API and design.
- hammerspoon/: the KoboDraw Spoon for Hammerspoon 2, in TypeScript (hammerspoon/KoboDraw.spoon2). The screen overlay, the frame, the hover cursor, the Mac screen capture and a panel with a switch or button for every action, on one hotkey and, if you want it, a menu bar icon. It also starts the hub. See hammerspoon/README.md.

## Hub commands

Use `kobodraw-hub help` for the short command list, `kobodraw-hub help quickstart` to get started, or `kobodraw-hub help all` for this full reference:

<!-- hub-help:begin -->
```text
Usage:
  kobodraw-hub [flags]
  kobodraw-hub run [flags]
  kobodraw-hub config [<option> [value] | -unset <option>]
  kobodraw-hub info -json [flags]
  kobodraw-hub status [flags]
  kobodraw-hub pair [flags]
  kobodraw-hub tablets [flags]
  kobodraw-hub forget [flags] <name-or-id>
  kobodraw-hub clean [flags]
  kobodraw-hub token [-new] [flags]
  kobodraw-hub reports [-last | -open] [flags]
  kobodraw-hub help [command | all | quickstart]

Run a command with -h to show its help.

Commands

Usage: kobodraw-hub run [flags]

Start the hub and keep it running until you press Ctrl-C. The hub receives notes from paired tablets, saves them and serves the live page. Running kobodraw-hub with flags and no command does the same thing.

Flags: -data sets the data folder, -open opens the live page in your browser, and every option listed by config can be set for this run.

Usage: kobodraw-hub config [<option> [value] | -unset <option>]

List every hub option with its current value and whether it came from a saved setting or the default. Give one option to print its value, give an option and value to save it, or use -unset to remove a saved value and return to the default. Restart a running hub after saving a setting.

Flags: -data selects the folder that holds config.json; -unset removes a saved option.

Usage: kobodraw-hub info -json [flags]

Print the resolved hub settings as JSON, whether or not a hub is running. Use this when a script or Hammerspoon needs the addresses, data folder or other settings the hub will use.

Flags: -json is required, -data selects the data folder, and every hub option can be supplied as a flag to override its saved value.

Usage: kobodraw-hub status [flags]

Ask a running hub for its ready text: the live page, the address to type into the tablet and the export folder. Exits with an error when the hub is not running.

Flags: -data selects the local token folder, and every hub option can be supplied to locate the running hub.

Usage: kobodraw-hub pair [flags]

Open pairing for three minutes and wait for a tablet. Tap Pair with Mac on the tablet, then type the code it shows here. Press Enter on an empty line to decline the request.

Flags: -data selects the local token folder, and every hub option can be supplied to locate the running hub.

Usage: kobodraw-hub tablets [flags]

List tablets paired with this hub, including their ids and connection state when the hub is running. The saved list is shown when the hub is stopped.

Flags: -data selects the paired tablet list, and every hub option can be supplied to locate a running hub.

Usage: kobodraw-hub forget [flags] <name-or-id>

Remove a paired tablet by its name or id. Use tablets first to see the ids. When the hub is running, its connection to the tablet closes; when it is stopped, the saved list is updated.

Flags: -data selects the paired tablet list, and every hub option can be supplied to locate a running hub.

Usage: kobodraw-hub clean [flags]

Delete the picture files in the export folder's kobodraw-files that nothing in the vault links any more, such as those of a drawing you deleted. Only pictures the hub wrote go. A running hub does it; every hub also does it when it starts.

Flags: -data selects the local token folder, and every hub option can be supplied to locate the running hub.

Usage: kobodraw-hub token [-new] [flags]

Print the local key used by the hub, Hammerspoon and the live page. Use -new to replace it; connected live pages and overlays will disconnect and read the new key when they reconnect.

Flags: -data selects the token folder; -new creates a replacement key.

Usage: kobodraw-hub reports [-last | -open] [flags]

List the newest reports received from tablets. Use -last to print the newest report, or -open to show the reports folder in Finder. Reads the folder directly, whether or not the hub is running.

Flags: -last prints the newest report text; -open opens the reports folder in Finder; -data and hub options select the resolved reports folder.

Usage: kobodraw-hub help [command | all | quickstart]

Show help for one command, all commands and options, or the quick setup steps. Use help all for the complete command reference.

Arguments: a command name, all, or quickstart. With no argument, show the command list.

Options

name             default                  help
http             localhost:8787           address of the page, API and WebSocket; this Mac only (localhost, 127.0.0.1 or ::1)
tcp              :8788                    address tablets connect to over TLS
export                                    folder for exported files; empty turns export off
clips                                     folder for clips sent from the tablet (an SVG and an .excalidraw.md file each, .excalidraw with -obsidian=false); default Clips in the export folder, or ~/Downloads/Kobo clips without -export
reports          <data>/reports           folder for reports received from the tablet; default <data>/reports
obsidian         true                     write notes and clips as name.excalidraw.md for the Obsidian Excalidraw plugin (the default; at start the hub replaces its own .excalidraw exports); -obsidian=false writes plain .excalidraw files
no-daily-link    false                    with -obsidian, do not link a new note's file to the daily note of its creation day
book-pages       noted                    pages a book canvas shows: noted (the pages with ink on them or highlights) or all (every page of the book; slow in Obsidian for a long book)
no-handwriting   false                    with -obsidian, do not read handwriting, which makes it searchable in Obsidian (property kobodraw-words), and take the words out of the files again
no-discovery     false                    do not answer the tablet's search for hubs on the network (UDP on the -tcp port number); the tablet then needs the address typed
```
<!-- hub-help:end -->

In an Obsidian vault each note becomes a drawing note with properties on top (created, updated, source, kobodraw-id, kobodraw-words, and book, author and link for a note written in a book), your own text in the middle, starting with links to the day's daily note and the book, and the drawing data below. The hub only replaces its own properties and the drawing: text and properties you add in Obsidian are kept, and it never writes over a file that is not the note's. Edits to the drawing itself in Obsidian, or in the live page on the Mac, go to the tablet too, pictures included. A book gets one file of its own, its canvas: the book's note on top and the pages you wrote on below. Edits made in it on the Mac go to the tablet too, each to the note it belongs to. Clips sent from the tablet are .excalidraw.md files too, and at start the hub replaces the plain .excalidraw note exports it wrote before. Clips saved earlier stay as they are. See Obsidian in server/README.md.

## Install

### From a release, no build tools

On the Mac, with the Kobo connected over USB if you want the plugin copied too:

```bash
curl -fsSL https://github.com/glyphack-morph/kobo-draw/releases/latest/download/install.sh | bash
```

It downloads the latest release and puts the hub at ~/.local/bin/kobodraw-hub, the Spoon in ~/.config/Hammerspoon2/Spoons (when Hammerspoon 2 has been set up) and the plugin on the Kobo (when it is connected). Run it again to update. Set KOBODRAW_BIN_DIR to put the hub somewhere else. To install another version of the hub, the Spoon and the plugin, a release or a test version, take the installer from that version's own release and name its tag, so the installer and the files it downloads belong together:

```bash
curl -fsSL https://github.com/glyphack-morph/kobo-draw/releases/download/v0.13.1/install.sh | KOBODRAW_VERSION=v0.13.1 bash
```

The plugin needs USB only once. After that it updates from the tablet over Wi-Fi: Draw menu, Update checks GitHub for the newest release, shows the installed and the newest version, and on your tap downloads it, checks it, replaces the plugin and asks to restart KOReader. Other versions there lists every version to install any of them, test versions of feature branches too. See "Update from the tablet" in app/README.md. The hub and the Spoon still update on the Mac, with the installer above.

To do it by hand, take the files from the [latest release](https://github.com/glyphack-morph/kobo-draw/releases/latest):

- kobodraw.koplugin.zip: unzip it into .adds/koreader/plugins on the Kobo and restart KOReader. Its version.lua holds the release's tag, which Draw > Update compares with the latest release.
- kobodraw.koplugin.zip.sha256: the SHA-256 of that zip (shasum -a 256 -c kobodraw.koplugin.zip.sha256 checks it). Draw > Update checks the download against it.
- kobodraw-hub-macos-arm64.zip: the hub for Apple Silicon Macs. `kobodraw-hub-macos-amd64.zip` is for Intel Macs. Neither is notarized, so a copy downloaded with a browser needs `xattr -d com.apple.quarantine kobodraw-hub` once. The installer above chooses the right one and does not have this problem.
- kobodraw-reader-macos.zip: the program that reads handwriting for the search in Obsidian (macOS 15 or later). Put it beside kobodraw-hub; without it no handwriting is read.
- KoboDraw.spoon2.zip: unzip it and double-click KoboDraw.spoon2 to install it in Hammerspoon 2. Up to 0.20.0 the Spoon was KoboDraw.spoon.zip, for Hammerspoon 1.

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

1. Installs the hub from this folder with go install and puts it at ~/.local/bin/kobodraw-hub, with the handwriting reader beside it when swiftc is there (xcode-select --install).
2. Compiles the Spoon and copies it to ~/.config/Hammerspoon2/Spoons/KoboDraw. It skips this when there is no ~/.config/Hammerspoon2 folder.
3. Copies the plugin to /Volumes/KOBOeReader/.adds/koreader/plugins. It skips this when no Kobo is connected over USB.

Each step also runs on its own: mise run server:install, mise run hammerspoon:install and mise run app:install.

To put the hub binary somewhere else, set KOBODRAW_BIN_DIR. Then pass it to the Spoon with hub: { bin: ... }.

## Hammerspoon

mise run install copies the Spoon into ~/.config/Hammerspoon2/Spoons. Run it again after you change the Spoon. To get the screen overlay and the panel, add these lines to ~/.config/Hammerspoon2/init.js and reload the config:

<!-- hub-snippet:begin -->
```js
hs.spoons.load("KoboDraw").run({
	hotkey: [["cmd", "ctrl", "alt"], "p"],
	hub: { export: `${hs.fs.homeDirectory()}/Kobo notes` },
});
```
<!-- hub-snippet:end -->

run starts the hub, starts the overlay hidden and binds the hotkey, which opens the panel, a small window with a switch or button for every action. Add menubar: true to also get a menu bar icon that opens it. hammerspoon/README.md has the details.

## All tasks

Run mise tasks to see the list. The main ones:

- mise run install: the hub, the Spoon and the plugin.
- mise run test: hub tests, plugin tests and the Spoon's tests, which need no Hammerspoon (mise run hammerspoon:unit).
- mise run gate: unit, smoke, hub and Spoon tests plus the real KOReader harness on each build folder. Smoke uses KOReader's C blitter and real runs skip idle waits; for example `mise run gate vendor/koreader-emu/<version>/lib/koreader`. Use `mise run gate --release <build> ...` before a release to also run smoke with Lua blitting and the real harness with full waits, then compare both modes' notes. Prints one line per suite and PASS or FAIL.
- mise run server:build: build kobodraw-hub and fakedevice into server/bin.
- mise run server:run: run the hub from server/bin with exports in server/export and open the live page. Extra args go to the hub.
- mise run server:fake: run the fake tablet against the local hub. Extra args go to fakedevice, for example mise run server:fake -loop.
- mise run app:package: zip the plugin without its tests into app/dist.
- mise run app:log: copy KOReader's crash.log from the Kobo.
- mise run hammerspoon:build: compile the Spoon into hammerspoon/build/KoboDraw.spoon2.

The plugin tests need luajit (brew install luajit). Building and testing the Spoon needs node, and downloads the TypeScript compiler and the Hammerspoon 2 API types the first time. mise installs the Go version the hub needs.

## Try the Mac side without the Kobo

1. Run the hub with the live page opening in your browser:

```bash
mise run server:run
```

2. Pair once with `kobodraw-hub pair` and `mise run server:fake -pair` in another terminal; use `kobodraw-hub help pair` for the steps. Then run the fake tablet so you can see strokes arrive:

```bash
mise run server:fake
```

Both use the default ports 8787 and 8788, so stop a hub that Hammerspoon started first, or pick other ports with -http and -tcp.

3. See which hubs answer the tablet's search of the network:

```bash
server/bin/fakedevice -find 255.255.255.255:8788
```

## Delete drawings on the Mac

Delete a drawing in the export folder, in Obsidian or Finder, or move it out of that folder, and the tablet moves the note to its Recently deleted, where you can restore it for 30 days. Deleting a book's drawing does so for all ink in that book; KOReader highlights stay in the book, and highlighting more does not bring the drawing back. A note with ink the Mac has not seen yet is kept. See server/README.md for the details.

## On the Kobo

1. Copy the plugin with mise run app:install and restart KOReader.
2. Pair once: on the Mac, pick Pair a tablet in the KoboDraw panel (or run kobodraw-hub pair in a terminal). Pairing then stays open for 3 minutes. Tap Pair with Mac on the tablet. With no hub address set, the tablet asks the Wi-Fi network for a Mac with pairing open and uses it (with several, you pick one by name). It shows a code; type it into the prompt on the Mac. The hub refuses pairing requests while pairing is not open. If the tablet finds no Mac (some routers keep broadcasts from reaching a Mac on a cable), set the hub address in the plugin settings to the address the hub prints at start, port 8788, and tap Pair with Mac again.
3. The address may change later: when the saved address stops answering, the tablet asks the network where its Mac is now, recognises it by its certificate and switches once a secure connection there works. Hub address, Find the Mac on this network does the same by hand.
4. Open Draw at the top of the tools tab. app/README.md explains the toolbar, the settings and what to check if something feels off.
5. While reading a book, Draw offers Draw on this page, New note, Open last note, Notes in this book, Notes and Sync notes now, followed by Pen writes on the page, Settings, Help and Update. Draw on this page opens the book's one note (named after its title) at the page you are reading; Notes in this book lists what is in it: the free sheet above page 1, the drawings and the pages with notes, and Picture of this page, which makes a drawing from a part of the page; Pen writes on the page turns writing straight on the page on or off. Select text, or tap a highlight, and tap Draw note to draw on it; tap the highlight later to open the drawing again. Write ( and ) around words with the pen, on the page or in the note beside it, to highlight them. app/README.md, "Notes for books", has the details.
6. In a book, the pen writes straight on the page (a test version, on by default): the ink goes into that page's note, a finger still turns pages, and the pen does not select text or follow links while it is on. app/README.md, "Pen writes on the page (test version)", has the details.
7. Draw > Draw on this page (or, with Pen writes on the page off, a sideways pen swipe over the page) opens a note beside the page shown, with the page under the ink at the size the book showed it; all pages lie in one column on one canvas, or, with the setting, one page at a time. app/README.md, "Notes beside a page", has the details.

## License

AGPL-3.0, the same license as KOReader. See LICENSE.
