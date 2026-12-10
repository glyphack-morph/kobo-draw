# Pictures of the picture speed test

Makes the pictures the picture speed test measures, in
app/kobodraw.koplugin/benchmark-pictures. They ship with the plugin, so the
tablet and the simulator (tests/bench_pictures.lua) decode the very same
bytes. This folder is outside the plugin and does not ship.

    python3 make.py          # render, encode, write into the plugin, check
    python3 make.py --check  # only list the files and check the total

Needs Python 3 with Pillow and numpy, and the `browser` tool (Chrome driven
by Patchright) on the PATH; nothing else is installed.

| File | Size | Type | What |
| --- | --- | --- | --- |
| text-editor.png | 1280 x 326 | PNG RGB | a light editor with a Markdown note, YAML front matter and three squiggly underlines, a Retina capture of an area (2x) |
| code-editor.png | 1280 x 800 | PNG RGB | a dark code editor with images.lua, file tree, tabs and minimap (1x) |
| terminal.png | 1280 x 800 | PNG RGB | a dark terminal with coloured test output and git log (2x) |
| docs-page.png | 1440 x 900 | PNG RGB | a documentation site with the Pictures part of app/README.md (1x) |
| mac-screen.png | 2560 x 1600 | PNG RGB | a whole Mac screen: gradient wallpaper, menu bar, code editor, browser, terminal, dock (2x) |
| mac-screen-16in.png | 3456 x 2234 | PNG RGB | a 16 inch MacBook Pro screen: the hub's live page with handwriting, the notes list, a terminal, dock; plain wallpaper (2x) |
| window-shadow.png | 1600 x 1100 | PNG RGBA | one window with its shadow on a see-through background, as macOS saves a window (2x) |
| photo.jpg | 1600 x 1200 | JPEG | a photo-like landscape made from noise (photo.py), quality 85 |
| web-page.jpg | 1440 x 900 | JPEG | the documentation site with the Reports part of server/README.md, quality 85 |

How:

- pages/ holds one HTML page per screenshot, with shared style.css and
  widgets.js (syntax colouring, editors, terminal, documentation page, Mac
  windows, menu bar, dock, handwriting) and content.js (the text: excerpts
  copied from this repository and text written for these pictures).
  Everything in the pixels is drawn there or comes from this repository; no
  images, logos or web fonts. Fonts are DejaVu Sans Mono and Noto Sans.
- render.mjs shows each page in Chrome at its size and device pixel ratio
  and saves a PNG; the window with the shadow has a see-through background.
- photo.py makes the photo: sky, clouds, hills in the haze, trees, grass,
  a slight blur, darker corners and sensor grain.
- make.py encodes them with Pillow (PNG at zlib's best compression in the
  colour type above, 144 dpi for the 2x ones; JPEG quality 85, 4:2:0) and
  checks that all of them stay within 4 MB together. The larger capture has
  a plain wallpaper: a dithered gradient behind it would double its size.

The file list is also in PictureBench.PICTURES (picturebench.lua), which
names each picture in the report; tests/test_picturebench.lua checks that
every file is listed, readable and within the cap. Chrome's text rendering
differs a little between machines, so a new run can change the bytes; the
pictures in the plugin are the ones every report measures.
