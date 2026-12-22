#!/bin/bash
# Build "NTFS Drives.app" (the menu bar front end) and its icons. No sudo, no Xcode needed.
# Output: .build/NTFS Drives.app  and  .build/icons/{Volume,AppIcon}.icns

set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
B="$HERE/../.build"
APP="$B/NTFS Drives.app"

# The version is the command line tool's: it is written in one place, ntfsrw.
VERSION=$(sed -n 's/^VERSION=//p' "$HERE/../ntfsrw" | head -1)
[ -n "$VERSION" ] || { echo "No VERSION= line in ntfsrw" >&2; exit 1; }
# a build number that grows with it: 0.8.2 → 802
BUILD=$(printf '%s' "$VERSION" | awk -F. '{ print $1 * 10000 + $2 * 100 + $3 }')

# Rebuilding an app that is signed "ad hoc" changes its identity, and macOS
# then forgets the permissions you gave it — so only rebuild when a source file
# is newer than the app. (With a signing certificate of your own the identity
# stays the same from build to build: see tools/make-signing-cert.sh.)
if [ -x "$APP/Contents/MacOS/NTFSDrives" ] &&
   [ -z "$(find "$HERE" "$HERE/../ntfsrw" "$HERE/../libexec" "$HERE/../share" "$HERE/../LICENSE" "$B/stage" -type f \
           -newer "$APP/Contents/MacOS/NTFSDrives" 2>/dev/null)" ]; then
    echo "Up to date: $APP"; exit 0
fi

mkdir -p "$B/icons"
swiftc -O -swift-version 5 -o "$B/make-icons" "$HERE/make-icons.swift"
"$B/make-icons" "$B/icons" >/dev/null

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/NTFSDrives" "$HERE"/Sources/*.swift
cp "$B/icons/AppIcon.icns" "$B/icons/Volume.icns" "$HERE/Resources/TidyFinder.applescript" "$APP/Contents/Resources/"
cp -R "$HERE"/Resources/*.lproj "$APP/Contents/Resources/"          # the app's texts, one folder per language
cp "$HERE/../LICENSE" "$APP/Contents/Resources/"                    # the app is given away with the driver in it: GPL

# Everything the app installs (Settings → Install, or install.sh): the driver
# and tools from build.sh, the command line tool, the root helper. Without a
# built driver the app is still usable, it just cannot install anything.
if [ -x "$B/stage/ntfs-3g" ] && [ -x "$B/stage/ntfsprobe" ]; then
    P="$APP/Contents/Resources/payload"
    mkdir -p "$P/bin" "$P/libexec" "$P/share/finder"
    cp "$B/stage/"* "$P/bin/"
    cp "$HERE/../libexec/ntfsrw-grant" "$P/libexec/"
    cp "$HERE/../ntfsrw" "$HERE/Resources/install-root.sh" "$P/"
    cp "$B/icons/Volume.icns" "$P/share/"
    cp "$HERE/../share/finder/"*.DS_Store "$P/share/finder/"
    # the command's messages in other languages, as the sed scripts it runs them through
    mkdir -p "$P/share/locale"
    for f in "$HERE"/../share/locale/*.txt; do
        "$HERE/../tools/make-locale.sh" "$f" >"$P/share/locale/$(basename "$f" .txt).sed"
    done
    chmod 755 "$P/bin/"* "$P/libexec/ntfsrw-grant" "$P/ntfsrw" "$P/install-root.sh"
    # identifies exactly this set of files; the app compares it with what is installed
    (cd "$P" && find . -type f ! -name stamp -exec shasum -a 256 {} + | sort -k2 | shasum -a 256 | cut -c1-16) >"$P/stamp"
fi

cat >"$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>NTFS Drives</string>
    <key>CFBundleDisplayName</key><string>NTFS Drives</string>
    <key>CFBundleIdentifier</key><string>com.ntfsrw.menu</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
    <key>CFBundleExecutable</key><string>NTFSDrives</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NTFSGuard</key><true/>
    <key>NSRemovableVolumesUsageDescription</key><string>NTFS Drives reads and writes your external NTFS drives.</string>
    <key>NSAppleEventsUsageDescription</key><string>NTFS Drives asks Finder to open your drive in your usual view.</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

# Sign with the certificate made by tools/make-signing-cert.sh if there is one
# (or the one named in NTFSRW_SIGN_IDENTITY), otherwise ad hoc.
SIGN="${NTFSRW_SIGN_IDENTITY:-}"
if [ -z "$SIGN" ]; then
    known=$(security find-identity -p codesigning ${NTFSRW_SIGN_KEYCHAIN:+"$NTFSRW_SIGN_KEYCHAIN"} 2>/dev/null || true)
    case "$known" in *'"NTFS Drives Local Signing"'*) SIGN="NTFS Drives Local Signing" ;; esac
fi
if [ -n "$SIGN" ] && codesign --force --sign "$SIGN" ${NTFSRW_SIGN_KEYCHAIN:+--keychain "$NTFSRW_SIGN_KEYCHAIN"} "$APP" >/dev/null 2>&1; then
    echo "Signed as: $SIGN"
else
    [ -z "$SIGN" ] || echo "Could not sign as \"$SIGN\"; signing ad hoc instead." >&2
    codesign --force --sign - "$APP" >/dev/null 2>&1
fi
echo "Built $APP"
