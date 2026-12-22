#!/bin/bash
# Make a code-signing certificate of your own for NTFS Drives, once.
#
#     tools/make-signing-cert.sh
#
# Why: without one the app is signed "ad hoc", its identity is the exact bytes
# of the build, and macOS forgets the permissions you gave it (removable
# volumes, controlling Finder) every time the app is rebuilt. Signed with a
# certificate, its identity is "com.ntfsrw.menu, signed by this certificate",
# which stays the same from build to build.
#
# What it does: makes a private key and a self-signed certificate named
# "NTFS Drives Local Signing" (valid 10 years, for code signing only) and puts
# both in your login keychain. Nothing leaves this Mac, and nobody else's Mac
# will trust it: an app signed with it is still an app from an unknown
# developer there. app/build-app.sh uses it from then on.
#
# It is also what a copy of the app knows an update by: a release
# (tools/make-release.sh) is only installed by copies signed with the same
# certificate. If you publish releases, keep this certificate and a backup of
# it (Keychain Access → export "NTFS Drives Local Signing" as a .p12 file). The first time, macOS asks whether
# codesign may use the key: choose "Always Allow". And the first build signed
# this way is one last change of identity: macOS asks for the permissions once
# more.
#
# To undo: delete "NTFS Drives Local Signing" (certificate and key) in
# Keychain Access. Builds are then signed ad hoc again.
#
# NTFSRW_SIGN_KEYCHAIN: a keychain file to use instead of the login keychain.

set -euo pipefail
NAME="NTFS Drives Local Signing"
KEYCHAIN="${NTFSRW_SIGN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
OPENSSL=/usr/bin/openssl          # the one macOS ships writes files that "security import" reads

[ -f "$KEYCHAIN" ] || { echo "No keychain at $KEYCHAIN" >&2; exit 1; }
if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "There already is a certificate named \"$NAME\" in that keychain. Nothing to do."
    exit 0
fi

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
chmod 700 "$T"
cat >"$T/cert.conf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 -config "$T/cert.conf" \
    -keyout "$T/key.pem" -out "$T/cert.pem" >/dev/null 2>&1
# the passphrase only protects this file for the moment it exists
PASS=$("$OPENSSL" rand -hex 16)
"$OPENSSL" pkcs12 -export -name "$NAME" -inkey "$T/key.pem" -in "$T/cert.pem" -out "$T/id.p12" -passout "pass:$PASS" >/dev/null 2>&1
security import "$T/id.p12" -k "$KEYCHAIN" -f pkcs12 -P "$PASS" -T /usr/bin/codesign >/dev/null

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -F "\"$NAME\"" >/dev/null; then
    echo "Made \"$NAME\"."
    echo "Now run app/build-app.sh (or install.sh). When macOS asks whether codesign"
    echo "may use the key, choose Always Allow."
else
    echo "The certificate was imported but is not usable for signing." >&2
    exit 1
fi
