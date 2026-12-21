#!/bin/bash
# Build the open-source ntfs-3g driver against macFUSE. No sudo needed.
# Output: .build/stage/{ntfs-3g,mkntfs,ntfsfix,ntfslabel,ntfsinfo,ntfsprobe,ntfsfind,ntfsbde}

set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
B="$HERE/.build"
VER=2026.9.28
SHA=8a75293f07bf40df5701d296de32a4cb0e46d6ae135abb4f41b438df9868a390
URL="https://github.com/tuxera/ntfs-3g/archive/refs/tags/$VER.tar.gz"
SRC="$B/src/ntfs-3g-$VER"

# BitLocker support: dislocker + Mbed TLS, as static libraries the driver links.
"$HERE/build-bde.sh"
BDE="$B/bde"

for t in autoconf automake glibtoolize pkg-config; do
    command -v "$t" >/dev/null || { echo "Missing $t — run: brew install autoconf automake libtool pkgconf" >&2; exit 1; }
done

# macFUSE headers: the installed copy, or one unpacked from the installer by hand.
if [ -f /usr/local/include/fuse/fuse.h ]; then FUSE_ROOT=/usr/local
elif [ -f "$B/macfuse-pkg/x/Core.pkg/Payload/usr/local/include/fuse/fuse.h" ]; then
    FUSE_ROOT="$B/macfuse-pkg/x/Core.pkg/Payload/usr/local"
else
    echo "macFUSE headers not found — run: brew install --cask macfuse" >&2; exit 1
fi

mkdir -p "$B/src"
# Extract and patch together, so the patches are applied exactly once on a clean
# tree. (They cannot be re-checked one by one afterwards: macos-bitlocker edits
# the same hunks as macos-raw-device, so once it is on, raw-device no longer
# reverse-applies, and a naive "is it applied?" test misfires.) Re-extract when
# a patch has changed, tracked by a checksum stamp.
PATCH_ORDER="macos-no-fuseblk macos-volicon-env macos-hidden-flag macos-raw-device macos-bitlocker macos-whole-dirents macos-no-case-twins"
patch_sum=$(cat $(for n in $PATCH_ORDER; do echo "$HERE/patches/$n.patch"; done) | shasum -a 256 | cut -d' ' -f1)
if [ ! -f "$SRC/.patched" ] || [ "$(cat "$SRC/.patched" 2>/dev/null)" != "$patch_sum" ]; then
    rm -rf "$SRC"
    if [ ! -f "$B/src/ntfs-3g.tar.gz" ]; then
        curl -fsSL -o "$B/src/ntfs-3g.tar.gz" "$URL"
        echo "$SHA  $B/src/ntfs-3g.tar.gz" | shasum -a 256 -c -
    fi
    tar -xzf "$B/src/ntfs-3g.tar.gz" -C "$B/src"
    cd "$SRC"
    # Let ntfs-3g mount a disk device without being root, and read BitLocker
    # volumes (see patches/README). Order matters.
    for name in $PATCH_ORDER; do patch -p1 -s <"$HERE/patches/$name.patch"; done
    echo "$patch_sum" >"$SRC/.patched"
fi

cd "$SRC"
export FUSE_MODULE_CFLAGS="-I$FUSE_ROOT/include/fuse -D_FILE_OFFSET_BITS=64"
export FUSE_MODULE_LIBS="-L$FUSE_ROOT/lib -lfuse -pthread"
# The driver's I/O layer includes dislocker and links it (and its crypto).
export CPPFLAGS="-I$BDE/include ${CPPFLAGS:-}"
export LDFLAGS="-L$BDE/lib ${LDFLAGS:-}"
export LIBS="-ldislocker -lmbedcrypto -liconv ${LIBS:-}"
[ -f configure ] || ./autogen.sh >"$B/autogen.log" 2>&1
[ -f Makefile ] || ./configure --prefix=/usr/local/ntfs-rw --exec-prefix=/usr/local/ntfs-rw \
    --with-fuse=external --disable-shared --enable-static --disable-ldconfig --disable-crypto \
    >"$B/configure.log" 2>&1
make -j"$(sysctl -n hw.ncpu)" >"$B/make.log" 2>&1 || { tail -30 "$B/make.log" >&2; exit 1; }

rm -rf "$B/stage"; mkdir -p "$B/stage"
cp src/ntfs-3g ntfsprogs/mkntfs ntfsprogs/ntfsfix ntfsprogs/ntfslabel ntfsprogs/ntfsinfo "$B/stage/"
cp src/ntfs-3g.probe "$B/stage/ntfsprobe"       # tells why a volume cannot be mounted read-write
# our own tool on top of the library: find files by name from the file table
cc -O2 -Wall -Wextra -DHAVE_CONFIG_H -I. -Iinclude/ntfs-3g -o "$B/stage/ntfsfind" "$HERE/tools/ntfsfind.c" \
    libntfs-3g/.libs/libntfs-3g.a -L"$BDE/lib" -ldislocker -lmbedcrypto -liconv -framework CoreFoundation
# our BitLocker detect/unlock helper (uses dislocker directly)
cc -O2 -Wall -Wextra -I"$BDE/include" -o "$B/stage/ntfsbde" "$HERE/tools/ntfsbde.c" \
    -L"$BDE/lib" -ldislocker -lmbedcrypto -liconv
echo "Built ntfs-3g $VER → $B/stage"
