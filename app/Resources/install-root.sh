#!/bin/sh
# The part of installing or removing NTFS Drives that needs root. Run by the
# app behind the macOS password prompt, or by install.sh through sudo.
#
#   install-root.sh install <payload directory> <user name>
#   install-root.sh uninstall
#
# What "install" puts on the system:
#   /usr/local/ntfs-rw/       driver and tools, drive icon, small root helper (root-owned)
#   /usr/local/bin/ntfsrw     the command line tool
#   /etc/sudoers.d/ntfs-rw    lets <user> run ONLY the helper without a password
#
# NTFSRW_ROOT is for tests: install under that directory, without changing owners.

set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
ROOT="${NTFSRW_ROOT:-}"
PREFIX="$ROOT/usr/local/ntfs-rw"
if [ -n "$ROOT" ]; then OWN=""
else
    OWN="-o root -g wheel"
    [ "$(id -u)" -eq 0 ] || { echo "install-root.sh: must be run as root" >&2; exit 77; }
fi

case "${1:-}" in
install)
    [ $# -eq 3 ] || { echo "usage: install-root.sh install <payload> <user>" >&2; exit 64; }
    P="$2"; WHO="$3"
    case "$WHO" in ''|root|*[!A-Za-z0-9._-]*) echo "install-root.sh: bad user name" >&2; exit 64 ;; esac
    id "$WHO" >/dev/null 2>&1 || { echo "install-root.sh: no such user: $WHO" >&2; exit 64; }
    TOOLS="ntfs-3g mkntfs ntfsfix ntfslabel ntfsinfo ntfsprobe ntfsfind ntfsbde"
    for f in libexec/ntfsrw-grant ntfsrw share/Volume.icns stamp; do
        [ -f "$P/$f" ] || { echo "install-root.sh: payload incomplete ($f)" >&2; exit 66; }
    done
    for f in $TOOLS; do
        [ -f "$P/bin/$f" ] || { echo "install-root.sh: payload incomplete (bin/$f)" >&2; exit 66; }
    done

    SUDOERS=$(mktemp)
    trap 'rm -f "$SUDOERS"' EXIT
    printf '%s ALL=(root) NOPASSWD: /usr/local/ntfs-rw/libexec/ntfsrw-grant\n' "$WHO" >"$SUDOERS"
    visudo -cf "$SUDOERS" >/dev/null || { echo "install-root.sh: sudoers rule failed validation" >&2; exit 70; }

    install -d $OWN -m 755 "$PREFIX" "$PREFIX/bin" "$PREFIX/libexec" "$PREFIX/share" "$PREFIX/share/finder" \
        "$ROOT/usr/local/bin" "$ROOT/etc/sudoers.d"
    for f in $TOOLS; do install $OWN -m 755 "$P/bin/$f" "$PREFIX/bin/$f"; done
    install $OWN -m 755 "$P/libexec/ntfsrw-grant" "$PREFIX/libexec/ntfsrw-grant"
    install $OWN -m 644 "$P/share/Volume.icns" "$PREFIX/share/Volume.icns"
    for f in "$P"/share/finder/*.DS_Store; do
        [ -f "$f" ] && install $OWN -m 644 "$f" "$PREFIX/share/finder/"
    done
    rm -rf "$PREFIX/share/locale"                                      # a language that was dropped goes too
    for f in "$P"/share/locale/*.sed; do
        [ -f "$f" ] || continue
        install -d $OWN -m 755 "$PREFIX/share/locale"
        install $OWN -m 644 "$f" "$PREFIX/share/locale/"
    done
    install $OWN -m 755 "$P/ntfsrw" "$ROOT/usr/local/bin/ntfsrw"
    install $OWN -m 440 "$SUDOERS" "$ROOT/etc/sudoers.d/ntfs-rw"
    install $OWN -m 644 "$P/stamp" "$PREFIX/share/payload.stamp"       # which version is installed
    echo "installed"
    ;;
uninstall)
    # Never take the driver away from under a drive it is serving: what it has
    # not written yet would be lost. (The app and uninstall.sh eject first;
    # this is for when that did not work.)
    if pgrep -f "^$PREFIX/bin/ntfs-3g " >/dev/null 2>&1; then
        echo "A drive is still mounted read-write. Eject it first. Nothing was removed." >&2
        exit 75
    fi
    rm -rf "$PREFIX" "$ROOT/usr/local/bin/ntfsrw" "$ROOT/etc/sudoers.d/ntfs-rw"
    echo "removed"
    ;;
*)
    echo "usage: install-root.sh install <payload> <user> | uninstall" >&2; exit 64 ;;
esac
