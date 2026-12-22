#!/bin/bash
# Checks of the app's own update (app/Sources/Updater.swift): what it takes
# from a release and what it refuses.
#
#     tests/update.sh
#
# Releases are made by tools/make-release.sh from copies of the built app and
# "published" as files in a temporary folder; other copies are then told to
# update themselves from there (--self-check-update). Needs the built app
# (app/build-app.sh). It makes two keychain files with a signing certificate
# each in that folder; it uses no network, installs nothing, and leaves your
# own keychain and the app in the Applications folder alone.

set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
BUILT="$HERE/.build/NTFS Drives.app"
[ -x "$BUILT/Contents/MacOS/NTFSDrives" ] || { echo "Run app/build-app.sh first." >&2; exit 1; }
VERSION=$(sed -n 's/^VERSION=//p' "$HERE/ntfsrw" | head -1)

T=$(mktemp -d -t ntfsrw-update-test)
T=$(cd "$T" && pwd -P)
trap 'security delete-keychain "$T/ours.keychain-db" "$T/theirs.keychain-db" 2>/dev/null; rm -rf "$T"' EXIT

fails=0
ok()   { printf 'ok    %s\n' "$1"; }
bad()  { printf 'WRONG %s\n' "$1"; [ $# -lt 2 ] || printf '      %s\n' "$2"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }

NAME="NTFS Drives Local Signing"
keychain() {        # <name>: a keychain file with a signing certificate of its own
    local kc="$T/$1.keychain-db"
    security create-keychain -p test "$kc" && security set-keychain-settings "$kc" && security unlock-keychain -p test "$kc" &&
        NTFSRW_SIGN_KEYCHAIN="$kc" "$HERE/tools/make-signing-cert.sh" >/dev/null &&
        security set-key-partition-list -S apple-tool:,apple: -s -k test "$kc" >/dev/null 2>&1     # no "may codesign use this key?"
}
app() {             # <folder> <version> <keychain name, or adhoc>: a copy of the app as that version, signed that way
    local a="$T/$1/NTFS Drives.app"
    mkdir -p "$T/$1" && ditto "$BUILT" "$a"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $2" \
        -c "Set :CFBundleVersion $(printf '%s' "$2" | awk -F. '{ print $1 * 10000 + $2 * 100 + $3 }')" "$a/Contents/Info.plist"
    if [ "$3" = adhoc ]; then codesign --force --sign - "$a" 2>/dev/null
    else codesign --force --sign "$NAME" --keychain "$T/$3.keychain-db" "$a" 2>/dev/null; fi
}
list() {            # <folder> <version> [only-archive]: what GitHub would answer about the newest release
    local zip="NTFS-Drives-$2.zip" sig=""
    [ $# -ge 3 ] || sig=", {\"name\": \"$zip.sig\", \"browser_download_url\": \"file://$T/$1/files/$zip.sig\"}"
    printf '{"tag_name": "v%s", "assets": [{"name": "%s", "browser_download_url": "%s"}%s]}\n' \
        "$2" "$zip" "file://$T/$1/files/$zip" "$sig" >"$T/$1/latest.json"
}
publish() {         # <folder> <version> <keychain name>: the release of the app in that folder
    NTFSRW_SIGN_KEYCHAIN="$T/$3.keychain-db" "$HERE/tools/make-release.sh" "$T/$1/NTFS Drives.app" "$T/$1/files" >/dev/null || bad "make-release.sh for $1"
    list "$1" "$2"
}
update() {          # <copy> <release folder> [--apply]: what the copy says, last line
    "$T/$1/NTFS Drives.app/Contents/MacOS/NTFSDrives" -AppleLanguages '(en)' --self-check-update ${3:-} \
        "file://$T/$2/latest.json" "file://$T/$2/files/" 2>/dev/null | tail -1
}
version() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$T/$1/NTFS Drives.app/Contents/Info.plist"; }
refused() {         # <what> <release folder> <the reason given>: a fresh copy does not take that release
    app "copy-$2" "$VERSION" ours
    check "$1" "$(update "copy-$2" "$2" --apply) / still $(version "copy-$2")" "problem=$3 / still $VERSION"
}
UNSIGNED="The update was not signed like this copy of NTFS Drives, so it was not installed."
NOLIST="Couldn't check for updates. Try again later."

keychain ours && keychain theirs || { echo "Could not make the test certificates." >&2; exit 1; }

# ---- a release as make-release.sh makes it
app new 99.0.0 ours
publish new 99.0.0 ours
app copy "$VERSION" ours
check "a newer release is found" "$(update copy new)" "newer=99.0.0 signed=true"
check "and installed" "$(update copy new --apply)" "installed=99.0.0"
check "the copy is the new version, intact, nothing left beside it" \
    "$(version copy) $(codesign --verify --strict "$T/copy/NTFS Drives.app" 2>&1 && echo intact) [$(ls -A "$T/copy")]" \
    "99.0.0 intact [NTFS Drives.app]"
check "it carries the new app's files" "$(diff -r "$T/copy/NTFS Drives.app" "$T/new/NTFS Drives.app" >/dev/null && echo same)" "same"
check "a release that is not newer is not offered" "$(update copy new)" "newer=none"

# ---- releases that are not what they say
mkdir -p "$T/changed" && cp -R "$T/new/files" "$T/changed/files" && printf 'x' >>"$T/changed/files/NTFS-Drives-99.0.0.zip"
list changed 99.0.0
refused "an archive that was changed after signing" changed "$UNSIGNED"

app theirs 99.0.0 theirs
publish theirs 99.0.0 theirs
refused "a release signed with another certificate" theirs "$UNSIGNED"

mkdir -p "$T/swapped" && cp -R "$T/theirs/files" "$T/swapped/files" && cp "$T/new/files/"*.sig "$T/swapped/files/"
list swapped 99.0.0
refused "their archive with our signature" swapped "$UNSIGNED"

# the archive signed by us, the app in it by them: what the second look is for
mkdir -p "$T/inside/files" && ditto -c -k --sequesterRsrc --keepParent "$T/theirs/NTFS Drives.app" "$T/inside/files/NTFS-Drives-99.0.0.zip"
codesign --force --sign "$NAME" --keychain "$T/ours.keychain-db" --identifier com.ntfsrw.menu \
    --detached "$T/inside/files/NTFS-Drives-99.0.0.zip.sig" "$T/inside/files/NTFS-Drives-99.0.0.zip" 2>/dev/null
list inside 99.0.0
refused "an app signed by someone else in an archive signed by us" inside "$UNSIGNED"

app old 0.1.0 ours
publish old 0.1.0 ours
for f in "$T/old/files/"*; do mv "$f" "$(printf '%s' "$f" | sed 's/0\.1\.0/99.0.0/')"; done
list old 99.0.0
refused "an old release of ours offered as a new one" old "The download is not version 99.0.0, so it was not installed."

# ---- lists that are not taken
list new 99.0.0 only-archive
app copy-nosig "$VERSION" ours
check "a release without a signature is not offered" "$(update copy-nosig new)" "problem=$NOLIST"
list new 99.0.0
check "nor one whose files are somewhere else" \
    "$("$T/copy-nosig/NTFS Drives.app/Contents/MacOS/NTFSDrives" -AppleLanguages '(en)' --self-check-update \
        "file://$T/new/latest.json" "file://$T/elsewhere/" 2>/dev/null | tail -1)" "problem=$NOLIST"
check "no list at all" "$(update copy-nosig nowhere)" "problem=$NOLIST"

# ---- a copy that is signed ad hoc
app adhoc "$VERSION" adhoc
check "an ad hoc copy sees the release" "$(update adhoc new)" "newer=99.0.0 signed=false"
check "but does not install it" "$(update adhoc new --apply) / still $(version adhoc)" "problem=$UNSIGNED / still $VERSION"

echo
if [ $fails = 0 ]; then echo "All passed."; else echo "$fails FAILED."; exit 1; fi
