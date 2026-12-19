#!/bin/bash
# Build the open-source BitLocker library (dislocker) and the crypto it needs
# (Mbed TLS), as static libraries the ntfs-3g driver links against so it can
# read and write a BitLocker-encrypted NTFS drive once it is unlocked.
# No sudo, no Xcode, no cmake needed.
#
# Output:
#   .build/bde/lib/{libdislocker.a,libmbedcrypto.a}
#   .build/bde/include/…            (dislocker + Mbed TLS headers)
#
# build.sh calls this; it can also be run on its own.

set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
B="$HERE/.build/bde"

DIS_VER=0.7.4
DIS_SHA=c39261727a4993af13f90beec5ce1b56932f8a6d813df26e437ed0a668cf4141
DIS_URL="https://github.com/Aorimn/dislocker/archive/refs/tags/v$DIS_VER.tar.gz"

MBED_VER=3.6.8
MBED_SHA=bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b
MBED_URL="https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$MBED_VER/mbedtls-$MBED_VER.tar.bz2"

DIS_SRC="$B/src/dislocker-$DIS_VER"
MBED_SRC="$B/src/mbedtls-$MBED_VER"

# Everything built already and up to date? Then do nothing.
if [ -f "$B/lib/libdislocker.a" ] && [ -f "$B/lib/libmbedcrypto.a" ] &&
   [ "$B/lib/libdislocker.a" -nt "$HERE/build-bde.sh" ]; then
    echo "Up to date: $B/lib"; exit 0
fi

mkdir -p "$B/src" "$B/lib" "$B/include"

fetch() {   # url  sha256  tarball  srcdir  flag(z|j)
    local url="$1" sha="$2" tgz="$B/src/$3" dir="$4" flag="$5"
    if [ ! -d "$dir" ]; then
        [ -f "$tgz" ] || curl -fsSL -o "$tgz" "$url"
        echo "$sha  $tgz" | shasum -a 256 -c -
        tar "-x${flag}f" "$tgz" -C "$B/src"
    fi
}
fetch "$DIS_URL" "$DIS_SHA" "dislocker.tar.gz" "$DIS_SRC" z
fetch "$MBED_URL" "$MBED_SHA" "mbedtls.tar.bz2" "$MBED_SRC" j

# --- Mbed TLS: just the crypto library (AES, SHA-256, XTS), static ----------
if [ ! -f "$MBED_SRC/library/libmbedcrypto.a" ]; then
    make -C "$MBED_SRC/library" libmbedcrypto.a -j"$(sysctl -n hw.ncpu)" \
        CFLAGS="-O2" >"$B/mbedtls-make.log" 2>&1 || { tail -30 "$B/mbedtls-make.log" >&2; exit 1; }
fi

# --- dislocker: the BitLocker library, static -------------------------------
# Built by hand (its CMake build makes a shared library and command-line tools
# we do not need). The source list is dislocker's own, from src/CMakeLists.txt.
ARCH="$(uname -m)"
DEFS=(-DPROGNAME='"dislocker"' -DAUTHOR='"Aorimn"' -DVERSION="\"$DIS_VER\""
      -D_FILE_OFFSET_BITS=64 -D__OS='"Darwin"' -D__DARWIN
      -D__ARCH="\"$ARCH\"" -D__ARCH_X86_64)
INC=(-I"$DIS_SRC/include" -I"$DIS_SRC/include/dislocker/encryption/mbedtls" -I"$MBED_SRC/include")
SRCS="dislocker.c common.c config.c xstd/xstdio.c xstd/xstdlib.c
      metadata/datums.c metadata/metadata.c metadata/vmk.c metadata/fvek.c
      metadata/extended_info.c metadata/guid.c metadata/print_metadata.c
      accesses/stretch_key.c accesses/accesses.c accesses/rp/recovery_password.c
      accesses/user_pass/user_pass.c accesses/bek/bekfile.c
      encryption/encommon.c encryption/decrypt.c encryption/encrypt.c
      encryption/diffuser.c encryption/crc32.c encryption/aes-xts.c
      ntfs/clock.c ntfs/encoding.c inouts/inouts.c inouts/prepare.c inouts/sectors.c"

OBJ="$B/obj"; rm -rf "$OBJ"; mkdir -p "$OBJ"
for f in $SRCS; do
    o="$OBJ/$(echo "$f" | tr '/' '_' | sed 's/\.c$/.o/')"
    cc -O2 -c "${DEFS[@]}" "${INC[@]}" -o "$o" "$DIS_SRC/src/$f"
done
ar rcs "$B/lib/libdislocker.a" "$OBJ"/*.o
cp "$MBED_SRC/library/libmbedcrypto.a" "$B/lib/"

# Headers the driver's I/O layer includes.
rm -rf "$B/include/dislocker" "$B/include/mbedtls" "$B/include/psa"
cp -R "$DIS_SRC/include/dislocker" "$B/include/"
cp -R "$MBED_SRC/include/mbedtls" "$MBED_SRC/include/psa" "$B/include/"

echo "Built BitLocker libraries → $B/lib"
