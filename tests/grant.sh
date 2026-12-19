#!/bin/bash
# Check the rules of the root helper (libexec/ntfsrw-grant): which volumes it
# hands to the user, which it refuses, and what it takes for a BitLocker volume.
# The helper's own functions are used, on made-up volume descriptions and
# scratch files instead of real devices. Needs no root and changes nothing.
#
#     tests/grant.sh
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d -t ntfsrw-grant)
trap 'rm -rf "$WORK"' EXIT
# shellcheck source=../libexec/ntfsrw-grant
. "$HERE/libexec/ntfsrw-grant"          # defines the functions; does not run main
fail=0

GUID='\073\326\147\111\051\056\330\112\203\231\366\243\071\343\320\001'     # BitLocker's identifier
sector() {   # $1 = file, $2 = the 8 bytes at offset 3, $3 = what to put at byte 424 (optional)
    { printf '\353\130\220%s' "$2"; head -c 501 /dev/zero; } >"$1"
    [ -z "${3:-}" ] || printf "$3" | dd of="$1" bs=1 seek=424 conv=notrunc 2>/dev/null
}
plist() {    # internal  os-internal  system-image  file-system ("" = none)
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
    printf '<key>Internal</key><%s/><key>OSInternalMedia</key><%s/><key>SystemImage</key><%s/>' "$1" "$2" "$3"
    [ -n "$4" ] && printf '<key>FilesystemType</key><string>%s</string>' "$4"
    printf '</dict></plist>\n'
}
expect() {   # allow|refuse  description  plist  node  [bitlocker]
    local want="$1" what="$2" got=allow
    volume_refusal "$3" "$4" "${5:-}" >/dev/null || got=refuse
    if [ "$got" = "$want" ]; then echo "ok    $want: $what"
    else echo "WRONG $got (should $want): $what"; fail=1; fi
}

sector "$WORK/bde" '-FVE-FS-'
sector "$WORK/togo" 'MSWIN4.1' "$GUID"
sector "$WORK/fat" 'MSWIN4.1'
sector "$WORK/ntfs" 'NTFS    '
sector "$WORK/almost" '-FVE-FS '
: >"$WORK/empty"

expect allow  "external NTFS volume"                         "$(plist false false false ntfs)"  "$WORK/ntfs"
expect allow  "external ExFAT volume"                        "$(plist false false false exfat)" "$WORK/ntfs"
expect allow  "external BitLocker volume"                    "$(plist false false false '')"    "$WORK/bde"
expect allow  "external BitLocker To Go volume (seen as FAT)" "$(plist false false false msdos)" "$WORK/togo"
expect refuse "internal NTFS volume"                         "$(plist true false false ntfs)"   "$WORK/ntfs"
expect refuse "NTFS on internal media"                       "$(plist false true false ntfs)"   "$WORK/ntfs"
expect refuse "system image"                                 "$(plist false false true ntfs)"   "$WORK/ntfs"
expect refuse "internal BitLocker volume"                    "$(plist true false false '')"     "$WORK/bde"
expect refuse "external Mac volume"                          "$(plist false false false apfs)"  "$WORK/ntfs"
expect refuse "ordinary external FAT volume"                 "$(plist false false false msdos)" "$WORK/fat"
expect refuse "unrecognised volume that is not BitLocker"    "$(plist false false false '')"    "$WORK/ntfs"
expect refuse "unrecognised volume, signature one byte off"  "$(plist false false false '')"    "$WORK/almost"
expect refuse "unrecognised volume that cannot be read"      "$(plist false false false '')"    "$WORK/empty"
expect refuse "Mac volume that starts like BitLocker"        "$(plist false false false hfs)"   "$WORK/bde"
expect refuse "a description with nothing in it"             ""                                 "$WORK/bde"
expect allow  "probe: external BitLocker volume"             "$(plist false false false '')"    "$WORK/bde"  bitlocker
expect allow  "probe: BitLocker volume seen as ExFAT"        "$(plist false false false exfat)" "$WORK/bde"  bitlocker
expect allow  "probe: BitLocker To Go volume"                "$(plist false false false msdos)" "$WORK/togo" bitlocker
expect refuse "probe: ordinary external ExFAT volume"        "$(plist false false false exfat)" "$WORK/ntfs" bitlocker
expect refuse "probe: ordinary external FAT volume"          "$(plist false false false msdos)" "$WORK/fat"  bitlocker
expect refuse "probe: external NTFS volume"                  "$(plist false false false ntfs)"  "$WORK/ntfs" bitlocker
expect refuse "probe: internal BitLocker volume"             "$(plist true false false '')"     "$WORK/bde"  bitlocker

# real BitLocker volumes, when the samples are at hand: NTFSRW_BDE_SAMPLES="file:offset …"
for s in ${NTFSRW_BDE_SAMPLES:-}; do
    dd if="${s%:*}" of="$WORK/sample" bs=512 skip=$(( ${s##*:} / 512 )) count=1 2>/dev/null
    if is_bitlocker "$WORK/sample"; then echo "ok    recognised: $(basename "${s%:*}")"
    else echo "WRONG not recognised: ${s%:*}"; fail=1; fi
done

# the real thing must refuse to do anything without root
if out=$("$HERE/libexec/ntfsrw-grant" grant disk0s1 2>&1); then echo "WRONG: ran without root"; fail=1
else echo "ok    refuse: run without root ($out)"; fi

[ $fail = 0 ] && echo "All passed." || { echo "FAILED" >&2; exit 1; }
