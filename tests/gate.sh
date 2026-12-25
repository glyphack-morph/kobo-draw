#!/bin/sh
# Every test of the project in one go, as before a release: the plugin's
# unit and smoke tests, the hub (gofmt, go vet, go test) and the Spoon's
# tests one after the other, and beside them the real KOReader harness
# (app/kobodraw.koplugin/tests/real/run.sh) for each build given, all
# builds at once. The CPU work stays in a row on purpose: the harness
# mostly waits, and a hub test is known to fail under heavy CPU load.
# It takes as long as the longer side: about 5 minutes for the CPU work
# today, about 4 for the harness, which holds about 1 GB per build.
#
#   tests/gate.sh [--release] [--out <folder>] [<KOReader build folder> ...]
#
# Each suite's full output goes to <name>.log in the out folder (a new
# temporary folder by default), the harness's screenshots to real-<n>/.
# Prints one line per suite with PASS or FAIL and its seconds, what
# failed under a suite that failed, then PASS or FAIL; exits non zero on
# any failure. Go comes from mise when mise is there (mise.toml pins it).
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
release=0
if [ "${1:-}" = --release ]; then release=1; shift; fi
out=
if [ "${1:-}" = --out ]; then
    out=${2:?usage: tests/gate.sh [--out <folder>] [<KOReader build folder> ...]}
    shift 2
fi
out=${out:-$(mktemp -d)}
mkdir -p "$out" && out=$(cd "$out" && pwd) || exit 2
mx=
command -v mise > /dev/null && mx="mise exec --"

# suite <name> <command...>: runs the command in a subshell with its output
# in <name>.log, then writes its exit status and seconds to <name>.status.
suite() {
    name=$1
    shift
    start=$(date +%s)
    ("$@") > "$out/$name.log" 2>&1
    echo "$? $(($(date +%s) - start))" > "$out/$name.status"
}
hub() {
    cd "$root/server" || exit 1
    unformatted=$($mx gofmt -l .) || exit 1
    [ -z "$unformatted" ] || { printf 'gofmt: not formatted: %s\n' $unformatted; exit 1; }
    $mx go vet ./... && $mx go test -count=1 ./...
}
spoon() {
    "$root/hammerspoon/build.sh" && node --test --test-reporter=tap "$root/hammerspoon/tests/spoon.test.js"
}
smoke() {
    if [ "$c_required" = 1 ] && [ -z "${KOBODRAW_LIBBLITBUFFER:-}" ]; then
        echo "KOReader build has no libs/libblitbuffer.so for the C smoke pass"
        return 2
    fi
    luajit "$root/app/kobodraw.koplugin/tests/run.lua" --smoke
}
smoke_lua() {
    unset KOBODRAW_LIBBLITBUFFER
    luajit "$root/app/kobodraw.koplugin/tests/run.lua" --smoke
}
real_fast() { KOBODRAW_REAL_CLOCK=skip sh "$root/app/kobodraw.koplugin/tests/real/run.sh" "$1" "$2"; }
real_wait() { KOBODRAW_REAL_CLOCK=real sh "$root/app/kobodraw.koplugin/tests/real/run.sh" "$1" "$2"; }

# Use the C blitter shipped with the first build for the normal smoke pass.
c_required=0
if [ "$#" -gt 0 ]; then
    c_required=1
    for candidate do
        if [ -f "$candidate/libs/libblitbuffer.so" ]; then
            KOBODRAW_LIBBLITBUFFER="$candidate/libs/libblitbuffer.so"
            export KOBODRAW_LIBBLITBUFFER
            break
        fi
    done
fi

n=0
for build; do
    n=$((n + 1))
    echo "real-$n: the real KOReader harness on $build"
    suite real-$n real_fast "$build" "$out/real-$n" &
done
suite unit luajit "$root/app/kobodraw.koplugin/tests/run.lua"
suite smoke smoke
if [ "$release" = 1 ]; then suite smoke-lua smoke_lua; fi
suite hub hub
suite spoon spoon
wait

# Keep the full-wait comparison separate from the fast runs to stay within
# the memory budget. The builds still run side by side, as in the normal gate.
if [ "$release" = 1 ]; then
    i=0
    for build; do
        i=$((i + 1))
        echo "real-wait-$i: the full-wait KOReader harness on $build"
        suite real-wait-$i real_wait "$build" "$out/real-wait-$i" &
    done
    wait
    i=0
    for build; do
        i=$((i + 1))
        suite compare-$i "$root/tests/cmp_real_notes.sh" "$out/real-$i" "$out/real-wait-$i"
    done
fi

# What a failed suite's log says failed: the Lua runner's failure section,
# the failing Go tests and gofmt's files, the Spoon's failing tests, and the
# harness's launches that failed or never gave a summary with their FAIL
# lines. The log's last lines when none of that is there.
failures() {
    case $1 in
        unit | smoke | smoke-lua) sed -n '/^[0-9]* passed, [0-9]* failed$/,$p' "$out/$1.log" ;;
        hub) grep -E '^(--- FAIL|FAIL|panic:|gofmt:)|\.go:[0-9]+:' "$out/$1.log" ;;
        spoon) grep -E '^not ok|^  error:|error TS' "$out/$1.log" ;;
        real-*) awk '
            function title() { if (t != "") print t; t = "" }
            /^== |^logs and screenshots: / {
                if (t != "" && !summary) { title(); print "  no summary: it crashed, timed out or its driver did not load" }
                t = $0; summary = 0; next
            }
            /^  FAIL|DRIVER ERROR|DRIVER LOAD ERROR/ { title(); print }
            /^[0-9]+ passed, / { if (!summary && !/ 0 failed/) { title(); print } summary = 1 }
            ' "$out/$1.log" ;;
        real-wait-*) awk '
            function title() { if (t != "") print t; t = "" }
            /^== |^logs and screenshots: / { if (t != "" && !summary) { title(); print "  no summary: it crashed, timed out or its driver did not load" }; t = $0; summary = 0; next }
            /^  FAIL|DRIVER ERROR|DRIVER LOAD ERROR/ { title(); print }
            /^[0-9]+ passed, / { if (!summary && !/ 0 failed/) { title(); print }; summary = 1 }
            ' "$out/$1.log" ;;
        compare-*) cat "$out/$1.log" ;;
    esac
}

status=0
[ $n -gt 0 ] || echo "real KOReader harness: not run, no KOReader build given"
i=0
set -- unit smoke hub spoon
[ "$release" = 1 ] && set -- "$@" smoke-lua
while [ $i -lt $n ]; do
    i=$((i + 1)); set -- "$@" real-$i
    if [ "$release" = 1 ]; then set -- "$@" real-wait-$i compare-$i; fi
done
for s; do
    read -r code secs < "$out/$s.status"
    if [ "$code" = 0 ]; then
        echo "$s PASS ${secs}s"
    else
        status=1
        echo "$s FAIL ${secs}s"
        { failures $s | grep . || tail -n 10 "$out/$s.log"; } | head -n 40 | sed 's/^/    /'
    fi
done
echo "logs: $out"
[ $status -eq 0 ] && echo PASS || echo FAIL
exit $status
