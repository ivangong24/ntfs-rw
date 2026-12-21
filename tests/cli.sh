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

# ---- ending a mount: macFUSE's process for it is found again and stopped, but
# never once the volume is off the list of mounts (macOS is unmounting it then)
( export NTFSRW_LIB=1 HOME="$T/home"; . "$CLI"
  r=""
  before=$(fuse_modules | tr '\n' ' ')
  # stand-ins that look like the two processes to pgrep and ps; not children of this shell
  ( ( exec -a "/x/io.macfuse.app.fsmodule.macfuse-local" sleep 60 ) & echo $! >"$T/mod.pid" )
  ( ( exec -a "ntfs-3g /dev/disk99s1 /Volumes/Test Drive -o x" sleep 60 ) & echo $! >"$T/drv.pid" )
  mod=$(cat "$T/mod.pid"); drv=$(cat "$T/drv.pid"); sleep 0.3
  note_module "$drv" "$before"
  [ "$(module_of "$drv")" = "$mod" ] && r="$r noted"
  mv "$STATE/modules/$drv" "$T/record"                       # a mount made by an earlier version: by its time
  [ "$(module_of "$drv")" = "$mod" ] && r="$r timed"
  mv "$T/record" "$STATE/modules/$drv"
  pref() { say 1; }
  umount() { echo umount >>"$T/end.calls"; }; diskutil() { echo diskutil >>"$T/end.calls"; }
  is_mounted() { return 1; }
  end_mount "/Volumes/Test Drive" "$drv"; r="$r $?"; kill -0 "$mod" 2>/dev/null && r="$r left"
  is_mounted() { kill -0 "$mod" 2>/dev/null; }               # on the list for as long as the process lives
  END_BY=$(( $(date +%s) - 1 )); end_mount "/Volumes/Test Drive" "$drv"; r="$r $?"; kill -0 "$mod" 2>/dev/null && r="$r left"
  END_BY=""; end_mount "/Volumes/Test Drive" "$drv"; r="$r $?"; kill -0 "$mod" 2>/dev/null || r="$r stopped"
  [ -f "$T/end.calls" ] && r="$r unmounted"                  # the ordinary unmount is not used
  [ -d "$STATE/ending.lock" ] && r="$r locked"
  module_of "$drv" >/dev/null || r="$r forgotten"
  kill "$drv" 2>/dev/null
  echo "$r" >"$T/end.out"
)
check "ending a mount stops macFUSE's process, only while the volume is mounted" "$(cat "$T/end.out")" " noted timed 0 left 1 left 0 stopped forgotten"
# ---- an eject in Finder that we ended is finished: the drive itself is ejected, or else kept out of automatic mode
( export NTFSRW_LIB=1 HOME="$T/home"; . "$CLI"
  r=""
  sleep() { :; }
  node_stamp() { cat "$T/stamp" 2>/dev/null; }
  disk_plist() { echo plist; }; pl_get() { say disk98; }
  diskutil() { echo "$*" >>"$T/fin.calls"; }
  mount() { cat "$T/mount.list"; }
  echo "1 2" >"$T/stamp"; : >"$T/mount.list"; : >"$T/fin.calls"
  set_aside disk98s1; is_set_aside disk98s1 && r="$r aside"
  finish_eject disk98s1 $$; r="$r $?"                        # its driver has not ended: hands off
  [ -s "$T/fin.calls" ] || r="$r waits"
  finish_eject disk98s1 ""; r="$r $?"; is_set_aside disk98s1 || r="$r cleared"
  [ "$(cat "$T/fin.calls")" = "eject /dev/disk98" ] && r="$r ejected"
  : >"$T/fin.calls"
  echo "/dev/disk98s2 on /Volumes/Other (exfat, local)" >"$T/mount.list"     # another volume of that disk is in use
  set_aside disk98s1; finish_eject disk98s1 ""; r="$r $?"
  [ -s "$T/fin.calls" ] || r="$r left"; is_set_aside disk98s1 && r="$r kept"
  echo "3 4" >"$T/stamp"                                     # plugged in again: the note was about another device
  is_set_aside disk98s1 || r="$r stale"; [ -f "$STATE/ejected/disk98s1" ] || r="$r removed"
  echo "$r" >"$T/fin.out"
)
check "an eject in Finder is finished, or the volume kept out of automatic mode" "$(cat "$T/fin.out")" " aside 1 waits 0 cleared ejected 0 left kept stale removed"

# ---- macFUSE's stand-in disk for a mount we ended is ejected, and no other disk
( export NTFSRW_LIB=1 HOME="$T/home"; . "$CLI"
  r=""
  mount() { cat "$T/mount.list"; }
  hdiutil() { cat "$T/hdiutil.info"; }
  diskutil() { echo "$*" >>"$T/standin.calls"; }
  : >"$T/standin.calls"
  printf '%s\n' "/dev/disk4s2 on /Volumes/Other (exfat, local)" \
      "/dev/disk55s1 on /Volumes/My (Test) Drive (macfuse, local, nodev, fskit, mounted by me)" >"$T/mount.list"
  printf '%s\n' "================================================" "image-path      : /var/folders/zz/T/AAAA.dmg" \
      "/dev/disk55	GUID_partition_scheme	" "/dev/disk55s1	E7B57692	/Volumes/My (Test) Drive" \
      "================================================" "image-path      : /Users/me/some other.dmg" "/dev/disk56	GUID_partition_scheme	" >"$T/hdiutil.info"
  d=$(standin_of "/Volumes/My (Test) Drive"); i=$(standin_image "$d")
  [ "$d" = disk55 ] && [ "$i" = /var/folders/zz/T/AAAA.dmg ] && r="$r found"
  [ -z "$(standin_of /Volumes/Other)" ] && r="$r ours-only"
  drop_standin "$d" "$i"; [ -s "$T/standin.calls" ] || r="$r mounted-kept"          # still mounted: hands off
  echo "/dev/disk4s2 on /Volumes/Other (exfat, local)" >"$T/mount.list"
  drop_standin disk56 "$i"; [ -s "$T/standin.calls" ] || r="$r other-kept"             # that number is another image
  drop_standin "" ""; drop_standin disk55 ""; [ -s "$T/standin.calls" ] || r="$r unknown-kept"
  drop_standin "$d" "$i"; [ "$(cat "$T/standin.calls")" = "eject /dev/disk55" ] && r="$r ejected"
  echo "$r" >"$T/standin.out"
)
check "macFUSE's stand-in disk for an ended mount is ejected, and no other" "$(cat "$T/standin.out")" " found ours-only mounted-kept other-kept unknown-kept ejected"

# ---- a drive whose mount is gone is not free before its driver has ended
( export NTFSRW_LIB=1 HOME="$T/home"; . "$CLI"
  r=""
  ( ( exec -a "ntfs-3g /dev/disk97s1 /Volumes/Gone -o x" sleep 2 ) & echo $! >"$T/drv2.pid" )
  drv=$(cat "$T/drv2.pid"); sleep 0.3
  unmount_rw disk97s1; r="$r $?"; kill -0 "$drv" 2>/dev/null || r="$r ended"
  unmount_rw disk97s1; r="$r $?"
  echo "$r" >"$T/gone.out"
)
check "a drive is not free before its driver has ended" "$(cat "$T/gone.out")" " 0 ended 0"

run release "/Volumes/no such volume" >/dev/null 2>&1; check "release: not a mount of ours" $? 2
run flushing 1 >/dev/null 2>&1; check "flushing: not a driver of ours" $? 2

# ---- logging out, restarting, shutting down: every mount of ours is ended, and no other
( export NTFSRW_LIB=1 HOME="$T/home"; . "$CLI"
  r=""; PREF=1
  ( : ) & d1=$!; wait $d1; ( : ) & d2=$!; wait $d2          # two drivers that have ended by the time they are looked for
  pref() { echo "$PREF"; }
  mount() { cat "$T/mount.list"; }
  driver_pid() { case "$1" in disk90s1) echo "$d1" ;; disk91s1) echo "$d2" ;; *) return 1 ;; esac; }
  module_of() { echo 9; }
  end_mount() { echo "$1" >>"$T/po.calls"; STANDIN_DISK=""; STANDIN_IMAGE=""; return 0; }
  drop_standin() { :; }
  logline() { :; }
  : >"$T/po.calls"
  printf '%s' "/Volumes/One" >"$STATE/mounts/disk90s1"; printf '%s' "/Volumes/Two" >"$STATE/mounts/disk91s1"
  printf '%s' "/Volumes/Gone" >"$STATE/mounts/disk92s1"                    # not mounted any more
  printf '%s\n' "/dev/disk70s1 on /Volumes/One (macfuse, local)" "/dev/disk71s1 on /Volumes/Two (macfuse, local)" \
      "/dev/disk4s2 on /Volumes/Other (exfat, local)" >"$T/mount.list"
  r="$r $(cmd_poweroff)"
  [ "$(sort "$T/po.calls" | tr '\n' ' ')" = "/Volumes/One /Volumes/Two " ] && r="$r both"
  [ -f "$STATE/mounts/disk90s1" ] || [ -f "$STATE/mounts/disk91s1" ] || r="$r cleared"
  [ -f "$STATE/mounts/disk92s1" ] && r="$r other-kept"
  PREF=0; : >"$T/po.calls"; printf '%s' "/Volumes/One" >"$STATE/mounts/disk90s1"
  cmd_poweroff >/dev/null; r="$r $?"; [ -s "$T/po.calls" ] || r="$r off"
  rm -f "$STATE/mounts"/disk9*
  echo "$r" >"$T/po.out"
)
check "logging out or shutting down ends every mount of ours, and no other" "$(cat "$T/po.out")" " 2 both cleared other-kept 2 off"

# ---- the guard in the background: started once, again after the app was updated, never from an app without one
( export NTFSRW_LIB=1 HOME="$T/home"; . "$CLI"
  r=""
  pref() { echo 1; }
  mkdir -p "$T/Fake.app/Contents/MacOS" "$T/Old.app/Contents/MacOS"
  echo '<key>NTFSGuard</key><true/>' >"$T/Fake.app/Contents/Info.plist"; echo '<key>LSUIElement</key><true/>' >"$T/Old.app/Contents/Info.plist"
  APP_BIN="$T/Fake.app/Contents/MacOS/NTFSDrives"
  # a stand-in for the app run with --guard: notes that it was started, says who it is, stays a moment
  { echo '#!/bin/bash'; echo '# run with --guard'; echo "echo start >>'$T/guard.starts'"
    echo "echo \"\$\$ \$(stat -f %m '$APP_BIN')\" >'$STATE/guard.pid'"; echo 'sleep 8'; } >"$APP_BIN"
  chmod +x "$APP_BIN"; : >"$T/guard.starts"
  ensure_guard; ensure_guard
  [ "$(grep -c start "$T/guard.starts")" = 1 ] && r="$r once"
  first=$(cut -d' ' -f1 "$STATE/guard.pid")
  touch -t 203001010000 "$APP_BIN"                                         # the app was replaced
  ensure_guard
  [ "$(grep -c start "$T/guard.starts")" = 2 ] && ! kill -0 "$first" 2>/dev/null && r="$r again"
  kill "$(cut -d' ' -f1 "$STATE/guard.pid" 2>/dev/null)" 2>/dev/null; rm -f "$STATE/guard.pid"
  NTFSRW_NO_GUARD=1 ensure_guard
  APP_BIN="$T/Old.app/Contents/MacOS/NTFSDrives"
  { echo '#!/bin/bash'; echo "echo start >>'$T/guard.starts'"; } >"$APP_BIN"; chmod +x "$APP_BIN"
  ensure_guard                                        # an app from before there was a guard
  [ "$(grep -c start "$T/guard.starts")" = 2 ] && r="$r else-not"
  echo "$r" >"$T/guard.out"
)
check "the guard is started once, again after an update, and not otherwise" "$(cat "$T/guard.out")" " once again else-not"

# ---- no second name that differs from another in capital letters only, unless switched off
( export NTFSRW_LIB=1 HOME="$T/home"; . "$CLI"
  pref() { echo "$PREF"; }
  PREF=1; a=$(mount_opts X | grep -c 'no_case_twins'); PREF=0; b=$(mount_opts X | grep -c 'no_case_twins')
  echo " $a $b" >"$T/opts.out"
)
check "names Windows cannot tell apart are refused unless that is switched off" "$(cat "$T/opts.out")" " 1 0"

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
