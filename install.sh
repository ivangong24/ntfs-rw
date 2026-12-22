#!/bin/bash
# Build and install ntfsrw from source. Run this in Terminal, in the folder it
# is in (it asks for your Mac password once):
#
#     ./install.sh
#
# The app can do the installing itself (open it and click Install or Update);
# this script is the same thing for people who build from source, and uses the
# same root step (app/Resources/install-root.sh).
#
# What it puts on the system:
#   /usr/local/ntfs-rw/           ntfs-3g driver, drive icon, small root helper (root-owned)
#   /usr/local/bin/ntfsrw         the command line tool
#   /Applications/NTFS Drives.app the menu bar app
#   /etc/sudoers.d/ntfs-rw        lets you run ONLY the helper without a password
# and, if you say yes at the end, a per-user launch agent for automatic mounting.

set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PREFIX=/usr/local/ntfs-rw
ME="$(id -un)"

[ "$(id -u)" -ne 0 ] || { echo "Run this as yourself, not with sudo." >&2; exit 1; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

step "1/5  macFUSE"
if [ -d /Library/Filesystems/macfuse.fs ] && [ -e /usr/local/lib/libfuse.2.dylib ]; then
    echo "already installed"
else
    command -v brew >/dev/null || { echo "Homebrew is required: https://brew.sh" >&2; exit 1; }
    brew install --cask macfuse
fi

step "2/5  ntfs-3g driver"
"$HERE/build.sh"

step "3/5  Menu bar app"
"$HERE/app/build-app.sh"

step "4/5  Installing (needs your password)"
PAYLOAD="$HERE/.build/NTFS Drives.app/Contents/Resources/payload"
[ -f "$PAYLOAD/stamp" ] || { echo "The app was built without its payload — run build.sh first." >&2; exit 1; }
sudo /bin/sh "$PAYLOAD/install-root.sh" install "$PAYLOAD" "$ME"
# Replace the app only when it changed, so macOS keeps the permissions already given to it.
if ! cmp -s "$HERE/.build/NTFS Drives.app/Contents/MacOS/NTFSDrives" "/Applications/NTFS Drives.app/Contents/MacOS/NTFSDrives"; then
    pkill -x NTFSDrives 2>/dev/null || true
    rm -rf "/Applications/NTFS Drives.app"
    cp -R "$HERE/.build/NTFS Drives.app" /Applications/
fi
echo "installed"

step "5/5  Self-test on a throwaway disk image"
if /usr/local/bin/ntfsrw selftest; then
    if [ -f "$HOME/Library/LaunchAgents/com.ntfsrw.automount.plist" ]; then
        /usr/local/bin/ntfsrw auto on          # already on: refresh it for this version
    else
        printf '\nMake NTFS drives writable automatically when plugged in? [Y/n] '
        read -r ans || ans=n
        case "$ans" in n|N|no|No) echo "Skipped. Run 'ntfsrw' whenever you want a drive writable." ;;
                       *) /usr/local/bin/ntfsrw auto on ;; esac
    fi
else
    open "/Applications/NTFS Drives.app" || true
    cat <<'EOF'

The self-test did not pass, so automatic mounting was NOT turned on and no real
drive was touched. The usual cause on a fresh install is that macOS has not been
told to allow macFUSE yet:

  System Settings → General → Login Items & Extensions → File System Extensions
  → switch on macFUSE

Then run:   ntfsrw selftest
and, once it passes:   ntfsrw auto on
EOF
    exit 1
fi

case ":$PATH:" in *:/usr/local/bin:*) ;; *)
    echo; echo "Note: /usr/local/bin is not in your PATH. Add this line to ~/.zshrc:"
    echo '    export PATH="/usr/local/bin:$PATH"' ;;
esac
open "/Applications/NTFS Drives.app" || true
printf '\nDone. Look for the drive icon in the menu bar (or run: ntfsrw status).\n'
