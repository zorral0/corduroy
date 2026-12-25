#!/bin/zsh
# Builds the iPhone app and opens it in a simulator, with any days from "Ski days" loaded.
# Usage: tools/test-phone.sh [app arguments]   NO_BUILD=1 skips the build. FRESH=1 empties the logbook first. PHONE=<simulator id> picks one.
cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}; P=${PHONE:-booted}; ID=local.corduroy.phone
mkdir -p build
if [ -z "$NO_BUILD" ]; then
  xcodebuild -project iOS/Corduroy.xcodeproj -scheme Corduroy -destination 'generic/platform=iOS Simulator' -derivedDataPath .build-ios -configuration Debug SWIFT_OPTIMIZATION_LEVEL=-O ONLY_ACTIVE_ARCH=YES ARCHS=arm64 build > build/phone-build.log 2>&1 || { grep -E "error:" build/phone-build.log | sort -u | head -40; exit 1; }
  xcrun simctl install "$P" .build-ios/Build/Products/Debug-iphonesimulator/Corduroy.app || exit 1
  sleep 3 # the simulator closes an app that opens while it is still finishing the install
fi
D="$(xcrun simctl get_app_container "$P" $ID data)/Documents"
[ -n "$FRESH" ] && rm -rf "$D/Days"
mkdir -p "$D/Inbox" && cp "Ski days"/*.slopes "$D/Inbox/" 2>/dev/null
xcrun simctl launch --terminate-running-process "$P" $ID "$@"
