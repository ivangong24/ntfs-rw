#!/bin/bash
# Remove ntfsrw. Leaves macFUSE installed (remove it with: brew uninstall --cask macfuse).
set -u
CLI=/usr/local/bin/ntfsrw
[ -x "$CLI" ] && "$CLI" eject
# The driver must not be removed while it serves a drive: what it has not
# written yet would be lost.
if pgrep -f '^/usr/local/ntfs-rw/bin/ntfs-3g ' >/dev/null 2>&1; then
    echo "A drive is still mounted read-write, probably because a file on it is open." >&2
    echo "Close it, run 'ntfsrw eject', then run this again. Nothing was removed." >&2
    exit 1
fi
[ -x "$CLI" ] && "$CLI" auto off
sudo rm -rf /usr/local/ntfs-rw /usr/local/bin/ntfsrw /etc/sudoers.d/ntfs-rw || { echo "Not removed: administrator rights are needed." >&2; exit 1; }
pkill -x NTFSDrives 2>/dev/null          # the app, and its guard in the background
rm -rf "/Applications/NTFS Drives.app"
launchctl bootout "gui/$(id -u)/com.ntfsrw.automount" 2>/dev/null; rm -f "$HOME/Library/LaunchAgents/com.ntfsrw.automount.plist"
rm -rf "$HOME/Library/Application Support/ntfs-rw" "$HOME/Library/Logs/ntfsrw.log"
echo "ntfsrw removed."
