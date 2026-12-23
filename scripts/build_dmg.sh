#!/bin/bash
# Build Saccade.app and package it as build/Saccade-<version>.dmg.   ./scripts/build_dmg.sh [--install]
# To distribute without Gatekeeper warnings: SIGN_ID="Developer ID Application: …" ./scripts/build_dmg.sh, then notarize.
set -euo pipefail
cd "$(dirname "$0")/.."
SIGN_ID="${SIGN_ID:--}"
(cd macos && command -v xcodegen >/dev/null && xcodegen -q || true)
nice xcodebuild -project macos/Saccade.xcodeproj -scheme Saccade -configuration Release -derivedDataPath build/release CODE_SIGN_IDENTITY="$SIGN_ID" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO -quiet build
APP=build/release/Build/Products/Release/Saccade.app
# A stable local identity keeps macOS approvals across updates; ad-hoc signatures change with every build.
KEYS="$HOME/Library/Application Support/Saccade-signing"
if [ "$SIGN_ID" = "-" ] && [ -f "$KEYS/signing.keychain-db" ]; then
  security unlock-keychain -p "$(cat "$KEYS/password")" "$KEYS/signing.keychain-db"
  ID=$(openssl x509 -in "$KEYS/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
  codesign -f --options runtime --entitlements macos/App/Saccade.entitlements -s "$ID" --keychain "$KEYS/signing.keychain-db" "$APP"
fi
codesign --verify --deep --strict "$APP"
V=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -ov -volname Saccade -srcfolder "$STAGE" -format ULFO "build/Saccade-$V.dmg"
hdiutil verify -quiet "build/Saccade-$V.dmg"
echo "build/Saccade-$V.dmg ($(du -h "build/Saccade-$V.dmg" | cut -f1 | tr -d ' '))"
if [ "${1:-}" = "--install" ]; then ditto "$APP" /Applications/Saccade.app && echo "Installed /Applications/Saccade.app"; fi
