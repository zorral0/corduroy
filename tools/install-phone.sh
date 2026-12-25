#!/bin/zsh
# Builds the app for a real iPhone and installs it over the cable.
# First: sign in to Xcode (Settings, Apple Accounts), and turn on Developer Mode on the phone.
# Usage: tools/install-phone.sh   TEAM=<team id> picks a team. SMALL=1 leaves out the Watch app, for when signing refuses it.
cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
mkdir -p build
U=$(xcrun devicectl list devices 2>/dev/null | grep -v simulated | grep -oE '[0-9A-F]{8}-[0-9A-F]{16}' | head -1)
[ -n "$U" ] || { echo "No iPhone found. Plug it in and unlock it."; exit 1; }
TEAM=${TEAM:-$(defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null | grep -oE 'teamID = "?[A-Z0-9]{10}' | grep -oE '[A-Z0-9]{10}$' | head -1)}
[ -n "$TEAM" ] || { echo "Xcode isn't signed in yet. Open Xcode, Settings, Apple Accounts."; exit 1; }
PROJECT=iOS/Corduroy.xcodeproj
if [ -n "$SMALL" ]; then
  PROJECT=iOS/Small.xcodeproj; rm -rf $PROJECT; cp -R iOS/Corduroy.xcodeproj $PROJECT
  python3 -I tools/without-watch.py $PROJECT/project.pbxproj || exit 1
fi
xcodebuild -project $PROJECT -scheme Corduroy -destination "id=$U" -derivedDataPath .build-phone -configuration Release \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM="$TEAM" build > build/install.log 2>&1 \
  || { grep -E "error:" build/install.log | sort -u | head -20; exit 1; }
xcrun devicectl device install app --device "$U" .build-phone/Build/Products/Release-iphoneos/Corduroy.app 2>&1 | grep -E "bundleID|rror" 
