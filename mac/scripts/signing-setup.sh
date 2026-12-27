#!/usr/bin/env bash
# One-time, per Mac: make the webmux signing certificate usable by Apple's
# codesign, so `make mac-client` signs with a stable identity. See
# docs/signing.md › Signing on a Mac.
#
#   signing-setup.sh [PEM]    PEM defaults to $SIGN_PEM or ~/.config/webmux/codesign.pem
#
# Imports the PEM's private key + certificate into the login keychain (key
# usable by /usr/bin/codesign without a prompt), then marks the self-signed
# certificate trusted for code signing (macOS asks for your password once).
# The PEM stays the master copy; the keychain holds a copy. Idempotent.
set -euo pipefail

PEM="${1:-${SIGN_PEM:-$HOME/.config/webmux/codesign.pem}}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
[ -f "$PEM" ] || { echo "signing-setup.sh: no PEM at $PEM (docs/signing.md › Setting up a build host)" >&2; exit 1; }

SHA1="$(openssl x509 -in "$PEM" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"
CN="$(openssl x509 -in "$PEM" -noout -subject -nameopt multiline | sed -n 's/^ *commonName *= *//p')"
echo ">> certificate $CN ($SHA1)"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
openssl x509 -in "$PEM" -out "$TMP/cert.pem"

if security find-identity "$KEYCHAIN" | grep -q "$SHA1"; then
  echo ">> identity already in the login keychain"
else
  # /usr/bin/openssl (LibreSSL) writes a PKCS#12 that `security import` reads;
  # OpenSSL 3+'s defaults (AES/PBKDF2) are not always accepted.
  PASS="$(uuidgen)"
  /usr/bin/openssl pkcs12 -export -inkey "$PEM" -in "$TMP/cert.pem" \
    -name "$CN" -passout "pass:$PASS" -out "$TMP/id.p12"
  security import "$TMP/id.p12" -k "$KEYCHAIN" -f pkcs12 -P "$PASS" -T /usr/bin/codesign
  echo ">> imported into $KEYCHAIN"
fi

if security find-identity -v -p codesigning "$KEYCHAIN" | grep -q "$SHA1"; then
  echo ">> already trusted for code signing"
else
  echo ">> trusting the certificate for code signing (macOS asks for your password)"
  security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem"
fi

security find-identity -v -p codesigning "$KEYCHAIN" | grep "$SHA1"
echo "ready: make mac-client signs with $SHA1"
