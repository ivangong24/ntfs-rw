#!/bin/bash
# Make a release: the two files the app's Update button downloads.
#
#     tools/make-release.sh
#
# builds the driver and the app and writes, into .build/release/,
#     NTFS-Drives-<version>.zip        the app (it carries the driver)
#     NTFS-Drives-<version>.zip.sig    the archive's signature
# and then says how to publish them as a release on GitHub. A copy of the app
# looks at the newest release there (Settings → Status → Software Update) and
# installs it only if the archive, and the app in it, are signed with the
# certificate that copy itself was signed with. So a release needs the
# certificate from tools/make-signing-cert.sh, and every release the same one:
# keep it, and a backup of it (Keychain Access can export it). A copy that was
# signed with another certificate, or ad hoc, does not update itself.
#
#     tools/make-release.sh <app> <folder>
#
# packages an app that is built already into that folder (tests/update.sh).
#
# NTFSRW_SIGN_KEYCHAIN: the keychain file with the certificate, if it is not
# the login keychain (as for app/build-app.sh).

set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
case $# in
    0)  "$HERE/build.sh"
        "$HERE/app/build-app.sh"
        APP="$HERE/.build/NTFS Drives.app"; OUT="$HERE/.build/release" ;;
    2)  APP="$1"; OUT="$2" ;;
    *)  echo "usage: make-release.sh [<app> <folder>]" >&2; exit 64 ;;
esac

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")
[ -f "$APP/Contents/Resources/payload/stamp" ] || { echo "This app carries no driver: run build.sh first." >&2; exit 1; }
SIGNER=$(codesign -d --verbose=2 "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)
if [ -z "$SIGNER" ]; then
    echo "This app is signed ad hoc, and no copy of the app would take it as an update." >&2
    echo "Run tools/make-signing-cert.sh once, then this again." >&2
    exit 1
fi
codesign --verify --strict "$APP"

mkdir -p "$OUT"
ZIP="$OUT/NTFS-Drives-$VERSION.zip"
rm -f "$ZIP" "$ZIP.sig"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
# Signed under the app's name, so that one rule covers both: "com.ntfsrw.menu, signed with this certificate".
codesign --force --sign "$SIGNER" ${NTFSRW_SIGN_KEYCHAIN:+--keychain "$NTFSRW_SIGN_KEYCHAIN"} \
    --identifier "$ID" --detached "$ZIP.sig" "$ZIP"
# the check the app makes before it unpacks anything
RULE=$(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')
codesign --verify --strict --detached "$ZIP.sig" -R="$RULE" "$ZIP"

echo "Made $ZIP and its signature (signed as: $SIGNER)."
[ $# -eq 0 ] || exit 0
cat <<EOF

To publish version $VERSION (commit and push first; the tag is made from what is on GitHub):

    gh release create v$VERSION "$ZIP" "$ZIP.sig" --title "NTFS Drives $VERSION" --notes "What is new"

Copies of the app find it within a day, or at once with Check Now. They can
only see releases of a public repository.
EOF
