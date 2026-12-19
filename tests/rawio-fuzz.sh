#!/bin/bash
# Build and run the fuzz test for the raw-device layer (see rawio-fuzz.c) on a
# scratch RAM disk. Needs the ntfs-3g tree that ./build.sh leaves in .build/.
#
#   tests/rawio-fuzz.sh [seeds] [rounds]        default: 8 seeds, 400 rounds each
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(ls -d "$HERE"/../.build/src/ntfs-3g-*/ 2>/dev/null | head -1)"
[ -n "$SRC" ] && [ -f "$SRC/libntfs-3g/.libs/libntfs-3g.a" ] || { echo "Run ./build.sh first." >&2; exit 1; }
OUT="$(mktemp -d)"
DEV=""
cleanup() { [ -n "$DEV" ] && hdiutil detach "$DEV" >/dev/null 2>&1; rm -rf "$OUT"; }
trap cleanup EXIT

# unix_io.c is compiled into the test itself so the sanitizers can see it.
FLAGS=(-I"$SRC" -I"$SRC/include/ntfs-3g" -DHAVE_CONFIG_H -g -O1)
for san in none thread address; do
    extra=(); [ $san = none ] || extra=(-fsanitize=$san)
    cc "${FLAGS[@]}" ${extra[@]+"${extra[@]}"} "$HERE/rawio-fuzz.c" "$SRC/libntfs-3g/unix_io.c" \
        "$SRC/libntfs-3g/.libs/libntfs-3g.a" -o "$OUT/fuzz.$san" 2>/dev/null
done

DEV="$(hdiutil attach -nomount ram://196608 2>/dev/null | awk '{print $1}')"     # 96 MB
[ -n "$DEV" ] || { echo "Could not create a RAM disk." >&2; exit 1; }
seeds="${1:-8}"; rounds="${2:-400}"; fail=0
for seed in $(seq 1 "$seeds"); do "$OUT/fuzz.none" "$DEV" "$seed" "$rounds" || fail=1; done
echo "thread sanitizer:";  "$OUT/fuzz.thread"  "$DEV" 101 $((rounds / 4)) 2>&1 | grep -E '^ok|FAILED|ThreadSanitizer' || fail=1
echo "address sanitizer:"; "$OUT/fuzz.address" "$DEV" 102 $((rounds / 4)) 2>&1 | grep -E '^ok|FAILED|AddressSanitizer' || fail=1
[ $fail = 0 ] && echo "All passed." || { echo "FAILED" >&2; exit 1; }
