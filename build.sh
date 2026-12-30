#!/bin/bash
set -Eeuo pipefail

cd "$(dirname "$0")"
APP="KeySwitch.app"
EXECUTABLE="$APP/Contents/MacOS/KeySwitch"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

[[ "$(uname -s)" == "Darwin" ]] || fail "This app must be built on macOS."
command -v swiftc >/dev/null 2>&1 || fail "Swift compiler not found. Install Xcode Command Line Tools with: xcode-select --install"
command -v codesign >/dev/null 2>&1 || fail "codesign is unavailable. Install Xcode Command Line Tools."

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

/usr/bin/plutil -lint "$APP/Contents/Info.plist"

echo "Compiling KeySwitch..."
swiftc -O \
  -framework Cocoa \
  -framework Carbon \
  -framework ApplicationServices \
  Sources/main.swift \
  -o "$EXECUTABLE"

[[ -s "$EXECUTABLE" ]] || fail "The executable was not created or is empty."
chmod 755 "$EXECUTABLE"

# Ad-hoc signing is intended for local development/testing, not distribution.
# Pin the designated requirement to the bundle identifier instead of the code hash,
# so macOS Accessibility permission survives rebuilds of the binary.
echo "Signing app bundle..."
codesign --force --deep --sign - \
  --requirements '=designated => identifier "ir.keyswitch.app"' \
  --timestamp=none "$APP"

echo "Verifying app bundle..."
codesign --verify --deep --strict --verbose=2 "$APP"

[[ -x "$EXECUTABLE" ]] || fail "The app executable is missing or not executable."
/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist" >/dev/null

INSTALLED_APP="/Applications/$APP"
if [[ -w /Applications ]]; then
  echo "Installing to /Applications..."
  pkill -x KeySwitch >/dev/null 2>&1 || true
  sleep 0.5
  rm -rf "$INSTALLED_APP"
  ditto "$APP" "$INSTALLED_APP"
  codesign --verify --deep --strict --verbose=2 "$INSTALLED_APP"
  printf '\nSUCCESS: %s\n' "$INSTALLED_APP"
  printf 'Next: open "%s"\n' "$INSTALLED_APP"
else
  printf '\nSUCCESS: %s\n' "$PWD/$APP"
  printf 'Next: open "%s"\n' "$PWD/$APP"
fi
