#!/usr/bin/env bash
# Compare checks and notes from the fast and full-wait real harnesses.
set -u
norm() {
    grep -E '^  (ok|FAIL)|^       ' "$1" | grep -v 'idle time skipped' | sed -E \
        -e 's#/tmp/[^ ]*/([^/ ]*\.png)#OUT/\1#g' \
        -e 's/[0-9]+\.[0-9]+ ms/X ms/g' \
        -e 's/[0-9]+ ms/X ms/g' \
        -e 's/[0-9]+ bytes for/B bytes for/g' \
        -e 's/zones in order: .*/zones in order: Z/' \
        -e 's/; time [0-9]+ ; pen rule saw ([0-9]+) [0-9]+ [0-9]+/; time T ; pen rule saw \1 T T/' \
        -e 's/median X ms of 5 \([0-9.]+ to [0-9.]+\)/median X/g' \
        -e 's/datetime [0-9-]+ [0-9:]+/datetime D/g' \
        -e 's/\([0-9.]+ to [0-9.]+\)/(R)/g' \
        -e 's/table: 0x[0-9a-f]+/table/g' \
        -e 's/page 1: [0-9.]+ without, [0-9.]+ with/page 1: X/'
}
total=0
lines=0
for name in reader column-mixed column-alice flowing menu menu-epub highlight-epub highlight-pdf highlight-scan taps-epub taps-pdf highlight-pages-epub highlight-pages-pdf ink-pdf ink-epub book-pdf book-epub; do
    if [ ! -f "$1/$name.log" ] || [ ! -f "$2/$name.log" ]; then
        echo "$name: missing log"
        total=$((total + 1))
        continue
    fi
    a=$(norm "$1/$name.log")
    b=$(norm "$2/$name.log")
    count=$(diff -u <(printf '%s\n' "$a") <(printf '%s\n' "$b") 2>/dev/null | grep -Ec '^[+-][^+-]' || true)
    lines=$((lines + $(printf '%s\n' "$a" | wc -l)))
    total=$((total + count))
    [ "$count" -eq 0 ] || echo "$name: $count lines differ"
done
echo "$(basename "$1") vs $(basename "$2"): $total differing lines of $lines check and note lines"
[ "$total" -eq 0 ]
