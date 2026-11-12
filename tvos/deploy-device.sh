#!/bin/sh
# Build, sign, install, and launch Kitchen Display TV on the real Apple TV.
# Usage: ./deploy-device.sh
#
# Safe from any checkout or git worktree: the build goes into THIS folder's build/dd-device (gitignored), the app
# installed is the one just built there, and any install failure stops the script before the launch (so an old
# build on the TV can never look like a fresh deploy).
set -e
cd "$(dirname "$0")"

DEVICE_ID="1E4E3F1F-DB68-5049-AFB7-244A8E91C5C5"   # Living Room Apple TV
BUNDLE_ID="com.nikolaus.kitchendisplay.tv"
SCHEME="KitchenDisplayTV"
# Release by default: the Aquarium simulates fish, plants and caustics on the CPU every frame, and an unoptimized
# Debug build runs that several times slower (the frame budget was measured on optimized builds only).
# CONFIG=Debug ./deploy-device.sh for a debuggable build.
CONFIG="${CONFIG:-Release}"
DD="$PWD/build/dd-device"
mkdir -p build
LOG="$PWD/build/deploy-$(date +%Y%m%d-%H%M%S).log"

echo "==> Checkout: $PWD"
echo "    git HEAD: $(git rev-parse --short HEAD 2>/dev/null || echo '?') ($(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?'))$(git diff --quiet 2>/dev/null || echo ', uncommitted changes')"
echo "    log: $LOG"

echo "==> Generating project"
xcodegen generate >>"$LOG" 2>&1

# Build with the GENERIC device destination so xcodebuild does NOT try to
# prepare/connect the physical Apple TV (which times out if the device is in a
# "needs to be unlocked / preparation errors" state). We install separately
# via devicectl below, which is more robust.
echo "==> Building + signing for device (generic, $CONFIG)"
xcodebuild -project KitchenDisplayTV.xcodeproj -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -destination "generic/platform=tvOS" \
  -derivedDataPath "$DD" \
  -allowProvisioningUpdates \
  build >>"$LOG" 2>&1 || { tail -25 "$LOG"; exit 1; }
echo "    BUILD SUCCEEDED"

APP="$DD/Build/Products/$CONFIG-appletvos/$SCHEME.app"
test -d "$APP" || { echo "No app at $APP"; exit 1; }
echo "==> App: $APP"
echo "    built: $(stat -f '%Sm' "$APP/$SCHEME" 2>/dev/null || stat -f '%Sm' "$APP")"

echo "==> Installing to Apple TV"
xcrun devicectl device install app --device "$DEVICE_ID" "$APP" >>"$LOG" 2>&1 || { echo "INSTALL FAILED:"; tail -25 "$LOG"; exit 1; }
grep -E "App installed|bundleID" "$LOG" | tail -3 || true

echo "==> Launching"
xcrun devicectl device process launch --device "$DEVICE_ID" "$BUNDLE_ID" >>"$LOG" 2>&1 || { echo "LAUNCH FAILED:"; tail -15 "$LOG"; exit 1; }
grep -iE "Launched" "$LOG" | tail -1 || true

echo "==> Done."
