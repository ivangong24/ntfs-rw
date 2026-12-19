#!/bin/bash
# Build "NTFS Drives.app" (the menu bar front end) and its icons. No sudo, no Xcode needed.
# Output: .build/NTFS Drives.app  and  .build/icons/{Volume,AppIcon}.icns

set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
B="$HERE/../.build"
APP="$B/NTFS Drives.app"

# Rebuilding changes the app's signature, and macOS then forgets the permissions
# you gave it — so only rebuild when a source file is newer than the app.
if [ -x "$APP/Contents/MacOS/NTFSDrives" ] &&
   [ -z "$(find "$HERE" "$HERE/../ntfsrw" "$HERE/../libexec" "$HERE/../share" "$B/stage" -type f \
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

cat >"$APP/Contents/Info.plist" <<'EOF'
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
    <key>CFBundleShortVersionString</key><string>0.8.1</string>
    <key>CFBundleVersion</key><string>10</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSRemovableVolumesUsageDescription</key><string>NTFS Drives reads and writes your external NTFS drives.</string>
    <key>NSAppleEventsUsageDescription</key><string>NTFS Drives asks Finder to open your drive in your usual view.</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

codesign --force --sign - "$APP" >/dev/null 2>&1
echo "Built $APP"
