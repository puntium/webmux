#!/usr/bin/env bash
# Build the native macOS client and assemble mac/dist/webmux.app, signed.
# See docs/macos-client.md, mac/README.md and docs/signing.md › Signing on a Mac.
#
#   bundle.sh [--debug] [--zip] [--require-identity]
#     swift build (release unless --debug) with the app's scratch path, then
#     Contents/{MacOS,Info.plist,Resources} (+ Resources/payload, the server
#     payload the app pushes over ssh, from electron/payload when it exists —
#     `make payload-pack` builds it), then codesign.
#     --zip               also write mac/dist/webmux-<version>-arm64-mac.zip (ditto)
#     --require-identity  fail instead of falling back to an ad-hoc signature
#
# Signing identity: the certificate in $SIGN_PEM (default
# ~/.config/webmux/codesign.pem), found in the keychain by its SHA-1 —
# `mac/scripts/signing-setup.sh` puts it there, once per Mac. That gives a
# stable designated requirement, so Local Network and Keychain grants survive
# rebuilds and carry to other Macs' installs. Without it: ad hoc (`-s -`), a
# new identity per build.
set -euo pipefail

MAC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO="$(cd "$MAC/.." && pwd)"
PAYLOAD="${WEBMUX_PAYLOAD_SRC:-$REPO/electron/payload}"
SCRATCH="$MAC/.build-app"
CONFIG=release
ZIP=0
REQUIRE=0
SIGN_PEM="${SIGN_PEM:-$HOME/.config/webmux/codesign.pem}"
for a in "$@"; do
  case "$a" in
    --debug) CONFIG=debug ;;
    --zip) ZIP=1 ;;
    --require-identity) REQUIRE=1 ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "bundle.sh: unknown argument $a" >&2; exit 2 ;;
  esac
done

# Resolve the identity before the (slow) build so a missing one fails fast.
IDENTITY=-
if [ -f "$SIGN_PEM" ]; then
  SHA1="$(openssl x509 -in "$SIGN_PEM" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"
  if security find-identity -v -p codesigning | grep -q "$SHA1"; then
    IDENTITY="$SHA1"
  else
    echo "bundle.sh: certificate $SHA1 from $SIGN_PEM is not a valid codesigning identity in the keychain; run mac/scripts/signing-setup.sh" >&2
  fi
else
  echo "bundle.sh: no signing PEM at $SIGN_PEM" >&2
fi
if [ "$IDENTITY" = - ] && [ "$REQUIRE" = 1 ]; then
  echo "bundle.sh: --require-identity: refusing to build an ad-hoc signed app" >&2
  exit 1
fi

[ -d "$MAC/GhosttyKit.xcframework" ] || { echo "bundle.sh: mac/GhosttyKit.xcframework missing; run 'make mac-ghosttykit' first" >&2; exit 1; }

echo ">> swift build -c $CONFIG"
(cd "$MAC" && swift build -c "$CONFIG" --scratch-path "$SCRATCH" --product webmux)
BIN="$(cd "$MAC" && swift build -c "$CONFIG" --scratch-path "$SCRATCH" --show-bin-path)/webmux"
[ -x "$BIN" ] || { echo "bundle.sh: $BIN not built" >&2; exit 1; }

APP="$MAC/dist/webmux.app"
echo ">> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/webmux"
cp "$MAC/Resources/Info.plist" "$APP/Contents/Info.plist"
[ -f "$MAC/Resources/AppIcon.icns" ] && cp "$MAC/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# The server payload (payload.json + <platform>/payload.tar.gz), where
# Paths.findPayloadDir looks first inside a bundle: Contents/Resources/payload.
# The staging trees are build leftovers and stay out.
if [ -f "$PAYLOAD/payload.json" ]; then
  echo ">> payload from $PAYLOAD"
  mkdir -p "$APP/Contents/Resources/payload"
  cp "$PAYLOAD/payload.json" "$APP/Contents/Resources/payload/"
  for d in "$PAYLOAD"/*/; do
    [ -f "$d/payload.tar.gz" ] || continue
    k="$(basename "$d")"
    mkdir -p "$APP/Contents/Resources/payload/$k"
    cp "$d/payload.tar.gz" "$APP/Contents/Resources/payload/$k/"
  done
else
  echo "bundle.sh: no payload at $PAYLOAD (make payload-pack); the app will not be able to deploy a host" >&2
fi

# One Mach-O, no nested code: no --deep needed. A self-signed certificate
# has no Apple timestamp authority to talk to.
if [ "$IDENTITY" = - ]; then
  echo ">> codesign (ad hoc; identity changes per build)"
  codesign --force --sign - --entitlements "$MAC/Resources/webmux.entitlements" "$APP"
  SIGNED="ad-hoc signed"
else
  echo ">> codesign with $IDENTITY"
  codesign --force --sign "$IDENTITY" --timestamp=none \
    --entitlements "$MAC/Resources/webmux.entitlements" "$APP"
  SIGNED="signed with $IDENTITY"
fi
codesign --verify --strict --verbose=1 "$APP"
codesign --display --requirements - "$APP" 2>&1 | sed -n 's/^designated => /designated: /p'
echo "built: $APP ($CONFIG, $SIGNED)"

if [ "$ZIP" = 1 ]; then
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
  ZIPF="$MAC/dist/webmux-$VERSION-arm64-mac.zip"
  rm -f "$ZIPF"
  # ditto keeps the signature's extended attributes and symlinks; the .app is the only entry.
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIPF"
  echo "zipped: $ZIPF ($(du -h "$ZIPF" | cut -f1))"
fi
