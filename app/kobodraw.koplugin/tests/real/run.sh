#!/bin/sh
# Page notes against a real KOReader build, no fakes: the page render
# against real MuPDF (render.lua), then the plugin in the real reader,
# headless (reader.lua, with drive.lua), then with all pages in one
# column (column.lua) on the test PDF render.lua writes and on Alice.pdf,
# then a flowing book (flowing.lua) on the EPUB make_epub.lua writes,
# then the Draw menu in the real top menu (menu.lua) on the PDF and the
# EPUB, then the Highlighter (highlight.lua) on the EPUB, Alice.pdf and a
# scan, then taps on KOReader dialogs not painted yet (taps.lua) on the
# EPUB and Alice.pdf, then one note per book (book.lua) on both, then
# changes from the hub to a book's notes (book_sync.lua) on both.
# Not part of tests/run.lua. Downloads nothing.
#
#   app/kobodraw.koplugin/tests/real/run.sh <KOReader build folder> [out folder]
#
# The build folder holds reader.lua, luajit and libs/: an official Linux
# build of KOReader 2026.07 or newer for this machine's CPU
# (koreader-linux-<arch>-*.tar.xz from github.com/koreader/koreader
# releases, extracted; the folder is lib/koreader inside it). The test
# PDFs come from vendor/koreader. Screenshots, renders and logs go to the
# out folder (a new temporary folder by default). Prints one line per
# check and PASS or FAIL at the end; exits non zero on any failure.
set -u
build=${1:?usage: run.sh <KOReader build folder> [out folder]}
build=$(cd "$build" && pwd) || exit 2
[ -x "$build/luajit" ] && [ -f "$build/reader.lua" ] || { echo "no KOReader build in $build"; exit 2; }
plugin=$(cd "$(dirname "$0")/../.." && pwd)
alice="$plugin/../../vendor/koreader/base/spec/unit/data/Alice.pdf"
[ -f "$alice" ] || { echo "vendor/koreader is missing (the test PDFs are in it)"; exit 2; }
out=${2:-$(mktemp -d)}
mkdir -p "$out" && out=$(cd "$out" && pwd)

# A KOReader home of its own: the plugin linked in, and a user patch that
# loads the driver ($KOBODRAW_REAL_DRIVER) once the UI runs.
make_home() {
    rm -rf "$1" && mkdir -p "$1/plugins" "$1/patches"
    ln -s "$plugin" "$1/plugins/kobodraw.koplugin"
    printf 'dofile(os.getenv("KOBODRAW_REAL_DRIVER"))\n' > "$1/patches/2-kobodraw-real.lua"
}
home="$out/home"
make_home "$home"
cp "$alice" "$out/Alice.pdf"
rm -rf "$out/test.epub" "$out/test.sdr" "$out"/hl-* "$out"/taps-* "$out"/book-* "$out"/book.*
"$build/luajit" "$plugin/tests/real/make_epub.lua" "$out/test.epub" || exit 2
# Copies for the Highlighter, which runs in a KOReader home of its own.
cp "$out/test.epub" "$out/hl-book.epub"
cp "$alice" "$out/hl-alice.pdf"
cp "$(dirname "$alice")/2col.jbig2.pdf" "$out/hl-scan.pdf"
# And for the taps, which make highlights too.
cp "$out/test.epub" "$out/taps-book.epub"
cp "$alice" "$out/taps-alice.pdf"
# And for one note per book.
cp "$out/test.epub" "$out/book.epub"
cp "$alice" "$out/book-alice.pdf"

# The Libra Colour's screen: its size and dpi (the gesture thresholds scale with it).
export KO_HOME="$home" SDL_VIDEO_DRIVER=dummy EMULATE_READER_W=1264 EMULATE_READER_H=1680 EMULATE_READER_DPI=300
export KOBODRAW_REAL="$plugin" KOBODRAW_REAL_OUT="$out"
cd "$build" || exit 2
status=0
show='^  (ok|FAIL)|^       |passed, |DRIVER ERROR'

echo "== the page render against real MuPDF"
timeout 600 ./luajit "$plugin/tests/real/render.lua" "$plugin" "$out" > "$out/render.log" 2>&1 || status=1
grep -E "$show" "$out/render.log"
grep -q 'passed, 0 failed' "$out/render.log" || sed -n '/passed, /,$p' "$out/render.log"

# The real reader on a book with a driver: reader <driver> <book> <log name> <title>.
reader() {
    echo "== $4"
    KOBODRAW_REAL_DRIVER="$plugin/tests/real/$1" timeout 300 ./luajit reader.lua "$out/$2" > "$out/$3.log" 2>&1 || status=1
    grep -E "$show" "$out/$3.log"
    grep -q 'passed, 0 failed' "$out/$3.log" || { status=1; sed -n '/passed, /,$p' "$out/$3.log"; }
}
reader reader.lua Alice.pdf reader "the plugin in the real reader, headless, one page at a time"
reader column.lua test.pdf column-mixed "all pages in one column, the mixed-size test PDF"
reader column.lua Alice.pdf column-alice "all pages in one column, Alice.pdf"
reader flowing.lua test.epub flowing "a flowing book, test.epub"
reader menu.lua Alice.pdf menu "the Draw menu in the real TouchMenu, upright and sideways"
export KOBODRAW_MENU=epub
reader menu.lua test.epub menu-epub "the Draw menu on test.epub, and Draw on this page in scroll mode"
unset KOBODRAW_MENU
# The Highlighter in a KOReader home of its own: its books are copies of
# the ones above, which the notes made above would match.
make_home "$out/home-hl"
export KO_HOME="$out/home-hl"
export KOBODRAW_HL=epub
reader highlight.lua hl-book.epub highlight-epub "the Highlighter on test.epub"
export KOBODRAW_HL=pdf
reader highlight.lua hl-alice.pdf highlight-pdf "the Highlighter on Alice.pdf"
export KOBODRAW_HL=scan
reader highlight.lua hl-scan.pdf highlight-scan "the Highlighter on a scan without text (2col.jbig2.pdf from vendor/koreader)"
make_home "$out/home-taps"
export KO_HOME="$out/home-taps"
reader taps.lua taps-book.epub taps-epub "taps on KOReader dialogs not painted yet, test.epub"
reader taps.lua taps-alice.pdf taps-pdf "taps on KOReader dialogs not painted yet, Alice.pdf"
# One note per book in a KOReader home of its own, on copies of the books.
make_home "$out/home-book"
export KO_HOME="$out/home-book"
reader book.lua book-alice.pdf book-pdf "one note per book, Alice.pdf"
reader book.lua book.epub book-epub "one note per book, test.epub"
# Changes from the hub in a home of its own, so no note of book.lua counts.
make_home "$out/home-book-sync"
export KO_HOME="$out/home-book-sync"
reader book_sync.lua book-alice.pdf book-sync-pdf "changes from the hub to a book's notes, Alice.pdf"
reader book_sync.lua book.epub book-sync-epub "changes from the hub to a book's notes, test.epub"

echo "logs and screenshots: $out"
[ $status -eq 0 ] && echo PASS || echo FAIL
exit $status
