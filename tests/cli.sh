#!/bin/bash
# Checks of the command line tool that need no root and mount nothing through
# macFUSE: they can be run at any time, next to a drive that is in use.
#
#     tests/cli.sh
#
# Needs ./build.sh to have been run (it uses the tools in .build/stage). With a
# BitLocker sample image it also checks that such a volume is shown as locked
# and that a wrong key is refused:
#     NTFSRW_BDE_SAMPLE="/path/to/image:offset" tests/cli.sh

set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$HERE/.build/stage"
[ -x "$STAGE/mkntfs" ] || { echo "Run ./build.sh first." >&2; exit 1; }

T=$(mktemp -d -t ntfsrw-cli-test)
DEVS=""
cleanup() { for d in $DEVS; do hdiutil detach "$d" >/dev/null 2>&1; done; rm -rf "$T"; }
trap cleanup EXIT

# a private copy of what is installed, and a home folder of its own, so that
# nothing here touches the real state folder, log or settings
P="$T/prefix"
mkdir -p "$P/bin" "$P/libexec" "$P/share/finder" "$P/share/locale" "$T/home/Library/Logs"
cp "$STAGE"/* "$P/bin/"
cp "$HERE/libexec/ntfsrw-grant" "$P/libexec/"
cp "$HERE"/share/finder/*.DS_Store "$P/share/finder/"
"$HERE/tools/make-locale.sh" "$HERE/share/locale/zh-Hans.txt" >"$P/share/locale/zh-Hans.sed"
export NTFSRW_PREFIX="$P" NTFSRW_LANG=en
CLI="$HERE/ntfsrw"
run() { HOME="$T/home" "$CLI" "$@"; }

fails=0
ok()   { printf 'ok    %s\n' "$1"; }
bad()  { printf 'WRONG %s\n' "$1"; [ $# -lt 2 ] || printf '      %s\n' "$2"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }

# ---- every script parses
for s in ntfsrw libexec/ntfsrw-grant install.sh uninstall.sh build.sh build-bde.sh app/build-app.sh \
         app/Resources/install-root.sh tools/*.sh tests/*.sh; do
    bash -n "$HERE/$s" 2>/dev/null || bad "syntax: $s"
done
ok "all scripts parse"

# ---- the basics
check "version" "$(run --version)" "ntfsrw $(sed -n 's/^VERSION=//p' "$CLI")"
run frobnicate >/dev/null 2>&1; check "unknown command: exit code" $? 64
run policy nothing sideways >/dev/null 2>&1; check "policy with a bad word: exit code" $? 64
check "a message in Chinese" "$(NTFSRW_LANG=zh-Hans run eject no-such-drive-here 2>&1 | grep -c "没有")" 1

# ---- reading diskutil's answers: the quick reader against plutil, for every disk of this Mac
( export NTFSRW_LIB=1 HOME="$T/home"; . "$CLI"
  n=0; wrong=0
  for id in $(diskutil list | awk '$NF ~ /^disk[0-9]+(s[0-9]+)?$/ { print $NF }'); do
      p=$(diskutil info -plist "$id" 2>/dev/null) || continue
      keys=$(printf '%s\n' "$p" | sed -n 's/^	<key>\(.*\)<\/key>$/\1/p' | tr '\n' ' ')
      pl_fields "$p" $keys >"$T/fields"
      i=0
      for k in $keys; do
          i=$((i + 1)); mine=$(sed -n "${i}p" "$T/fields")
          theirs=$(pl_get "$p" "$k") || theirs=""
          case "$(printf '%s\n' "$p" | grep -A1 "^	<key>$k</key>$" | tail -1)" in
              *"<array>"*|*"<dict>"*|*"<data>"*|*"<array/>"*|*"<dict/>"*) continue ;;      # not plain values
          esac
          n=$((n + 1)); [ "$mine" = "$theirs" ] || { wrong=$((wrong + 1)); echo "      $id $k: [$mine] / plutil [$theirs]"; }
      done
  done
  [ $n -gt 50 ] && [ $wrong = 0 ] && echo "$n" >"$T/fields.ok"
)
if [ -f "$T/fields.ok" ]; then ok "pl_fields agrees with plutil ($(cat "$T/fields.ok") values)"; else bad "pl_fields agrees with plutil"; fi

# ---- the log is trimmed, in place
( export NTFSRW_LIB=1 HOME="$T/home"; . "$CLI"
  { head -c 1500000 /dev/zero | tr '\0' 'x' | fold -w 99; echo; echo "the last line"; } >"$LOG"
  before=$(stat -f %i "$LOG"); logline "one more"
  size=$(stat -f %z "$LOG")
  [ "$size" -lt 300000 ] && [ "$size" -gt 200000 ] && [ "$(stat -f %i "$LOG")" = "$before" ] &&
      [ "$(tail -2 "$LOG" | head -1)" = "the last line" ] && tail -1 "$LOG" | grep -q ' one more$' && : >"$T/log.ok"
  echo short >"$LOG"; trim_log; [ "$(cat "$LOG")" = short ] || rm -f "$T/log.ok"
)
if [ -f "$T/log.ok" ]; then ok "log trimmed to its newest part, same file"; else bad "log trimming"; fi

# ---- a mount never starts 8 to 15 seconds after another (see mount_gap)
( export NTFSRW_LIB=1 HOME="$T/home"; . "$CLI"
  r=""
  t0=$(date +%s); mount_gap; r="$r $(( $(date +%s) - t0 ))"                                          # nothing before: at once
  mount_gap; r="$r $(( $(date +%s) - t0 ))"                                                           # right after: at once
  echo $(( $(date +%s) - 20 )) >"$STATE/mount-times"; t0=$(date +%s); mount_gap; r="$r $(( $(date +%s) - t0 ))"   # long after: at once
  echo $(( $(date +%s) - 10 )) >"$STATE/mount-times"; t0=$(date +%s); mount_gap; w=$(( $(date +%s) - t0 ))
  [ $w -ge 4 ] && [ $w -le 7 ] && r="$r waited"
  echo "$r $(wc -l <"$STATE/mount-times" | tr -d ' ')" >"$T/gap.out"
)
check "mounts keep clear of each other's tenth second" "$(cat "$T/gap.out")" " 0 0 0 waited 2"

# ---- Finder settings file: ours is written, a drive's own is left alone and noted
( export NTFSRW_LIB=1 HOME="$T/home"; . "$CLI"
  mkdir -p "$T/vol1" "$T/vol2"; echo "somebody else's" >"$T/vol2/.DS_Store"
  r=""
  finder_settings "$T/vol1" disk91; r="$r $?"; [ -e "$STATE/tidy/disk91" ] && r="$r noted"
  finder_settings "$T/vol1" disk91; r="$r $?"
  finder_settings "$T/vol2" disk92; r="$r $?"; [ -e "$STATE/tidy/disk92" ] && r="$r noted"
  [ "$(cat "$T/vol2/.DS_Store")" = "somebody else's" ] && r="$r kept"
  echo "$r" >"$T/finder.out"
)
check "Finder settings: new, unchanged, foreign" "$(cat "$T/finder.out")" " 10 0 0 noted kept"

# ---- a real NTFS volume (a disk image, mounted read-only by macOS itself)
NAME='A&B <x> "q" it'"'"'s 盘'
mkfile -n 40m "$T/odd.img"
"$STAGE/mkntfs" -F -Q -L "$NAME" "$T/odd.img" >/dev/null 2>&1 || bad "mkntfs"
dev=$(hdiutil attach -imagekey diskimage-class=CRawDiskImage "$T/odd.img" 2>/dev/null | awk 'NR==1 { print $1 }')
if [ -n "$dev" ]; then
    DEVS="$DEVS $dev"; id=${dev#/dev/}
    for i in 1 2 3 4 5 6 7 8 9 10; do [ -d "/Volumes/$NAME" ] && break; sleep 0.5; done
    export NTFSRW_EXTRA_IDS="$id"
    row=$(run status --tsv | grep "^$id	")
    check "status --tsv: an awkward name, read-only" "$row" "$id	$NAME	41938944	ro	/Volumes/$NAME		rw	"
    check "status: the same drive for people" "$(run status | grep -c "$id .*42 MB .*read-only .*/Volumes/A&B")" 1
    check "info finds it by name" "$(run info --tsv "$NAME" | sed -n 's/^id	//p')" "$id"
    check "info reads NTFS's own details" "$(run info --tsv "$id" | sed -n 's/^ntfsversion	//p')" "3.1"
    run eject no-such-drive >/dev/null 2>&1; check "a drive that is not there: exit code" $? 1
    check "nothing was noted as mounted by us" "$(ls "$T/home/Library/Application Support/ntfs-rw/mounts" | wc -l | tr -d ' ')" 0
    unset NTFSRW_EXTRA_IDS
else
    bad "could not attach the test image"
fi

# ---- BitLocker, if a sample image was given
if [ -n "${NTFSRW_BDE_SAMPLE:-}" ]; then
    img=${NTFSRW_BDE_SAMPLE%:*}; off=${NTFSRW_BDE_SAMPLE##*:}
    export NTFSRW_BDE_IDS=disk9999 NTFSRW_BDE_DEV="disk9999=$img:$off"
    check "BitLocker: recognised" "$("$P/bin/ntfsbde" sig "$img" "$off"; echo $?)" 0
    echo "certainly-not-the-key" | run unlock disk9999 >"$T/unlock.out" 2>&1; rc=$?
    check "BitLocker: a wrong key is refused" "$rc $(grep -c 'did not unlock' "$T/unlock.out")" "1 1"
    check "BitLocker: no key is kept" "$(grep -rl 'certainly-not-the-key' "$T/home" 2>/dev/null | wc -l | tr -d ' ')" 0
    unset NTFSRW_BDE_IDS NTFSRW_BDE_DEV
fi

# ---- the root step of removing: refuses while the driver serves a drive
R="$T/root"
NTFSRW_ROOT="$R" sh "$HERE/app/Resources/install-root.sh" uninstall >/dev/null 2>&1; check "uninstall with nothing installed" $? 0
mkdir -p "$R/usr/local/ntfs-rw/bin" "$R/usr/local/bin" "$R/etc/sudoers.d"
: >"$R/usr/local/ntfs-rw/bin/ntfs-3g"; : >"$R/usr/local/bin/ntfsrw"
( exec -a "$R/usr/local/ntfs-rw/bin/ntfs-3g" sleep 60 ) & fake=$!       # looks like the driver to pgrep
sleep 0.3
NTFSRW_ROOT="$R" sh "$HERE/app/Resources/install-root.sh" uninstall >/dev/null 2>&1
check "uninstall refuses while the driver runs" "$? $([ -d "$R/usr/local/ntfs-rw" ] && echo kept)" "75 kept"
kill $fake 2>/dev/null; wait $fake 2>/dev/null
NTFSRW_ROOT="$R" sh "$HERE/app/Resources/install-root.sh" uninstall >/dev/null 2>&1
check "uninstall once it has stopped" "$? $([ -d "$R/usr/local/ntfs-rw" ] || echo gone)" "0 gone"

echo
if [ $fails = 0 ]; then echo "All passed."; else echo "$fails FAILED."; exit 1; fi
