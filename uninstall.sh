#!/bin/bash
# Remove ntfsrw. Leaves macFUSE installed (remove it with: brew uninstall --cask macfuse).
set -u
[ -x /usr/local/bin/ntfsrw ] && { /usr/local/bin/ntfsrw eject; /usr/local/bin/ntfsrw auto off; }
pkill -x NTFSDrives 2>/dev/null
rm -rf "/Applications/NTFS Drives.app"
sudo rm -rf /usr/local/ntfs-rw /usr/local/bin/ntfsrw /etc/sudoers.d/ntfs-rw
launchctl bootout "gui/$(id -u)/com.ntfsrw.automount" 2>/dev/null; rm -f "$HOME/Library/LaunchAgents/com.ntfsrw.automount.plist"
rm -rf "$HOME/Library/Application Support/ntfs-rw" "$HOME/Library/Logs/ntfsrw.log"
echo "ntfsrw removed."
