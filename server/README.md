# kobo-draw hub

The hub is the Mac side of kobo-draw. It is one small program that:

- receives notes and live pen strokes from the tablet
- keeps every note on disk
- writes each note as an Excalidraw file into a folder you choose
- serves a web page that shows the tablet's note in Excalidraw while you draw

A note is a normal Excalidraw file. The same bytes open on excalidraw.com and in the Obsidian Excalidraw plugin.

## What you need

- macOS
- Go 1.26 or newer
- The tablet and the Mac on the same Wi-Fi network

## Build

From the project folder:

```sh
mise run server:build
```

This puts two programs in server/bin/:

- server/bin/kobodraw-hub is the server
- server/bin/fakedevice pretends to be the tablet, for testing without one

Run the tests with:

```sh
mise run server:test
```

## Install

```sh
mise run server:install
```

This runs go install on this folder and puts kobodraw-hub into ~/.local/bin, or into KOBODRAW_BIN_DIR when you set it. The Hammerspoon module starts the hub from there. A hub that is already running keeps the old version until you restart it.

## Run it

```sh
mise run server:run
```

This starts the hub from server/bin, writes exported notes into server/export, and opens the live page in your browser.

To run it by hand:

```sh
kobodraw-hub -export "$HOME/Documents/Kobo notes" -open
```

For all flags, defaults and saved settings, run `kobodraw-hub help all` or `kobodraw-hub config`.

One hub at a time runs with a data folder: a second one, also with other ports, refuses to start and says which process holds the folder, since both would write the notes and the export files. The hub holds a lock on <data-dir>/hub.lock (which holds its process id); the system lets go of it when the hub exits or dies. Up to 0.12.5 there was no lock, and a hub from then still takes none. The subcommands take no lock and work beside a running hub.

On start the hub prints where it can be reached and where it exports to, like this:

```
kobo-draw hub is running, ready for connections
  live page: http://localhost:8787/
  address: 192.168.1.20 (port 8788)
  export: /Users/you/Kobo notes
```

The address is the one to type into the tablet when it does not find the Mac by itself. With Wi-Fi and a cable there are two; either works. VPNs and the bridges of virtual machines are left out.

The first time the tablet connects, macOS may ask whether hub may accept incoming connections. Click Allow. The search of the network arrives over UDP, which the macOS firewall may ask about separately.

## Point the tablet at it and pair

- On the Mac, open pairing: pick Pair a tablet in the KoboDraw panel, or run kobodraw-hub pair in a terminal. Pairing stays open for 3 minutes.
- Tap Pair with Mac in Draw > Settings > Mac. With no hub address set, the tablet asks the network for a hub with pairing open and uses it (with several it lets you pick one). If it finds none, set the hub address on the tablet to the address the hub printed (port 8788) and tap Pair with Mac again. The tablet shows a code like 7KQ2 M9XD 4RTA W8PN.
- On the Mac, type that code into the Hammerspoon prompt that pops up, or into the waiting kobodraw-hub pair. Spaces, dashes and case do not matter.
- The tablet says "Paired with" and the Mac's name. From then on it connects by itself.

The address can change freely; the pairing is tied to the hub's certificate, not its address. When the saved address stops answering, the tablet asks the network where its Mac is now and switches by itself (see Finding the hub). If that does not work on your network, give the Mac a fixed address in your router settings.

## Finding the hub

The hub listens for the tablet's search on UDP, IPv4, on the same address and port number as the tablet port: every interface for the default :8788, or only the IP -tcp names. A search reaches a hub bound to one IP only when sent to that IP itself, not by broadcast (the system does not hand broadcasts to a socket bound to one address), so leave -tcp without an IP for the tablet to find the Mac by itself. With an IPv6 -tcp address there is no search to answer; the hub logs that. -no-discovery turns this off. When the port cannot be bound (another program holds it) the hub logs that and runs without it; tablets then need the address typed.

macOS may ask whether the app that starts the hub (Hammerspoon, or the terminal) may find devices on the local network (System Settings, Privacy & Security, Local Network). Without that permission the answers may not go out; the hub then logs "discovery: answer to ADDRESS not sent" once per 10 seconds. This is not tried on a Mac yet.

The tablet broadcasts a small request and each hub answers it; Discovery under Protocol decisions has the datagrams and limits.

Security: answers are not authenticated. Anyone on the network can send one, with any fingerprint and name, so an answer only suggests an address. The tablet takes the address from the source of the datagram, never from its contents (the port in the answer is ignored; the tablet connects to the port it searched on), tries it only for a Mac it is paired with, and the TLS connection there must show that Mac's pinned certificate before anything is sent; only then does the tablet save the new address. A false answer never gets a stroke sent or an address saved. A device on the same network that keeps answering falsely can keep the tablet from finding the Mac this way, though; the typed address still works. In the pairing list, "(paired)" after a Mac's name only means the answer carried the fingerprint of a paired Mac; it proves nothing until the connection is made. Pairing with a Mac picked from the list still needs the code typed on that Mac, and three failed pairings close pairing on the Mac for 10 minutes. The answer tells anyone who asks the certificate fingerprint (public anyway, the certificate shows it to every TLS client), the Mac's name and whether pairing is open; pairing itself still needs the code typed on the Mac.

## Pairing, tablets and the local key

The tablet connection is TLS. On first start the hub makes a certificate and keeps it in the data folder. Pairing makes the tablet pin that certificate and gives it its own token. The hub keeps only a hash of each token.

Run `kobodraw-hub help pair`, `kobodraw-hub help tablets`, `kobodraw-hub help forget` or `kobodraw-hub help token` for those commands and their flags.

Rules that keep pairing from being abused:

- Pairing must be opened on the Mac first, with kobodraw-hub pair or Pair a tablet in the KoboDraw panel. It then stays open for 3 minutes. A pairing, a decline or a request that times out closes it again. A request while it is not open is refused at once with the reason not_armed: no prompt on the Mac, no failed try, nothing else about the hub's state.
- One request at a time, at most one prompt a minute.
- After 3 requests in a row that are declined, time out, have the wrong code or whose tablet went away after the Mac was asked, pairing closes for 10 minutes. Opening pairing then fails and says how long it stays closed. Restarting the hub opens it again.
- After 5 failed connections from one address within a minute, the hub ignores that address for a minute. Every failure is logged, and the start of such a minute. A pair request refused before it opens (not_armed, busy, wait, closed) is logged at most once a minute and does not count, so tapping Pair again on the tablet never gets it ignored; a request that opened and did not pair does count. Up to 0.12.4 those refusals counted, so 5 taps before pairing was opened on the Mac shut the tablet out for a minute, its stroke connection too.
- Deleting hub-cert.pem and hub-key.pem from the data folder makes a new certificate on the next start. Every tablet then has to pair again.

### If the Kobo is lost

The Kobo keeps its token, and the app password of the mail account when Share by email is set up, as plain text in koreader/settings/kobodraw.lua: anyone who plugs it into a computer can read them. The token works only on the network the Mac is on, and gives all notes and their pictures.

1. Forget the tablet: Forget in the KoboDraw panel, or `kobodraw-hub forget NAME`. Its token stops working at once.
2. Revoke the app password at your mail provider. An account that is only for these mails keeps your own mail out of reach.

## The live page

Open it with Live page in the KoboDraw panel, or start the hub with -open. Both open http://localhost:8787/ with the local key in the part after #, which the page saves and removes from the address bar. -open does it through a small file in the data folder, so the key never appears in a process argument. Opening http://localhost:8787/ without a saved key shows a box that asks for it; kobodraw-hub token prints it.

- It shows the note the tablet has open, and strokes appear while you draw.
- Notes opens a list of all notes. Click one to show it instead of the tablet's note.
- Follow tablet goes back to showing whatever the tablet shows.
- Follow view makes the page scroll and zoom along with the tablet.
- Edit (on at first) sends what you change on the page to the tablet: strokes, shapes, text and pictures. A change or deletion counts only for the copy of an element the page holds: when the tablet changed the element since (or was still drawing the stroke), the tablet's copy stays and shows on the page again. A picture you paste or drop goes to the hub first and its element after it, so the tablet never waits for bytes the hub does not have. A picture type the hub does not read, such as SVG, goes as a PNG drawn from it, 1440 pixels on its longest side. What the tablet does not draw, such as a sticky note, is kept with the note. See Edits made on the Mac.
- Edit copy opens the note in a normal, editable Excalidraw. Changes there never go back to the tablet. Use the Excalidraw menu to save them as a file.
- .excalidraw and .svg download the current note.

Excalidraw and React come from the hub itself (web/excalidraw, made by excalidraw/build.sh), so the page works without internet, and the hub tells the browser to run nothing else: other code could read the saved key. Two things stay out for their size: the other languages of Excalidraw's menus, and its hand font for Chinese and Japanese, which the system's own font stands in for.

The page only works on this Mac. Port 8787 is not on the network.

## Pick the export folder

The hub waits until a note has not changed for 1 second, then writes it. The file name is the note name. If two notes have the same name, the second one gets its id added, like "Meeting (20261109-143012-k7x2).excalidraw". A long name is cut to 100 characters, and further where needed so that the whole file name, with the id or number added and the longest extension, fits in the 255 bytes macOS and the cloud drives allow; it is never cut in the middle of a character, and a name that fits stays as it is. Up to 0.12.4 only the 100 characters counted, so a long name in, for one, Chinese or emoji (3 or 4 bytes a character) could not be written at all. When you rename a note, the old file is removed; a rename that only changes upper and lower case keeps it, since macOS sees the same file under both names.

The hub never writes over a file that is not the note's. A .excalidraw file is the note's when its kobodraw.id is the note's id, a .excalidraw.md file when its kobodraw-id property is (see Obsidian). When another file already has the name, the note is written as "Name (note id)" instead, then "Name (note id) 2" up to 9, and the hub logs once which file it left alone. A note keeps writing to the file that is its own, also after a restart.

Pick a folder that your sync tool already syncs:

- iCloud Drive: ~/Library/Mobile Documents/com~apple~CloudDocs/Kobo notes. iCloud Drive must be turned on in System Settings.
- Google Drive for Desktop: ~/Library/CloudStorage/GoogleDrive-you@example.com/My Drive/Kobo notes. The exact folder name has your account in it. Look in ~/Library/CloudStorage to find it.
- OneDrive: ~/Library/CloudStorage/OneDrive-YourOrg/Kobo notes
- An Obsidian vault: any folder inside the vault, for example ~/Notes/Vault/Kobo. The default .excalidraw.md format is made for it, see below.

Put quotes around paths with spaces:

```sh
kobodraw-hub -export "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Kobo notes"
```

Things to know about synced folders:

- When something changes in the export folder, the hub checks the size and time of each note's own export file, and reads the file when they changed (see Edits made on the Mac). While nothing changes the hub rests: macOS tells it of a change (kqueue, inotify on Linux), and it looks by itself only once a minute, for folders that send no such events, like some network disks. Up to 0.26 it looked every second. It also reads a file right before it writes it: to check that the file is the note's, and for Obsidian to keep your parts of it. With -obsidian it also reads, at every start, the .excalidraw files under the names of its notes, to find its own plain exports to replace (see Obsidian). Reading a file the sync tool keeps only in the cloud makes it download first.
- Files are written to a temporary name first and then renamed, so the sync tool never sees half a file.
- A save or export that fails (a full disk, a folder the hub may not write into, a sync tool holding the folder) is tried again some seconds later, then after about twice as long each time it fails again, up to once a minute, until it works. Stopping the hub tries once more, and a file still behind its note at the next start is written then. A file you changed in the meantime is read first, as always, so the write that finally works holds your change too. Up to 0.12.4 a failed export was not tried again until the note changed.
- The failure is logged the first time, again when its cause changes (say from permission denied to a full disk), once an hour while the cause stays the same, and at the last try when the hub stops. The log says when it works again, after how many tries. Up to 0.12.5 a lasting failure was logged on every try, once a minute for as long as it lasted.
- Edits you make to the drawing in a note's export file, in Obsidian or in any Excalidraw that opens a .excalidraw file, go to the note and the tablet; see Edits made on the Mac. An Obsidian file also keeps your text and properties; see Obsidian.
- macOS may block a background program from writing into Documents, Desktop or iCloud Drive. Run the hub once by hand with the same folder and accept the prompt.

## Places (frames)

A place is an Excalidraw frame. The tablet draws it as a thin grey outline with its name above it and lists the places of a note. The hub stores and exports its name with the frame, reads named and unnamed frames from edited files, and routes a frame in a book canvas to the note whose page or sheet band contains it. A tablet-made place is a marker: it does not assign `frameId` to the ink inside it. The hub preserves `frameId` references already present in files edited on the computer.

It uses Excalidraw's normal element fields, with `type: "frame"`, `name: string | null`, `frameId: null`, `locked: false`, and `customData: { "kobodraw": true }`. Empty frames are valid. The hub's SVG output skips frames. Existing Obsidian `excalidraw-anchors` properties stay in place when the hub rewrites a file.

welcome carries "frames":true. A hub from before places refuses a note with a frame in it, so the tablet remembers for each paired Mac whether its last welcome said so, and while the Mac at the hub address has a hub without it, Name this place and Add a place here say to update kobo-draw on the Mac first. With no Mac paired, or none heard yet, places work.

## Edits made on the Mac

A note changes on the Mac in two places, and both reach the tablet: the live page with Edit on, and the note's own export file, edited in Obsidian or in any Excalidraw that opens it (excalidraw.com, for one). Only notes that belong to no book have an export file of their own; the notes of a book show in the book's canvas, which is read back the same way and split into the book's notes (see Book canvases). Both go through the same code in the hub. A changed element gets an updated time later than the hub's copy, so it wins wherever the copies meet. Tablets and the live page get the change as update and delete lines, and a tablet that was away gets it at its next connection or Sync notes now (see How the tablet and the hub stay in step).

A change made on the Mac is saved into the data folder at once, since no tablet may hold it yet; a burst of changes, such as many elements moved together on the live page, costs a save or two, not one each. The edits read from an export file are saved together, once, after the last of them: until then they stand in that file, and a hub that dies reads it again at its next start. The export file follows after the quiet time like any change (see Protocol decisions). Up to 0.12.5 a change on the live page waited for that quiet time, up to 10 seconds while you kept editing, and a hub that died or was killed meanwhile lost it when no tablet was connected.

How the hub reads an export file:

- It watches only each note's own file: the one it last wrote or read for the note, else the one the note's name gives. Clips and other files are never read.
- When macOS tells of a change in the folder, it checks the file's size and time. A file that changed is read once both have stayed the same for one more second, so a file still being saved is not read.
- It compares the file with what it last wrote there or read from it. An element that is new or differs is a change. An element it wrote that the file lacks, or marks deleted, is a deletion. An element the tablet added after that write is not in the file, and stays.
- The Mac only changes what it saw. An app may save a copy of the file it read before the hub's last write: the Obsidian plugin saving at the moment the hub writes, or excalidraw.com, which never reads the file again. So the hub remembers every copy of each element it wrote to the file, with the number of the write it came in with. A copy the file held before is no change: the tablet's newer copy stays. An element the file lacks is deleted only when the file shows that its app had the hub's copy of it: some element of the file is a copy from that write or a later one, or the file marks that copy deleted (the Obsidian plugin does). Otherwise the element stays and the hub writes the file again with it. A deletion missed is safe; ink lost is not.
- An element changed on the tablet since that write wins over the file's copy when its updated time is not older, and is not deleted when the file lacks it. An element the tablet deleted at or after the file's copy was changed stays deleted.
- The hub does not write the file back for changes that came from it. It writes the file only when the note holds something the file does not, such as a change from the tablet.
- The hub never writes over a change it has not read. Right before the new file replaces the note's file, the hub checks that the file is still as it was when the hub last wrote or read it; a file saved by another app in between, even while the hub was writing, is left as it is, read, and written again only if the note still holds more. Up to 0.12.4 a save that landed while the hub wrote (between its read of the file and its rename, for one while it copied a picture into kobodraw-files) was replaced, and with it the edit.
- Nor over a file of the note it never read. A file under one of the note's names that holds the note's id but is not what the hub last wrote or read there (one from before the export folder changed format, or one put back from a backup) becomes the note's own file and is read first, as a file without a record: its new elements and the ones with a later updated time reach the note, and nothing is deleted. After a rename the file of the old name is neither taken over nor removed while the hub has not read it as it is. Up to 0.12.5 such a file was written over, and the edits in its drawing were lost.
- Writing a note's file and reading an edited one never overlap, and each write is made from the very copy of the note the hub then records as written. Up to 0.12.2 a write could take the note just before an edit read from the file was applied, and write over that edit (a test caught it on GitHub). For a plain .excalidraw file without pictures the file could also miss a change that came in during the write while the record said it held it, so a later save from a Mac app would have deleted that change.
- What the hub knows of each file is kept in <data-dir>/exported, one small file per note. So edits made while the hub was off, deletions included, are read at the next start, before the hub writes any export file. A note that took edits from its file is saved before its record says the file was read, so a hub that dies right after reading reads the file again at its next start. Up to 0.12.4 the note was saved a second or more later, and a hub that died (or was killed) in between lost the edit, also from the file at its next write. A file the hub has no record of (from a hub before this one) gives its new elements and the ones with a later updated time than the note's, and deletes nothing.
- In a .excalidraw.md file texts carry 8 character block ids (see Protocol decisions). They are mapped back to the note's ids, also where other elements refer to them.
- A .excalidraw file that an app saved without the kobodraw block still counts as the note's when the hub wrote it or read it as the note's.
- What Excalidraw saves and the hub does not know stays in the note and in the file: element types such as sticky notes and embedded web pages, and fields such as strokeOptions, polygon and created (excalidraw.Element.Extra). The tablet does not draw those types, nor does the live page the ones its own Excalidraw lacks (DRAWN_TYPES in app.js); the words in a sticky note are a text of their own, which it does. A field a new Excalidraw adds to an element on its own is no change of it: the tablets are not told and the file is not written again. Another value for such a field is a change like any other. A copy of an element that lacks such a field, from a tablet or an older app, takes nothing away. Up to 0.26 the next write from the tablet left all of this out, and a tablet's note with such an element in it was refused.
- Elements that cannot be read (no id, or a number that is none) stay in the file and are logged once. The next write from the tablet leaves them out.

Every picture that comes from the Mac, on the live page or in an export file, is made to fit the hub's picture store the same way:

- PNG and JPEG stay as they are.
- GIF (its first frame), WebP and BMP become PNG.
- A picture over 4096 by 4096 pixels in total is scaled down to fit, keeping its proportions. A JPEG stays a JPEG. A PNG still over 16 MB becomes a JPEG when it has no transparency.
- A picture over 64 MB or 8192 by 8192 pixels, and anything else, such as an SVG file, is left out and logged. Its element still comes, as a picture whose bytes are missing.
- The file id stays the one the element uses, also when the bytes were converted.

Where the hub finds a picture of an export file:

- In a .excalidraw file: the data URL in its files map.
- In a .excalidraw.md file: the line of its file id in the Embedded Files section, FILE-ID: [[link]] or [[link|alias]]. The link is found the way Obsidian finds it: a path starting with ./ or ../ from the file's folder; any other path from the vault root, then from the file's folder; a bare name in the export folder's kobodraw-files, then next to the file; then any file of the vault whose path ends with the link, ignoring case, the shortest path first (hidden folders left out). The vault root is the nearest folder at or above the export folder that holds a .obsidian folder, or the export folder when there is none. Only regular files inside the vault are read: never a symbolic link, nor a file reached through a linked folder outside it.
- A URL or a LaTeX formula in Embedded Files is no file: the hub logs it and leaves the picture out.

### Deleting a drawing on the Mac

Delete a drawing's file, or move it out of the export folder, and the note goes from the tablet's notes list to its Recently deleted, where it can be restored for 30 days. For a book's file that goes for all ink in the book; its KOReader highlights stay. It needs a tablet and a hub after 0.22.0. The tablet hears of it at once when it is connected, else at its next connection. Up to 0.22.0 the note stayed, and its file was written again at the next change on the tablet.

- Files deleted while the hub was off count too, at its next start.
- A file renamed or moved into a folder inside the export folder is not deleted. The hub finds it by its id and goes on with it there, under your name, until the note gets another name on the tablet. The note keeps its name.
- Ink is never thrown away for it. The hub keeps the deleted note in its data folder, marked as deleted. A note with ink the deleted file did not show, drawn while the tablet was away for one, comes back on both sides. Only ink does that: a highlight made in a book whose drawing you deleted brings nothing back, and neither does a new name or view. So does one you go on drawing on, one you restore on the tablet, and one whose file you put back under the name it had.
- The file must be missing for 5 looks in a row, a second apart, since some apps and sync tools replace a file by deleting it first. A file iCloud Drive keeps only in the cloud is not missing.
- Select all and delete counts too. Only when the hub was off meanwhile and the folder is in no Obsidian vault (no .obsidian folder at or above it) do the notes stay: an empty folder may then be a disk that is not there. Delete those on the tablet.
- An export folder that is gone itself, renamed or deleted, deletes no note. Until it is back the hub writes no files, and at its next start it makes the folder and writes every note there again. After renaming the folder, start the hub with -export and the new name.
- When a file in the folder names the note but cannot be read as its drawing, the note stays.
- Deleting a note on the tablet does not delete it on the Mac.

## Obsidian

Install the Excalidraw plugin in Obsidian. Then start the hub with an export folder inside your vault (-obsidian is on by default):

```sh
kobodraw-hub -export "$HOME/Notes/Vault/Kobo"
```

The hub writes name.excalidraw.md files in the plugin's own layout. Obsidian shows them as drawings. With -obsidian=false the hub writes plain .excalidraw files, which the plugin can still open. It shows a note that the file is in compatibility mode.

The format is set by -obsidian only. The hub log says at start which one is in use, for example "export: /Users/me/Notes/Vault/Kobo (Obsidian format, .excalidraw.md)".

### Switching an export folder to -obsidian

When the hub starts with -obsidian, it replaces its own plain exports, once both of its ports are open (a second hub that cannot start changes nothing). For every note that has a .excalidraw file of its own in the export folder (under one of the note's names, holding the note's kobodraw.id), the hub writes the note's .excalidraw.md file and then removes the .excalidraw file. A .excalidraw file the hub did not write or read as it is now (one under another of the note's names, which the hub does not watch, or one from a hub without records) is read first, the way the hub reads a note's file without a record of it (see Edits made on the Mac): its new elements and the ones with a later updated time reach the note, and nothing is deleted. One that cannot be read stays. Up to 0.12.5 such a file was removed unread, and the edits in it were lost. The note's .excalidraw.md file is read first too when the hub did not write or read it as it is: when the folder was on -obsidian before, then plain for a while, and the file was edited in Obsidian meanwhile, for one. Up to 0.12.5 its drawing was written over. It logs one line per note. If the .excalidraw.md file cannot be written, or does not link every picture of the note (for example when the kobodraw-files folder cannot be written), the .excalidraw file stays, since it holds the pictures. A .excalidraw file that changes while the hub writes the .excalidraw.md file stays too, with the change, which the hub has not read. The hub logs why. Files that are not a note's own are never touched. Notes without a .excalidraw file are not exported at start, so an export you deleted does not come back until the note changes on the tablet.

This only goes one way. Without -obsidian the hub never removes a .excalidraw.md file, since it can hold your own text.

### The file

A new note's file looks like this (the JSON is shortened):

````markdown
---
excalidraw-plugin: parsed
tags:
  - excalidraw
book: "[[Dune Messiah]]"
author:
  - "[[Frank Herbert]]"
link: https://example.org/dune-messiah
created: 2026-12-08T09:14
updated: 2026-12-08T10:02
source: kobo-draw
kobodraw-id: 20261208-091400-k7x2
---
==⚠  Switch to EXCALIDRAW VIEW in the MORE OPTIONS menu of this document. ⚠==

[[2026-12-08]]
[[Dune Messiah]]

# Excalidraw Data

## Text Elements
a word I wrote ^k3v9x0aq

## Embedded Files
5b2c...e1: [[5b2c...e1.png]]

%%
## Drawing
```json
{
	"type": "excalidraw",
	...
}
```
%%
````

From top to bottom:

- Properties. excalidraw-plugin and the excalidraw tag are what the plugin writes. The hub owns created and updated (local time, from the tablet's note), source (always kobo-draw), kobodraw-id (the note id) and kobodraw-words (what the handwriting says; see Search in handwriting). A book's canvas (see Book canvases) also gets book, a link to a note named after the book's title, author, a list with a link per author, and link, the web link of the book as plain text, when the tablet found one in the book's identifiers. Characters Obsidian does not allow in note names (* " \ / < > : | ? # ^ [ ]) are left out of the book and author links, so "Dune: Messiah" links to [[Dune Messiah]]. A note without a book leaves book, author and link alone, and one whose book has no web link leaves link alone, so you may set them yourself.
- The plugin's notice line, then the back of the note: your own Markdown. A new file starts it with a link to the daily note of the day the note was created ([[YYYY-MM-DD]], left out with -no-daily-link); a book's canvas starts it with a link to the book instead. These lines are only written into a new file. After that they are yours: change or delete them and they stay that way.
- # Excalidraw Data down to the end of the Drawing section: the drawing. Text Elements lists each text, as typed (not as wrapped in its shape, the way the plugin writes it), with its 8 character block id, Embedded Files links the picture files, and Drawing holds the scene JSON. The scene also keeps the note's kobodraw block.
- Elements erased on the tablet or the live page since the file was written last stay in the scene once more, marked "isDeleted": true, with no Text Elements line. The plugin merges a file that changes under a drawing it has open: it takes out what the file marks deleted but keeps what the file only lacks, and saves that back, so without the marks an erased element stayed in Obsidian and the hub wrote the file again and again. The next write leaves the marks out, and they change nothing when the hub reads the file. Up to 0.12.4 an erased text that came back this way also came back on the tablet, as a new text.

### What the hub keeps

Before it writes a file that exists, the hub reads it and checks its kobodraw-id property. Only the note's own file is changed, and in it only the hub's properties (created, updated, source, kobodraw-id, kobodraw-words, and book, author and link in a book's canvas) and the Excalidraw Data are replaced. Kept byte for byte:

- every other property and every line of the front matter around them: tags you added, aliases, comments, the way Obsidian formats lists. A hub property you deleted comes back; one you moved stays where you put it. excalidraw-plugin is only added when it is missing, so raw stays raw.
- everything between the front matter and # Excalidraw Data: the notice and your text, including back-of-the-note cards and the plugin's Markdown image blocks.
- whether the Excalidraw Data starts with %% (the plugin writes it so to hide all of it from the reading view) and anything after the Drawing section.
- the Embedded Files line of a picture that does not link the hub's own copy in kobodraw-files, such as one you pasted in Obsidian (see Pictures).

The hub finds the end of your text the same way the plugin does (getExcalidrawMarkdownHeader in the plugin's source): at the first line # Excalidraw Data, with the %% and the card line # right above it. So a file the plugin rewrote parses the same, also with its compressed-json Drawing and its Element Links section. Do not write a line # Excalidraw Data in your own text: the plugin cuts the file there too.

A file is left alone, and the note is written beside it as "Name (note id).excalidraw.md", when:

- it has no front matter, or a kobodraw-id of another note, or none at all (a file the hub wrote before it had kobodraw-id is still known by the kobodraw.id in its uncompressed Drawing)
- it has the note's id but no # Excalidraw Data heading or no Drawing section after it, or Windows line ends, so merging could lose something

The hub logs once for each file it leaves alone.

When you rename a note on the tablet, the file under the new name takes over your text and properties from the old file, and the old file is removed. Renaming the file in Obsidian does not rename the note, but the file keeps your name (see Deleting a drawing on the Mac). Up to 0.22.0 the next export wrote a new file under the tablet's name beside it.

### Search in handwriting

With kobodraw-reader beside kobodraw-hub (the installer puts it there; macOS 15 or later) the hub has the handwriting read and writes the words into the file's kobodraw-words property, on one line, where Obsidian's search finds them. In a book's canvas the words of each page follow its number ("p. 5: ..."). The drawing stays as it is, and nothing leaves the Mac: the text reader is macOS's own (Vision). Clips are not read.

- It happens while the Mac has nothing better to do: once no note changed for 2 minutes, at the lowest priority, and only for notes whose drawing changed since they were read. On battery only notes changed in the last hour are read, and none in Low Power Mode or while the Mac is hot; the others are tried again after half an hour, then less and less often, up to once a day.
- What was read is kept in <data-dir>/words, one small file per note. Delete that folder and start the hub again to have everything read again.
- Expect mistakes: of 124 words in six test notes, written in single letters, it read 122 right; joined writing is harder. Languages are the ones macOS reads in pictures, so no Persian, for one.
- When macOS cannot read (on macOS 27 this happens on some Macs, and on every virtual one), the hub's log says "handwriting: ..." with the error, and the hub tries again later. Restarting the Mac may help.
- To do without: `kobodraw-hub config no-handwriting true`, and start the hub again. It takes the words out of the files.

### Known limits

- Changes to the drawing in Obsidian reach the tablet (see Edits made on the Mac). Frames reach the tablet, which draws them with their names and lists them as places. Embedded notes and web pages stay in the note and the file, but the tablet does not draw them. Pictures that are not PNG, JPEG, GIF, WebP or BMP files (SVG, a URL, a LaTeX formula) do not reach the tablet; the Embedded Files lines of pictures you pasted stay.
- Text edited only in the Text Elements section counts once the plugin saves the drawing, since the hub reads the Drawing section.
- An app that saves an older copy of the file over one the hub just wrote loses nothing on the tablet (see Edits made on the Mac), but the drawing in that app goes back to its copy until the hub writes the file again, some seconds later.
- Deleting in excalidraw.com, or another app that keeps no deleted elements in the file, only the elements the hub wrote last and nothing else of that write: the deletion is not taken, since the file cannot show that the app had them. Delete them on the tablet, on the live page or in Obsidian.
- Moving the file out of the export folder, also within the vault, deletes the note on the tablet (see Deleting a drawing on the Mac). The moved file stays as it is, with its pictures.
- The daily link is always [[YYYY-MM-DD]]. With another daily note format, turn it off with -no-daily-link and link the day yourself.
- The book, author and link properties of a book's canvas are rewritten from the tablet on every export.

### Pictures

Pictures in a note (the Mac screen picture, for one) are written as image files into the kobodraw-files folder inside the export folder, named FILE-ID.png or FILE-ID.jpg, and the .excalidraw.md file lists them in its "## Embedded Files" section as FILE-ID: [[FILE-ID.png]], which is how the plugin finds them. Only pictures go there: the drawing itself stays in the .excalidraw.md file.

The hub lists the picture files it wrote in kobodraw-files/.kobodraw-files.json, with the size and SHA-256 of each. When it starts, and when you run kobodraw-hub clean, it deletes the ones nothing in the vault links any more: those of a drawing you deleted, or of a picture you erased.

- Linked means that a .md, .canvas or .excalidraw file of the vault names the picture file. So the pictures of a drawing you moved elsewhere in the vault stay, and so does one you embed in another note. The vault is the nearest folder at or above the export folder that holds a .obsidian folder, or the export folder itself. Folders linked into it count; hidden folders, such as Obsidian's .trash, do not.
- The vault is only read when a picture is left that no export file links. When some of it cannot be read, no picture is deleted, and the hub logs why.
- Only a file in the list that still holds the bytes the hub wrote is deleted. A file you changed or put there yourself never is, and a file of the right name that the hub did not write is never written over. A picture file from before the list existed is taken into it once a note shows it again and the bytes match.
- The hub keeps the pictures its notes show in its data folder. A drawing you put back from the trash gets its pictures back when the hub reads it, a few seconds later.

A picture you paste into the drawing in Obsidian stays where Obsidian saves it (its attachments folder). The hub reads it from there (see Edits made on the Mac) and, when it writes the file again, keeps that picture's Embedded Files line as it is instead of copying the picture into kobodraw-files.

### Book canvases

A book has two kinds of notes on the tablet: the book's own note (the free sheet: cards, page stamps, free drawings) and page notes, the notes written on a page, one per page. The hub keeps one file per book for all of them, the book canvas, and no file of their own. It is named after the book's own note, "Classical Mechanics.excalidraw.md" for a note named Classical Mechanics; a book without an own note takes the book's title (or its file name when the title is empty). On top lies the book's own note as a free sheet, every element as it is (cards with their pictures, stamps, texts, drawings), moved as one block so that it ends 200 units above the first page and starts at the pages' left edge, not scaled. Below it the pages lie one below the other in page order, and on and beside each page the notes you wrote there, where you wrote them. A small grey label "p. 41" sits above each page. When a book has more than one own note (from two tablets, say), the oldest names the file and lies right above the pages, each further one above the one before.

- In Obsidian each page is the page of the PDF itself, shown by a link like [[Classical Mechanics.pdf#page=41]]. Copy the PDF into your vault under the same file name it has on the tablet; any folder of the vault works. The hub does not copy the PDF, does not look for it and does not make pictures of pages. Without the PDF in the vault, the plugin says it cannot find the file and the page stays empty.
- The pages are locked, so they do not move while you look around. Unlock one in the plugin if you need to.
- A page of a book that flows its text (EPUB and the like) shows the picture of the page the tablet made (in grey, 1264 by 1680 on the Kobo Libra Colour), locked, under the copies of the highlights and the ink, with the id the outline would have (page_41). The tablet makes it a moment after its note closed and names it in the note's page block (`"picture"`, a file id); its bytes come over the files connection like those of any picture of the note: the hub asks for them (need_file) and keeps them while the note names it. In Obsidian the picture goes into kobodraw-files like the pictures of notes; with -obsidian=false it is in the file's files map. Until its bytes are there a page with ink is a grey outline, so ink always shows, and a page with highlights only is not in the file (one that has its text as lines is); bytes that come later make the hub write the file again. A page of text is about 140 to 200 KB (measured with KOReader 2026.07 on a test EPUB), so 50 written pages add about 7 to 10 MB to the vault, once; a smaller font makes more of it.
- A page of such a book that shows nothing but text comes as text instead of a picture: the page block's `"lines"`, one entry per line of the page with its place, its size and its words. The book's file shows the outline of the page and over it one locked text per line (page_41_line_0 and on), in Helvetica, sized the way the tablet draws these lines: a line fits at the size that makes its text as wide as on the tablet, never higher than the line; lines of one height take the size a quarter of them fit at, and one that fits only at a smaller size takes that. So a line ends at or before where it ended on the tablet and never lies over the margin, and words inside a line may lie a little beside where they were. In Obsidian each line stands in the Text Elements section, so the search finds the book's words. These texts are the hub's, like the picture: what you do to one in the file reaches no note, and the hub's next write puts it back. A page with a picture shows the picture.
- A page of a book that flows its text carries, once the tablet sent it, where the page is in the book (the page block's `"anchor"`: the crengine xpointers of its start and of the next page's start, its text and its chapter). The label above the page then names the chapter, "p. 41, The Abbey", so Obsidian's search finds the chapter, and the page element keeps the anchor with the page's whole text in its customData as `kobodraw_page` (`from`, `to`, `text`, `chapter`), which Excalidraw and the plugin keep as it is: the text is in the file for whoever reads it.
- With -obsidian=false a PDF page, and a page of a book that is no PDF and does not flow its text (DjVu, comics), is a grey outline instead.
- A book that flows its text (EPUB and the like) has its page notes per layout: page 41 at one font size is not page 41 at another. All layouts go into the one file. The layout you wrote in most recently is the column under the sheet; each other layout is a further column to the right, newest first, 200 units from the one before, under a small grey label "Earlier layout 1a2b3c" (six hex digits of a hash of the layout the tablet names). Each column shows its notes on the pictures of their own pages, as that layout laid them out.
- Pages with KOReader highlights and no ink come from the tablet too (a tablet after 0.14.0): for a book that has a file here, the tablet keeps a page note for every page with a highlight, holding only the copies of its highlights, and sends it like any page note. The hub does nothing new for them: such a page shows in page order with the others, the highlight rectangles on the PDF page or the picture of the page. When the last highlight of such a page goes in KOReader, the tablet sends the note without them (their deletion recorded), and a page note without elements leaves the file; nothing else of the file changes. An older hub shows them the same way, and a newer hub with an older tablet simply gets none, so the versions can be mixed. Size: each such page adds its highlight rectangles (each carries the whole KOReader annotation, about 1.5 KB per line of highlight in the tablet's line) and, for a book that flows its text, the picture of its page (170 KB on average, 30 to 200 KB, over 30 pages of the test EPUB with KOReader 2026.07): with -obsidian the picture goes into kobodraw-files, not into the canvas, so 200 highlighted pages add about 34 MB to the vault and little to the canvas; with -obsidian=false it is a data URL in the canvas, a third larger than the picture, so 200 highlighted pages add about 45 MB to a plain canvas; the hub reads back an export file of up to 256 MB.
- By default the canvas shows two kinds of pages: those with ink on them and those with highlights (note.BookPages). Ink counts for every page it reaches onto: an arrow from the margin, from another page or from the free sheet brings the page in. A page that ink joins to the one before lies right under it, as on the tablet, so the arrow ends where you drew it; the free sheet stays above page 1, so an arrow from it ends above the page, not on it. Ink beside a page that touches no page is in the file at its place under the label "p. 41", without the page. With -book-pages all it shows every page of the book in each column; a page without notes takes the size of the nearest page with notes. Every page shown is a PDF page Obsidian has to draw, so a long book with all its pages makes the canvas slow or unusable. A short paper is fine with all.
- The canvas is written again 5 seconds after the last change in a note of the book (30 at the latest, see Protocol decisions), from all the book's notes the hub holds, so it is always complete. A book with an own note gets its file also when the note is empty and no page has notes. For a big book this takes a while: on a test machine 30 pages of 50 strokes took about a tenth of a second, 200 pages of 300 strokes (a 57 MB file) about 4 seconds, during which other exports wait.
- The canvas goes both ways. What you change in it on the Mac reaches the book's notes and the tablet, by the rules of a note's own file (see Edits made on the Mac): a deletion only when the file shows the copy the note holds, and a save of an older copy never undoes what the tablet drew since. Each element's id in the canvas says which note it is of: the note's id and an underscore come before the element's own id (20261217-100000-ab12_f12).
  - A changed or deleted element goes to its note, moved back by where the note lies in the canvas.
  - A new element goes to the note whose part of the canvas it lies in, or, where no note's part is, to the nearest one (by the distance across plus the distance down to the edge of its part), and keeps the place you gave it: in the file it does not move. A page's band runs from halfway up the gap above the page (its label and the ink around it) to halfway down the gap below; the first page's band reaches up without limit (in the main column only up to the sheets), the last page's down; columns split halfway between them; the sheets take the room above the pages, each from halfway to the next. With two notes on one page (from two tablets), the oldest takes new elements. A new element grouped with a note's ink, or a text in a note's shape, goes with it.
  - Plain ink you drag out of its note's band into another note's band moves to that note, under a new id: its id in the canvas (the old note's id, an underscore and its own id), so it never takes an id the other note's tablet gives. The tablet gets an update line in the new note, then a delete line in the old one, since it shows a note's ink only around its own page. Cards, stamps and other elements the tablet marks as its own stay in their note wherever you drag them.
  - The pages, their labels, the labels of earlier layouts and the copies of the book's highlights are made by the hub or the tablet: edits of them go nowhere, and the next write puts them back.
  - The Mac edits and adds to the notes that exist; it never makes a note. New page notes and the book's free sheet start on the tablet. With -book-pages all, ink on a page shown without a note goes to the nearest page that has one, where it stays in the file, though the tablet shows it only while that page is on screen. Ink above the pages of a book without an own note goes to the first page. Ink you drag onto a page without a note stays in its note.
  - A save of a copy an app read before the hub's last write is read as usual. An edit in it of a note the hub has moved since (a page above it grew, say) cannot be placed: the hub applies what it can place, keeps the file as it is as "Classical Mechanics (Mac edits 2026-12-17 15.04.05).excalidraw.md", which it never touches again, and writes the canvas.
  - What the plugin changes in any file it opens is no edit, and the hub does not answer it with a write: it measures each text again with the Mac's fonts (and wraps the text in a shape again), gives ink an order index, drops the kobodraw block from the drawing and adds its view to a PDF page. The hub writes the rest the plugin's way (texts, and elements with a link, with 8 character ids; the Text Elements as typed; legacyTextWrap on a shape holding a text). Your own text and properties in the canvas file are kept as in a note's file (see What the hub keeps) and are no edit. A .excalidraw canvas (-obsidian=false) saved without its kobodraw block, by excalidraw.com or the plugin, is still found as the canvas.
  - From 0.14.0 book.8, which wrote the canvas one way: the first time the hub finds that file changed, it keeps a copy as "(Mac edits ...)" when the drawing is not the one book.8 wrote, then writes the canvas over it, your text and properties kept, and reads it back from then on. The ids of the elements change once (book.8 put the page number in front), so the first write marks every old one deleted.
- When the last note of a book becomes empty, the canvas stays and is written again without it. The hub never removes a canvas, except the one under the old name when its name changes (you renamed the book's own note, say), and only when the file is still as the hub wrote it. The file under the new name takes your text and properties along.
- The canvas follows the same naming rules as every export: it never takes the file of a note or another file, and moves to "Classical Mechanics (book-ID)" when the name is taken. Its kobodraw-id property starts with book-.
- Strokes on a new page can reach the hub before the page's note does, which the tablet sends once the pen is away. They get no file until the note is there and says which book it is of. Up to 0.23.0 they got a file of their own, named after the note's id (20261226-115119-9zg9.excalidraw.md) and holding only those strokes, which stayed beside the book's file. The hub removes such a file when it next writes the book's file, and keeps one you wrote text in as "(Mac edits TIME)".
- On the live page, page notes are listed last, folded under "Book pages". The book's own note is listed with the other notes, and an edit made on the live page reaches the tablet too.

Updating from a hub before one file per book (0.14.0 test lines up to book.5). Those wrote the book's own note as an ordinary file, read back like any note's, and the page notes into "Classical Mechanics pages.excalidraw.md", one "pages (layout 1a2b3c)" file per layout of a flowing book. The first time the new hub writes a book's canvas (at start for every book the hub holds):

1. The own note's file: what you changed in it on the Mac and the hub has not read yet is read first, by the old rules, so it reaches the note and the tablet (a deletion only when the file shows the copy the note holds, as always). Then the file becomes the book's canvas: the hub writes the canvas into it, under its name, and your text and properties in it stay. If the file cannot be read, changes while it is read, or the book already has its canvas file, it stays as it is (the hub logs it), and the canvas goes to a name of its own.
2. Each old "pages" file the hub has a record of: when the drawing in it is still the one the hub wrote (a save by the plugin does not count) and it holds no text of yours (only the hub's and the plugin's properties, the excalidraw tag alone, the notice and the book link the hub wrote), it is removed, since the canvas holds all of it. Otherwise it is kept as "Classical Mechanics pages (Mac edits <time>).excalidraw.md" and never touched again. A file that cannot be read stays as it is. A "pages" file the hub has no record of (the data folder was lost, or it is not the hub's) is left alone.

### From the API

GET /api/notes/NOTE-ID.excalidraw.md with the local key gives the Obsidian file for any note, as a new file would be written: with the daily link unless -no-daily-link is set, and without picture files.

## Start the hub at login

Let Hammerspoon 2 start it: hs.spoons.load("KoboDraw").run({ hub: { export: ... } }) in init.js starts ~/.local/bin/kobodraw-hub detached and skips the start when one is already running. Logs go to ~/Library/Logs/kobo-draw/hub.log. See hammerspoon/README.md.

## Test without the tablet

Start the hub. Open pairing in another terminal with server/bin/kobodraw-hub pair (or pick Pair a tablet in the KoboDraw panel). The fake tablet then pairs like the real one, once:

```sh
mise run server:fake -pair
```

It prints a code. Type it into the waiting kobodraw-hub pair (or the Hammerspoon prompt). The pairing is saved in ~/Library/Application Support/kobo-draw-fake/pairing.json, or the file you pass with -state.

Then:

```sh
mise run server:fake
```

The fake device connects, makes a new note, and draws handwriting, shapes and text in real time. Watch it on the live page.

Other options, passed after the task name like mise run server:fake -loop, or to server/bin/fakedevice directly:

- -loop keeps drawing new pages until you press Ctrl-C
- -note some.excalidraw replays an existing note file stroke by stroke
- -pair -addr 192.168.1.20:8788 pairs with a hub on another machine; later runs use the address saved at pairing
- -state some.json keeps the pairing in another file, for example to pair two fake tablets
- -name "Desk tablet" is the name shown on the Mac when pairing
- -rate 200 streams 200 pen samples per second instead of 100. A real pen sends about 100 to 200.
- -load 45s writes pages without stopping for 45 seconds, with hover positions at 30 per second along the way between two strokes, like a real pen. Use it to measure CPU while writing, for example together with -rate 200.
- -hover draws the page, then sends pen hover positions moving around a circle, 30 per second for about 8 seconds, and then one hover off. It prints the hover state from the welcome and any hover_on the hub sends.
- -screenshot draws the page, then asks for a screenshot. It waits up to 15 seconds for the background answer and prints it. When an image is ready it downloads it on its own connection with get_background and prints its type, size and byte count. When the answer names a file it also places the picture in the note as the screen picture element below everything and answers taken, like the tablet. Without a viewer connected the answer is the error form, {"t":"background","note":"...","error":"The Mac screen picture needs the Hammerspoon overlay on the Mac."}.
- -picture draws the page, then places a generated PNG in the note as an image element and sends its bytes with put_file on a files connection, then fetches it back with get_file. Watch it appear on the live page.
- -report speed.txt connects with the saved pairing, sends the text of the file as a speed report like the tablet's Speed test, waits up to 10 seconds for the report_saved answer, prints it and exits without drawing. It prints the saved file's path, or says the hub does not take reports when its welcome lacks reports:true. It cannot be combined with -pair or the drawing options.
- -find 255.255.255.255:8788 searches for hubs like the tablet's Find the Mac on this network: it sends the find request three times within 2 seconds to that address (a broadcast address or one hub's own address) and prints each hub that answers with its address, name, whether pairing is open, its certificate and whether this fake tablet is paired with it. It cannot be combined with other options.
- -book "Dune Messiah" -author "Frank Herbert" sends the note as written in a book: every snapshot carries a kobodraw.book block with the title, the authors (repeat -author for more), a made up path on the Kobo and an id, and the first text of each page gets a book position in its customData. The note is then the book's own note, so the hub writes it into the book's one file (see Book canvases), which gets the book and author properties and the book link with -obsidian.

-hover, -screenshot and -picture can be used together. They cannot be combined with -loop.

## HTTP API

Only on this Mac. Every /api route needs the header Authorization: Bearer KEY, with the key from kobodraw-hub token. Requests whose Host is not localhost, 127.0.0.1 or [::1] with the hub's port get 403, and so do requests with an Origin from any other site.

- GET /api/status: protocol version, active note, whether a tablet is connected, number of viewers, whether hover streaming is on, the ready text printed at startup, hub version, and export folder
- GET /api/notes: all notes, newest first
- GET /api/notes/NOTE-ID: the note as a .excalidraw document, with its pictures inside as data URLs
- GET /api/notes/NOTE-ID.excalidraw: the same, as a download
- GET /api/notes/NOTE-ID.excalidraw.md: the Obsidian file, as a new file would be written
- GET /api/notes/NOTE-ID.svg: a simple SVG preview. Pictures link to /api/notes/NOTE-ID/files/FILE-ID; a picture whose bytes the hub lacks is a grey frame
- POST /api/notes/NOTE-ID/background: store a PNG or JPEG (at most 16 MB) as the note's background. The type is read from the image itself. Answers 204, or 415 for anything else. The hub then sends a background message to every viewer and every tablet.
- GET /api/notes/NOTE-ID/background.png: the stored background with its real content type (a JPEG is served as image/jpeg under the same path). 404 when there is none.
- DELETE /api/notes/NOTE-ID/background: remove the background and send a background message with cleared true. The Mac screen picture elements of the note (image elements with customData.kobodraw_role "screen") are deleted too, on the tablet and the live page alike. Answers 204, also when there was none.
- GET /api/notes/NOTE-ID/files/FILE-ID: the bytes of one picture of the note, with its content type. 404 when the hub does not hold them.
- PUT /api/notes/NOTE-ID/files/FILE-ID: store the body as a picture of the note, as the live page does with a picture you paste before it sends its element. The picture is converted and scaled as in Edits made on the Mac; the type is read from the bytes. Answers 204, 404 when there is no such note, 400 for a file id that is not valid, 415 for anything but a PNG, JPEG, GIF, WebP or BMP picture, and 413 for one over 64 MB or 8192 by 8192 pixels, or one the store has no room for. Tablets and viewers get the file line when the picture is new.
- GET /api/tablets: the paired tablets with id, name, date added and whether each is connected
- DELETE /api/tablets/ID: forget a tablet and close its connections
- POST /api/clean: delete the pictures in kobodraw-files that nothing in the vault links any more (see Pictures). Answers {"removed": ["FILE-ID.png", ...]}
- POST /api/pair/arm: open pairing for 3 minutes. Answers {"seconds": 180}, or 409 with {"error": "...", "seconds": N} while pairing is closed after failed tries
- GET /api/pair: the open pairing request, or 204 when there is none
- POST /api/pair/ID: answer it with {"code": "..."} or {"decline": true}. Answers once the request ends, with {"result": "paired"} or how it failed
- /ws: WebSocket feed for live viewers. The first frame must be {"t":"auth","token":"KEY"}; nothing is sent before it

## How the tablet and the hub stay in step

There are two phases, and nothing else.

1. Agree, each time the tablet connects, in Sync notes now, and by itself without a note open when the two may differ (app/README.md, "How notes go without a note open"). The welcome lists every note the hub holds with two marks: updated, the time the tablet last changed the note, and sum, a fingerprint of its elements. The tablet compares them with its own copy. It sends a note whole when the hub does not list it, when its own updated is later, or when the sums differ. The hub merges the copy element by element and answers with the merged note when that is not what the tablet sent, else with an ack. Then both hold the same note.
2. Share changes, while connected. Each change goes as a line of its own (begin, pts, end, add, update, delete, rename, view), with all the other side needs: the content, the place in the drawing order and the times. touch keeps the note's updated time current.

- A change made on the Mac gives the element a new time but leaves the note's updated alone. The sum shows it. Up to 0.23.2 the tablet compared only updated, so Sync notes now could miss such a change.
- A whole note is sent for nothing else than a note the two sides did not agree on yet, or one that changed in a way no line tells. Up to 0.23.2 the tablet sent the open note whole up to once a minute.
- If a line was lost or the two sides changed the same element at the same moment, the sums differ at the next connect, and that note is exchanged once.
- sum is the number of elements, a colon, and the FNV-1a 32 bit hash, as 8 lower case hex digits, of one line per element in drawing order: its id, a tab, its updated time in unix milliseconds (0 when it has none) and a newline. An empty note has 0:811c9dc5. tests/sum_vectors.json holds cases both sides are tested with.
- Of two copies of one element the one changed last stays, whole. A new change always gets a time later than the copy it changed, so a clock that is behind loses nothing. This is what Excalidraw itself does (union by element id, deletions kept as marks, the latest version wins), and it is enough for one owner who goes from one device to the other. It does not join two changes of the same element made on both sides while apart: the later one stays.
- internal/hub/together_test.go holds it all together: the real plugin and a real hub, random things done on both sides over a network that breaks at any moment, clocks that disagree, and a hub that restarts. A minute later, with nobody asking for a sync, both sides must hold the same notes, with no ink lost and none back that was deleted. TOGETHER=100,50 runs 50 other sequences from the 100th.
- The copies of KOReader's highlights are the tablet's alone. After a merge the hub holds exactly those of the tablet's copy.
- Older versions work together with newer ones: "sums":true in the welcome says the hub speaks this model, and every new field may be missing.

## Protocol decisions

These are the choices the hub makes where the protocol leaves room.

- welcome.known lists every note, deleted ones included, as {"id":N,"updated":SECONDS,"sum":"3:01901e92"}; see How the tablet and the hub stay in step.
- Only a full note snapshot and touch change kobodraw.updated. {"t":"touch","note":N,"updated":SECONDS} raises it to that time and never lowers it. It makes no note, does not bring back a deleted one, and leaves the 0 of a note the hub made for an event (below) alone, so the tablet still sends that note whole. The note is then saved and exported like after any change, so the updated property in Obsidian follows. Other events (begin, pts, end, add, update, delete, view, rename) leave it alone.
- add may carry "after", the id of the element directly below the new one in the drawing order, or "" for the bottom. Without it, or when the hub does not hold that id, the element goes on top. An element the hub already holds is replaced in its place. Viewers get the line with its after.
- delete may carry "at", when the elements were deleted, in unix milliseconds. The receiver remembers each as deleted at that time, or one millisecond after the element's own updated time when that is later. Without at the hub takes its own clock. Deletions made on the Mac go to tablets and viewers with at.
- end may carry "updated", the finished stroke's updated time in unix milliseconds. The hub keeps the later of that and the time it has.
- A whole note is answered with the merged note when its ids, updated times and order are not those of the copy sent, which is when the sums differ. Otherwise the answer is an ack.
- A deletion is remembered for 30 days. One that takes an element out of the copy the tablet sent is kept longer, until the tablet's copy lacks the element.
- An event for a note the hub does not have creates an empty note. Its name is the note id and its updated is 0, so any snapshot from the tablet replaces it.
- A note deleted on the Mac stays in the data folder with kobodraw.deletedAt, the time in unix milliseconds. The hub sends tablets {"t":"deleted","notes":[{"id":"...","updated":...,"at":...}]}, updated being the kobodraw.updated of the deleted copy and at the deletedAt. Welcome carries the same list as "deleted", left out when empty; those notes are in "known" too, so an older tablet does not send them again. A tablet moves its copy to Recently deleted when its own updated is not later.
- A snapshot of a deleted note that draws nothing the deleted copy did not, copies of highlights aside, leaves it deleted, and its ack carries "deleted" with the deletedAt. Any other snapshot brings the note back, and so does one with kobodraw.restored (unix milliseconds, set when the note is restored on the tablet) later than the deletedAt. begin, pts, end, add, update and delete bring it back too, unless they are about copies of highlights only; view, rename and touch do not.
- When no note is active, the first begin or add makes its note the active one.
- hello with a known token must be the first line on a tablet connection. A later hello is answered with welcome again.
- Element fields the device sends beyond the ones it owns are kept, not replaced by defaults. Fields Excalidraw does not define for that element type are dropped. Element types other than freedraw, rectangle, ellipse, line, arrow, text and image are rejected. An image needs a fileId (letters, digits, dash and underscore, at most 128) and a positive width and height.
- Version bump: add and update store version as the larger of the sent and stored version, plus one. pts and end add one. versionNonce gets a new random value each time. Snapshots are stored as sent, except that an element's version never goes back: a copy that draws as the stored one keeps the stored version, one that draws otherwise gets one above both. Excalidraw apps take the copy with the higher version, and the live page goes by it (below).
- Viewers get pts and end with "version", the stroke's version once stored. A live page sends update with "base", the version of the hub's copy it changed (none for an element it made), and delete with "base", an object of element id to that version. The hub takes a viewer's change or deletion of an element only when its copy has that version, or the version the viewer's own last edit of it was stored with. Otherwise it sends that viewer its copy back (an update line, or a delete line for an element it deleted since). Export files are read the same way; see Edits made on the Mac.
- A freedraw element with one point is stored with that point twice, because Excalidraw drops freedraw elements with fewer than two points. When more points arrive the copy is dropped, so the stored stroke matches the tablet's own. Only that copy is dropped: two equal points the tablet sent itself are both kept. Pressures are padded or cut to one per point.
- A note snapshot is always stored, but it is sent on to viewers only when it draws differently from the copy the hub already held. A snapshot often matches what viewers already built from the live events, so they are spared decoding and redrawing the whole note. Element version, versionNonce, updated and seed are left out of that comparison, since the hub sets its own and the tablet does not send seed. Spaces and the order of keys inside raw JSON fields such as customData do not count as a difference.
- The kobodraw block may hold a book; see Books below.
- In the Obsidian file, text elements whose id is not 8 characters get a stable 8 character id, because the plugin needs that length to link the Text Elements section. So do elements with a link whose id is longer, which the plugin would give a new id each time it loads the file (a book canvas's ids are that long). References follow: a text's containerId, the ids in boundElements and the elementId of arrow bindings. Only the .excalidraw.md copy changes; the stored note keeps the tablet's ids, and the hub maps the block ids back when it reads the file.
- Excalidraw ignores appState.name when it opens a file. The note name lives in the hub, the live page and the export file name. It is lost if the file is saved again from Excalidraw.
- Stored and exported .excalidraw files are compact JSON, not pretty printed.
- Export names: when two notes share a name (ignoring upper and lower case), the later one is written as "Name (note id).excalidraw". Renaming a note deletes its old export file, when that file is still the note's. A file of the name that is not the note's is never written over; see Pick the export folder.
- A changed note is saved into the data folder after 1 second without changes, or at the latest 10 seconds after the first unsaved change, even while you keep writing. Its export file, megabytes that Obsidian loads again each time, is written after 5 seconds without changes, or at the latest after 30. A change from the Mac is saved at once and exported by the same rule (see Edits made on the Mac). Saves run one at a time, so the newest copy of a note is the one left on disk. On shutdown all pending changes are saved and exported.
- hover from the tablet is passed on only to the viewers that watch that note. It is never stored and does not change the note.
- hover_on from a viewer is stored in memory and sent to every tablet and every viewer. A tablet gets it in welcome.hover when it connects, a viewer gets it right after the note on connect. It starts on when the hub starts. The Hammerspoon overlay sends its saved choice every time it connects.
- screenshot from the tablet goes to every viewer. When no viewer is connected the hub answers the tablet with {"t":"background","note":"...","error":"The Mac screen picture needs the Hammerspoon overlay on the Mac."}.
- pair_done tells viewers that a pairing request ended and includes result plus text. The text comes from the same result wording used by the command line pair flow.
- A background message from the tablet without a url or an error removes that note's background, the same as DELETE /api/notes/NOTE-ID/background. The tablet sends {"t":"background","note":"...","cleared":true} when Hide screen is tapped.
- A background message with an error from a viewer goes to every tablet. The overlay sends one when screen pictures are off on the Mac (Ask for screen pictures in the KoboDraw panel, off until turned on) or the capture failed.
- Backgrounds live in <data-dir>/backgrounds as NOTE-ID.png or NOTE-ID.jpg, one per note. They are not part of the note document and are never exported. rev is at least the time in milliseconds: an image found at start gets the time of its file, and every new image or delete gets a rev later than the last one and than the current time, so revs keep growing across restarts.
- Viewers get the background url as a path, /api/notes/NOTE-ID/background.png. A tablet gets no url: it fetches the image on a second TLS connection with get_background. The hub sends the background message when the tablet makes a note active that has a background, and whenever a background changes.
- A background message also carries "file": the id of the same bytes in the note's picture store (the SHA-1 of the bytes, in hex). A tablet with pictures fetches the image, places it in the note as a locked image element with that fileId below everything (customData.kobodraw_role "screen"), and answers {"t":"background","note":"...","rev":R,"taken":true}. When rev still matches, the hub then forgets the background without telling anyone, so it is not offered again; the picture lives on as an element. An older tablet never sends taken and keeps getting the background as before. rev may come as a float such as 3.0.

### Pictures

A note's pictures are Excalidraw image elements. The note document holds only their metadata in its files map ({mimeType, id, created, lastRetrieved}); the bytes travel and are stored on their own. Stored notes never hold dataURL values: they are dropped when a note arrives and added only in exports.

- Storage: <data-dir>/files/NOTE-ID/FILE-ID.png or .jpg, mode 0600 in folders of mode 0700. Limits: 16 MB a picture, 4096 by 4096 pixels, 256 pictures and 256 MB of pictures per note. The type is read from the bytes and must match the type sent. A picture no element of its note shows and older than 10 minutes is deleted when the note is saved, so an undo on the tablet still finds it. A picture sent again counts as new from then, so the bytes the live page sends ahead of its element stay also when the hub had them long before, and the note is looked at while no change can come in, so an element that shows a picture again never loses it. Backgrounds keep their own store above as well, for tablets from before pictures.
- Files connection: the tablet opens a second pinned TLS connection to the tablet port, like the one for get_background, and sends requests one after the other. Each request carries the token; the first must. The hub closes the connection after 10 seconds without a request.
  - {"t":"get_file","note":N,"file":F,"token":T} is answered with {"t":"image","note":N,"file":F,"type":"image/png","size":S,"w":W,"h":H} followed by exactly S raw bytes, or with {"t":"image","note":N,"file":F,"error":"no such file"}.
  - {"t":"put_file","note":N,"file":F,"type":"image/png","size":S,"token":T} followed by exactly S raw bytes is answered with {"t":"file_stored","note":N,"file":F}, or the same with "error" when the picture breaks a limit or its type. A size of 0 or over 16 MB is answered with an error and the connection is closed, since the bytes cannot be skipped.
- On the stroke connection: welcome carries "files":true, which tells the tablet the hub keeps pictures; a tablet never opens a files connection to a hub without it. Welcome also carries "need":[{"note":N,"file":F}, ...] listing pictures the hub's notes show but whose bytes it lacks (left out when none). After a snapshot, add or update that shows a picture the hub lacks, the hub sends {"t":"need_file","note":N,"file":F}. When the hub gets new bytes it sends {"t":"file","note":N,"file":F,"type":T} to tablets, and the same with "url":"/api/notes/N/files/F" to viewers, which fetch it with the local key.
- An image element edited on the Mac is stored with status "saved": the hub stores its bytes first (see Edits made on the Mac).
- A picture below the others comes as an add with "after":"" (see Protocol decisions). An older tablet sends the whole note right after, which sets the order.
- Merging two copies of a note joins their files maps.
- Exports: .excalidraw files carry each picture as a data URL, so excalidraw.com shows them. Obsidian files link to copies in the kobodraw-files folder (see Obsidian).

### Reports

The tablet's Speed test and Picture speed test make plain text reports. When a hub is reachable the tablet sends the report to the hub, which saves it as a file on the Mac, so you can copy the text from there. The Speed test sends kind "speed", the Picture speed test kind "pictures", and the tablet's log sender uses kind "log". The hub takes any kind that follows the rule below, so a new kind needs no hub change. Reports go to `<data-dir>/reports` by default; set `reports` in `kobodraw-hub config` to choose another folder.

- On a stroke connection after hello, live or a short session, the tablet sends {"t":"report","kind":"speed","text":"..."}. Only a connection whose hello carried a known token may send it, like every other line; a report as first line, or after a hello with an unknown token, is never saved, and a forgotten tablet's report is not applied.
- kind is 1 to 32 letters, digits, dashes and underscores. text is UTF-8, at most 1 MiB (1048576 bytes). A larger text or a bad kind is refused and nothing is written. The 64 MiB line limit leaves ample room for a 1 MiB text with its JSON escapes.
- The hub saves the text as `KIND-YYYYMMDD-HHMMSS-TABLET.txt` in the reports folder, with the time in UTC and TABLET the tablet's name with every character other than letters, digits, dash and underscore made a dash, at most 32 characters (its id when nothing is left). A name that exists gets -2, -3 and so on before .txt. In the default folder the file is written atomically with mode 0600 in a folder of mode 0700; in a folder you chose it uses mode 0644 and a newly created folder uses mode 0755. The hub keeps the 50 newest reports it wrote and deletes older ones when it saves a new one. Files with other names are left alone. It logs "KIND report from tablet NAME saved to PATH (N bytes)", for example "speed report from tablet NAME saved to PATH (N bytes)".
- The hub answers on the same connection with {"t":"report_saved","kind":"speed","file":"<file name>","path":"<absolute path on the Mac>"}, or with {"t":"report_saved","kind":"speed","error":"<why>"} when the report was too large, its kind was bad or the file could not be written.
- welcome carries "reports":true. A tablet never sends a report to a hub without it.
- A report is not a note change. It is not sent to viewers and does not touch notes, kobodraw.updated or the active note.
- `kobodraw-hub reports` lists the newest 20 reports, newest first, with their time, kind, tablet, size and path. `kobodraw-hub reports -last` prints the newest report text to standard output, and `kobodraw-hub reports -open` opens the configured folder in Finder. These commands read the folder directly and work while the hub is stopped.

### Clips

Select something on the tablet, tap the button with three dots beside the frame and pick Send to computer: the hub saves just that part as two files in the clips folder (-clips, see Run it), to share without photographing the tablet.

- On the stroke connection the tablet sends {"t":"clip","note":"<note id>","req":<number>,"ids":["<element id>", ...]}: the selected elements and the texts inside selected shapes. req is a number the tablet picks; the answer carries it back. The request goes after the changes made before it on the same connection, and the hub applies lines in the order they come, so its copy of the note is current. After a reconnect the tablet sends the open note's snapshot ahead of the request when it has not gone out yet. Ids the note does not hold are skipped, and texts bound to a selected shape come along even when not named; at most 100000 ids.
- The hub writes "<note name> <yyyy-mm-dd hh-mm-ss>.svg" and the same name with .excalidraw, or .excalidraw.md with -obsidian, in the Mac's local time. The note name is cleaned like export names (characters such as / \ : * ? " < > | and control characters become dashes, leading and trailing dots and spaces go, at most 100 characters and short enough that the whole file name fits in 255 bytes, Untitled when nothing is left), so a clip never lands outside the folder. An existing file is never written over: when either name is taken, the clip gets " 2", " 3" and so on before the extension. Files are created new (never through an existing file or link), mode 0644.
- The .excalidraw file is a plain Excalidraw document (type, version, source, elements, appState with a white background, files) holding only the clip's elements, with the pictures they show as data URLs. It has no kobodraw block: clips are for sharing, not notes of the hub. Links to elements outside the clip (boundElements entries, arrow bindings, a text's container) are dropped.
- With -obsidian the document is a .excalidraw.md file in the plugin's layout, written by the same code as a note's Obsidian file. Its properties are excalidraw-plugin, the excalidraw tag and source: kobo-draw. It has no kobodraw-id property, no kobodraw block, no daily note link and no book properties, so the hub never takes it for a note's file. Its pictures are written as image files into the clip-files folder inside the clips folder, named clip-FILE-ID.png or clip-FILE-ID.jpg, and linked from its Embedded Files section as [[clip-FILE-ID.png]]. The clip- prefix keeps these names apart from the exporter's copies in kobodraw-files, so a clip's link always finds the clip's own file. The hub never deletes these files and never lists them in kobodraw-files/.kobodraw-files.json, so they stay with the clips. A file of that name that is already there is never written over: when it holds the same bytes the clip links it, otherwise the clip leaves that picture out. Obsidian finds a picture by its file name anywhere in the vault, so a clips folder outside the vault (set with -clips) shows the drawing without its pictures. The SVG always carries its pictures inside.
- Clips saved before you turned -obsidian on stay as they are: the replacement at start is for note exports only.
- The .svg is the hub's simple SVG picture of only those elements, on a white background, cropped to them with a 20 unit margin. It draws fills (every fill style as a solid fill), dashed and dotted outlines and opacity; sloppiness and round edges are not drawn. A turned element (Excalidraw's angle) is drawn turned the way Excalidraw turns it, around the middle of its box, for a stroke, line or arrow the middle of its points, and the crop takes the turned element; the GET /api/notes/NOTE-ID.svg preview does the same. Up to 0.12.5 turned elements showed upright. A picture whose bytes the hub does not have yet shows as a grey frame.
- The hub answers on the same connection with {"t":"clip_saved","note":"<note id>","req":<number>,"file":"<name>.svg","excalidraw":"<name>.excalidraw","dir":"<clips folder>"} (with -obsidian, excalidraw is "<name>.excalidraw.md"), or {"t":"clip_saved","note":"<note id>","req":<number>,"error":"<why>"} when the note is not on the Mac, none of the ids is in it, or the files could not be written. Viewers get the same clip_saved line when a clip was saved; the Hammerspoon Spoon shows an alert with the name.
- welcome carries "clips":true. A tablet tells the user at once that a hub without it is too old, and never sends it a clip. A hub from before clips ignores the line (unknown kinds are skipped, the connection stays open).
- A clip is not a note change. It touches no note, kobodraw.updated or the active note. The hub logs "clip of N elements of NOTE saved to PATH and PATH".

### Discovery

The tablet broadcasts a find request to the tablet port number over UDP, to 255.255.255.255, three times within 2 seconds. Each hub answers the sender with one datagram:

```
{"t":"kobodraw_find","v":1,"n":"0123456789abcdef"}
{"t":"kobodraw_hub","v":1,"n":"0123456789abcdef","fp":"<64 hex>","name":"Desk Mac","port":8788,"pair":false}
```

- v is the version of these two messages, 1. n is a nonce of 8 to 64 hex characters that the answer carries back, so the tablet can drop answers to other requests.
- fp is the SHA-256 of the hub's certificate as 64 lowercase hex characters, the form the tablet pins. name is the Mac's name as the tablet shows it for a paired Mac (printable characters, at most 64). port is the TCP port tablets connect to; the tablet does not use it and drops an answer whose source port is not the port it searched on. pair is true while pairing is open on the Mac (armed, and not closed after failed tries).
- The hub answers nothing else: a datagram over 256 bytes, one that is not a JSON object, another t or v, a bad nonce, or one from a source port below 1024 (where reflected floods aim) or from IPv6. Nothing is logged for those.
- The answer is at most 512 bytes. The hub sends at most 36 answers to one address and 200 in all per 10 seconds, so it cannot be used to flood anyone with datagrams sent in their name. A tablet's search sends 3 requests, and a tablet that lost its Mac searches again after failed connections, so one address gets room for several searches. The first answer to an address in each 10 seconds is logged as "discovery: answered ADDRESS", and the first answer in each 10 seconds that cannot be sent is logged with the error.

### Books

A note the tablet wrote in a book names it in its kobodraw block:

```json
"kobodraw": {"format": 2, "id": "...", "created": 1765185240, "updated": 1765188120, "device": "...",
  "book": {"title": "Dune Messiah", "authors": ["Frank Herbert"], "file": "/mnt/onboard/Books/Dune Messiah.epub", "id": "b-42", "link": "https://example.org/dune-messiah"}}
```

- title is a string, authors a list of strings, file the path of the book on the tablet, id an optional stable id of the book file, link an optional web link the book names itself by. The hub writes authors as [] when there are none and leaves out file, id and link when they are empty.
- The book is read leniently, so a note is never refused for it: a book that is not an object, or that has neither a title nor a file, is no book; fields of the wrong type are left out; authors may be a single string, and {} (an empty Lua table) counts as no authors. Strings are trimmed and cut to 300 characters for the title, 200 for an author, 1024 for file and 256 for id; at most 16 authors are kept. A link is trimmed and kept only when it starts with http:// or https://, has no white space and is at most 2048 bytes long.
- The book is part of the block like the rest: a snapshot that is newer than the hub's copy sets it, also to no book; an older one does not. It is stored, in the .excalidraw export and in the Obsidian file's scene, and gives the Obsidian file its book, author and link properties and book link.
- A page note, the notes of one page of a book with fixed pages (a PDF, say), also has a page block next to book: "page": {"n": 41, "w": 1264, "h": 1788, "of": 312}. n is the page number from 1, w and h the size of the page in note units (the page lies at x 0..w, y 0..h of the note), of the number of pages of the book (optional). Numbers may come as 41.0. A page of a book that flows its text adds "layout" (the layout it was laid out with) and, once the tablet made the picture of the page, "picture": the file id of that picture, whose bytes go with the note's pictures though no element shows it (see Book canvases), or, for a page that shows nothing but text, "lines": [{"x", "y", "w", "h", "text"}, ...], its lines from top to bottom in page units (x, y the top left of the line's box, w from its first word to the end of its last, h with the line spacing; at most 200 lines of 1 to 1000 bytes, no number beyond 100000; a line that breaks a rule is left out), and, once the tablet found it, "anchor": {"from", "to", "text", "chapter"}, where the page is in the book's text (the crengine xpointer of its start, that of the next page's start, the page's text between them, at most 4096 bytes, and its chapter, at most 300 bytes; to and text are left out on the last page). Like the picture, the anchor is the tablet's alone: an older copy from the tablet still brings it to the hub's newer one (Note.Merge), and none takes it away. The lines stay also when a newer copy of the same page comes with neither lines nor a picture, from a tablet that does not know them. "reached" names the ink of the book's own notes that reached onto the page on the tablet, as the canvas names it (note id, underscore, element id), with a space between two, at most 4096 bytes. A block without a page number from 1 or without a positive size is no page block, and the note is an ordinary note; a broken of, layout or picture is left out, as is an anchor without an xpointer from (one starting with "/", at most 1024 bytes); a longer text or chapter is cut short. The block is stored and written back as it is.
- The notes of one book are those with the same book id, or the same file when they have no id (else the same title). Its own notes (a book and no page block) and its page notes make up the book's canvas (see Book canvases). In it each element of a note gets the note's id and an underscore in front of its id, its groups and its references (20261217-100000-ab12_f12), so the ids stay unique and say whose each element is, whatever the layout; page elements are page_41 (page_c1_41 in the first column of an earlier layout), their labels label_41, the label of an earlier layout layout_1. Up to 0.14.0 book.8 the page number and the note's place were in front instead (41_0_f12, s0_f12 for an own note).
- Elements may point into the book through customData, for example customData.kobodraw_ref, and in a page note of a book that flows its text customData.kobodraw_at: the word the element was drawn at (crengine's xpointers and the word's box on the page), by which the tablet finds its place after a font change. The hub reads neither. It keeps customData as the tablet sent it, in every element type, through snapshots, merges, storage and exports. Only spaces may change.
