#!/bin/sh
# Build (and optionally test) iScreenBar Control using xcodebuild.
# Usage:
#   ./scripts/build-app.sh           # Universal Release build (ad-hoc signed)
#   ./scripts/build-app.sh --test    # Run unit tests (Debug)
#   CONFIGURATION=Debug ./scripts/build-app.sh
set -eu

cd "$(dirname "$0")/.."

XCODEPROJ="iScreenBarControl.xcodeproj"
SCHEME="iScreenBarControl"
DERIVED_DATA="${DERIVED_DATA:-build/DerivedData}"
XCCATALOG="Sources/iScreenBarControl/Resources/Assets.xcassets"

# Keep Asset Catalog synced with generated outputs under assets/
rm -rf "$XCCATALOG/AppIcon.appiconset"
cp -R assets/AppIcon.appiconset "$XCCATALOG/AppIcon.appiconset"
cp assets/menubar-icon-on.svg "$XCCATALOG/MenuBarIconOn.imageset/menubar-icon-on.svg"
cp assets/menubar-icon-off.svg "$XCCATALOG/MenuBarIconOff.imageset/menubar-icon-off.svg"
cp assets/menubar-icon-disconnected.svg "$XCCATALOG/MenuBarIconDisconnected.imageset/menubar-icon-disconnected.svg"

if [ "${1:-}" = "--test" ]; then
  HOST_ARCH="$(uname -m)"
  xcodebuild test \
    -project "$XCODEPROJ" \
    -scheme "$SCHEME" \
    -configuration Debug \
    -derivedDataPath "$DERIVED_DATA" \
    -destination "platform=macOS,arch=$HOST_ARCH" \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGNING_REQUIRED=YES
  exit 0
fi

CONFIG="${CONFIGURATION:-Release}"
if [ "$CONFIG" = "Release" ]; then
  set -- -destination "generic/platform=macOS" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO
else
  HOST_ARCH="$(uname -m)"
  set -- -destination "platform=macOS,arch=$HOST_ARCH" ONLY_ACTIVE_ARCH=YES
fi

xcodebuild build \
  -project "$XCODEPROJ" \
  -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -derivedDataPath "$DERIVED_DATA" \
  "$@" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=YES

APP_SRC="$DERIVED_DATA/Build/Products/$CONFIG/iScreenBar Control.app"
mkdir -p build
rm -rf "build/iScreenBar Control.app"
cp -R "$APP_SRC" "build/iScreenBar Control.app"
echo "Built: build/iScreenBar Control.app"
