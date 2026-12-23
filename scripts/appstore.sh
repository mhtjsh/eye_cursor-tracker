#!/bin/bash
# Archive the App Store build and upload it to App Store Connect.
#   TEAM_ID=ABCDE12345 ./scripts/appstore.sh            check: archive and export a signed package, no upload
#   TEAM_ID=ABCDE12345 ./scripts/appstore.sh --upload   the same, then upload
# Needs Xcode signed in to a paid Apple Developer account (Xcode › Settings › Accounts).
set -euo pipefail
cd "$(dirname "$0")/.."
: "${TEAM_ID:?Set TEAM_ID to your 10-character Apple team ID (developer.apple.com/account, Membership details)}"
command -v xcodegen >/dev/null || { echo "Install xcodegen first: brew install xcodegen"; exit 1; }
(cd macos && xcodegen -q) # picks up a new build number from project.yml
DEST=export; [ "${1:-}" = "--upload" ] && DEST=upload
OUT=build/appstore; rm -rf "$OUT"; mkdir -p "$OUT"
nice xcodebuild -quiet -project macos/Saccade.xcodeproj -scheme Saccade -configuration AppStore -destination "generic/platform=macOS" \
  -archivePath "$OUT/Saccade.xcarchive" -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" archive
xattr -cr "$OUT/Saccade.xcarchive" # App Store Connect rejects quarantine attributes
cat > "$OUT/options.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>method</key><string>app-store-connect</string><key>destination</key><string>$DEST</string><key>teamID</key><string>$TEAM_ID</string><key>signingStyle</key><string>automatic</string><key>uploadSymbols</key><true/></dict></plist>
P
xcodebuild -exportArchive -archivePath "$OUT/Saccade.xcarchive" -exportOptionsPlist "$OUT/options.plist" -exportPath "$OUT/export" -allowProvisioningUpdates
[ "$DEST" = upload ] && echo "Uploaded. It appears in App Store Connect › TestFlight after processing." || { ls -la "$OUT/export"; echo "Package is ready. Run again with --upload to send it."; }
