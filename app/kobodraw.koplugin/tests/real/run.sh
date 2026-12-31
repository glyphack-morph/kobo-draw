#!/bin/sh
# Page notes against a real KOReader build, no fakes: the page render
# against real MuPDF (render.lua), then the plugin in the real reader,
# headless (reader.lua, with drive.lua), then with all pages in one
# column (column.lua) on the test PDF render.lua writes and on Alice.pdf,
# then a flowing book (flowing.lua) on the EPUB make_epub.lua writes,
# and the canvas from scroll mode (scroll.lua) on a copy of it,
# then the Draw menu in the real top menu (menu.lua) on the PDF and the
# EPUB, then the Highlighter (highlight.lua) on the EPUB, Alice.pdf and a
# scan, then taps on KOReader dialogs not painted yet (taps.lua) on the
# EPUB and Alice.pdf, then the pages with highlights (highlight_pages.lua)
# on both, then the pen writing on the page (page_ink.lua) on both, then
# that ink through a font change (reflow.lua) on the EPUB, ink on a footnote at the foot of a page (footnote.lua), then one note per book (book.lua) on both, then changes from the hub to a
# book's notes (book_sync.lua) on both, then the Places list above a note
# (places.lua) on Alice.pdf, then the sync with a real hub (hub.lua), built
# from server/ with Go (from mise when mise is there), and the pages of the
# EPUB whole in that hub's file while the canvas is open (page_whole.lua).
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
#
# The launches run in five chains side by side, one for each set of
# KOReader homes and books (see chain_home and below): about 4 minutes
# instead of 9, with up to about 1 GB of memory held. The output is the
# same either way. KOBODRAW_REAL_JOBS=1 runs the chains one after the
# other, for comparing or on a computer with little memory.
# KOBODRAW_REAL_CHAINS names the chains to run, all by default: "home hl
# taps book hub".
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
    cat > "$1/patches/2-kobodraw-real.lua" <<'LUA'
local ok, err = pcall(dofile, os.getenv("KOBODRAW_REAL_DRIVER"))
if not ok then
    io.stderr:write("DRIVER LOAD ERROR ", tostring(err), "\n")
    io.stderr:flush()
    os.exit(2)
end
LUA
}
cp "$alice" "$out/Alice.pdf"
rm -rf "$out/test.epub" "$out/test.sdr" "$out"/hl-* "$out"/hlp-* "$out"/taps-* "$out"/ink-* "$out"/reflow* "$out"/book-* "$out"/book.* "$out"/whole.* "$out"/scroll.*
"$build/luajit" "$plugin/tests/real/make_epub.lua" "$out/test.epub" || exit 2
# Copies for the Highlighter, which runs in a KOReader home of its own.
cp "$out/test.epub" "$out/hl-book.epub"
cp "$alice" "$out/hl-alice.pdf"
cp "$(dirname "$alice")/2col.jbig2.pdf" "$out/hl-scan.pdf"
# And for the taps, which make highlights too.
cp "$out/test.epub" "$out/taps-book.epub"
cp "$alice" "$out/taps-alice.pdf"
# And for the pages with highlights.
cp "$out/test.epub" "$out/hlp-book.epub"
cp "$alice" "$out/hlp-alice.pdf"
# And for the pen on the page.
# This EPUB names a web link among its identifiers (book.lua, web_link).
"$build/luajit" "$plugin/tests/real/make_epub.lua" "$out/ink-book.epub" \
    '<dc:identifier>someapp:https://example.org/a?b=1&amp;c=2</dc:identifier><dc:identifier>urn:isbn:123</dc:identifier>' || exit 2
cp "$alice" "$out/ink-alice.pdf"
# And for that ink through a font change.
# with a wide margin of the book's own.
"$build/luajit" "$plugin/tests/real/make_epub.lua" "$out/reflow.epub" "" "body { margin: 0 2em; }" || exit 2
# And with the footnote shown at the foot of its page.
"$build/luajit" "$plugin/tests/real/make_epub.lua" "$out/reflow-foot.epub" "" "aside { -cr-hint: footnote-inpage; }" || exit 2
# And for pages written on with the hub connected.
cp "$out/test.epub" "$out/whole.epub"
# And for scroll mode.
cp "$out/test.epub" "$out/scroll.epub"
# And for one note per book.
cp "$out/test.epub" "$out/book.epub"
cp "$alice" "$out/book-alice.pdf"

# The Libra Colour's screen: its size and dpi (the gesture thresholds scale with it).
export SDL_VIDEO_DRIVER=dummy EMULATE_READER_W=1264 EMULATE_READER_H=1680 EMULATE_READER_DPI=300
export KOBODRAW_REAL="$plugin" KOBODRAW_REAL_OUT="$out"
cd "$build" || exit 2
show='^  (ok|FAIL)|^       |passed, |DRIVER ERROR'
launch_timeout=300
[ "${KOBODRAW_REAL_CLOCK:-}" = skip ] && launch_timeout=120

# The real reader on a book with a driver: reader <driver> <book> <log name> <title>.
reader() {
    echo "== $4"
    KOBODRAW_REAL_DRIVER="$plugin/tests/real/$1" timeout "$launch_timeout" ./luajit reader.lua "$out/$2" > "$out/$3.log" 2>&1 || status=1
    grep -E "$show" "$out/$3.log"
    grep -q 'passed, 0 failed' "$out/$3.log" || { status=1; sed -n '/passed, /,$p' "$out/$3.log"; }
}

# The launches in chains: a chain writes only to its own KOReader homes
# and its own books, so chains can run side by side; inside a chain each
# launch sees what the ones before it left, in this order.
chain_home() {
    make_home "$out/home"
    export KO_HOME="$out/home"
    echo "== the page render against real MuPDF"
    timeout 600 ./luajit "$plugin/tests/real/render.lua" "$plugin" "$out" > "$out/render.log" 2>&1 || status=1
    grep -E "$show" "$out/render.log"
    grep -q 'passed, 0 failed' "$out/render.log" || sed -n '/passed, /,$p' "$out/render.log"
    reader reader.lua Alice.pdf reader "the plugin in the real reader, headless, one page at a time"
    reader column.lua test.pdf column-mixed "all pages in one column, the mixed-size test PDF"
    reader column.lua Alice.pdf column-alice "all pages in one column, Alice.pdf"
    reader flowing.lua test.epub flowing "a flowing book, test.epub"
    reader menu.lua Alice.pdf menu "the Draw menu in the real TouchMenu, upright and sideways"
    export KOBODRAW_MENU=epub
    reader menu.lua test.epub menu-epub "the Draw menu on test.epub, and Draw on this page with two pages side by side"
}
# The Highlighter in a KOReader home of its own: its books are copies of
# the ones above, which the notes made above would match.
chain_hl() {
    make_home "$out/home-hl"
    export KO_HOME="$out/home-hl"
    export KOBODRAW_HL=epub
    reader highlight.lua hl-book.epub highlight-epub "the Highlighter on test.epub"
    export KOBODRAW_HL=pdf
    reader highlight.lua hl-alice.pdf highlight-pdf "the Highlighter on Alice.pdf"
    export KOBODRAW_HL=scan
    reader highlight.lua hl-scan.pdf highlight-scan "the Highlighter on a scan without text (2col.jbig2.pdf from vendor/koreader)"
    make_home "$out/home-scroll"
    export KO_HOME="$out/home-scroll"
    reader scroll.lua scroll.epub scroll "the page canvas from scroll mode, test.epub"
}
chain_taps() {
    make_home "$out/home-taps"
    export KO_HOME="$out/home-taps"
    reader taps.lua taps-book.epub taps-epub "taps on KOReader dialogs not painted yet, test.epub"
    reader taps.lua taps-alice.pdf taps-pdf "taps on KOReader dialogs not painted yet, Alice.pdf"
    make_home "$out/home-hlp"
    export KO_HOME="$out/home-hlp"
    export KOBODRAW_HLP=epub
    reader highlight_pages.lua hlp-book.epub highlight-pages-epub "the pages with highlights on test.epub"
    export KOBODRAW_HLP=pdf
    reader highlight_pages.lua hlp-alice.pdf highlight-pages-pdf "the pages with highlights on Alice.pdf"
    # Pen writes on the page with its default (on): a home of its own,
    # since the drivers above turn it off (drive.lua, D.run).
    make_home "$out/home-ink"
    export KO_HOME="$out/home-ink"
    export KOBODRAW_INK=pdf
    reader page_ink.lua ink-alice.pdf ink-pdf "the pen writes on the page, Alice.pdf"
    export KOBODRAW_INK=epub
    reader page_ink.lua ink-book.epub ink-epub "the pen writes on the page, test.epub"
    make_home "$out/home-reflow"
    export KO_HOME="$out/home-reflow"
    reader reflow.lua reflow.epub reflow "ink follows its words through a font change, test.epub"
    reader footnote.lua reflow-foot.epub footnote "ink on a footnote at the foot of the page, test.epub"
}
# One note per book in a KOReader home of its own, on copies of the books.
# Then changes from the hub in a home of its own, so no note of book.lua
# counts; on the same copies, so in the same chain.
chain_book() {
    make_home "$out/home-book"
    export KO_HOME="$out/home-book"
    reader book.lua book-alice.pdf book-pdf "one note per book, Alice.pdf"
    reader book.lua book.epub book-epub "one note per book, test.epub"
    make_home "$out/home-book-sync"
    export KO_HOME="$out/home-book-sync"
    reader book_sync.lua book-alice.pdf book-sync-pdf "changes from the hub to a book's notes, Alice.pdf"
    reader book_sync.lua book.epub book-sync-epub "changes from the hub to a book's notes, test.epub"
    make_home "$out/home-places"
    export KO_HOME="$out/home-places"
    reader places.lua book-alice.pdf places "the Places list above a note, Alice.pdf"
}

# The plugin and a real hub on ports of its own, paired through fakedevice
# (hub.lua). The hub goes with the chain, however that ends.
chain_hub() {
    echo "== the hub: built from server/, started and paired"
    mx=
    command -v mise > /dev/null && mx="mise exec --"
    (cd "$plugin/../../server" && $mx go build -o "$out/bin/" ./cmd/kobodraw-hub ./cmd/fakedevice) || { echo "  FAIL the hub does not build (it needs Go)"; status=1; return; }
    hub="$out/hub"
    rm -rf "$hub" && mkdir -p "$hub/data" "$hub/export"
    hub_pid=
    trap 'kill $hub_pid $pair_pid 2> /dev/null; wait' EXIT
    pair_pid=
    start_hub && pair_hub || { echo "  FAIL no paired hub, see $hub"; tail -n 5 "$hub"/*.log; status=1; return; }
    export KOBODRAW_HUB_STATE="$hub/pairing.json" KOBODRAW_HUB_URL="http://127.0.0.1:$port"
    export KOBODRAW_HUB_DATA="$hub/data" KOBODRAW_HUB_EXPORT="$hub/export"
    make_home "$out/home-hub"
    export KO_HOME="$out/home-hub"
    reader hub.lua Alice.pdf hub "the sync with a real hub"
    make_home "$out/home-whole"
    export KO_HOME="$out/home-whole"
    reader page_whole.lua whole.epub page-whole "pages scrolled to and written on, whole on the Mac with the canvas open, test.epub"
}
# Starts the hub on two ports next to each other that are free.
start_hub() {
    port=$((20000 + $$ % 20000))
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        port=$((port + 2))
        "$out/bin/kobodraw-hub" -data "$hub/data" -http "127.0.0.1:$port" -tcp "127.0.0.1:$((port + 1))" \
            -export "$hub/export" -no-discovery > "$hub/hub.log" 2>&1 &
        hub_pid=$!
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            sleep 0.5
            kill -0 $hub_pid 2> /dev/null || break
            "$out/bin/kobodraw-hub" status -data "$hub/data" -http "127.0.0.1:$port" > /dev/null 2>&1 && return 0
        done
        kill $hub_pid 2> /dev/null
    done
    return 1
}
# Pairs as the owner does: opens pairing on the hub, asks from the
# (fake) tablet, types its code on the hub.
pair_hub() {
    mkfifo "$hub/code"
    "$out/bin/kobodraw-hub" pair -data "$hub/data" -http "127.0.0.1:$port" < "$hub/code" > "$hub/pair.log" 2>&1 &
    pair_pid=$!
    exec 9> "$hub/code"
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        grep -qs 'Pairing is open' "$hub/pair.log" && break
        sleep 0.5
    done
    timeout 30 "$out/bin/fakedevice" -pair -addr "127.0.0.1:$((port + 1))" -state "$hub/pairing.json" > "$hub/fakedevice.log" 2>&1 &
    device_pid=$!
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        code=$(sed -n 's/^Pairing code: //p' "$hub/fakedevice.log" 2> /dev/null)
        [ -n "$code" ] && break
        sleep 0.5
    done
    echo "$code" >&9
    exec 9>&-
    wait $device_pid
}

# A chain in a subshell of its own, so its exports stay in it; its exit
# status is its own. With KOBODRAW_REAL_JOBS=1 the chains run one after
# the other, otherwise side by side: the first prints as it goes, the
# others' lines are held and printed in order once it is done.
chain() { (status=0; chain_$1; exit $status); }
status=0
chains=${KOBODRAW_REAL_CHAINS:-home hl taps book hub}
if [ "${KOBODRAW_REAL_JOBS:-}" = 1 ]; then
    for c in $chains; do chain $c || status=1; done
else
    held=$(mktemp -d)
    first=${chains%% *}
    others=${chains#"$first"}
    set --
    for c in $others; do
        chain $c > "$held/$c" &
        set -- "$@" $!
    done
    chain $first || status=1
    for c in $others; do
        wait "$1" || status=1
        shift
        cat "$held/$c"
    done
    rm -rf "$held"
fi

echo "logs and screenshots: $out"
[ $status -eq 0 ] && echo PASS || echo FAIL
exit $status
