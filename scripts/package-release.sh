#!/bin/sh
# Local release packaging script for iScreenBar Control.
# Signs with Developer ID (team B4BJ3QY8T2), submits for Apple notarization, staples,
# and writes a distributable zip + SHA-256 checksum under dist/.
#
# Required environment variables:
#   ISCREENBAR_SIGN_IDENTITY   Full Developer ID Application signing identity, e.g.:
#                              "Developer ID Application: Your Name (B4BJ3QY8T2)"
#   ISCREENBAR_NOTARY_PROFILE  Keychain profile name stored via `xcrun notarytool store-credentials`
#
# Optional environment variables:
#   ISCREENBAR_TEAM_ID         Defaults to B4BJ3QY8T2
#
# Usage:
#   ISCREENBAR_SIGN_IDENTITY="..." ISCREENBAR_NOTARY_PROFILE="..." ./scripts/package-release.sh
set -eu

cd "$(dirname "$0")/.."

if [ -z "${ISCREENBAR_SIGN_IDENTITY:-}" ]; then
  echo "ERROR: ISCREENBAR_SIGN_IDENTITY is not set." >&2
  echo "       Example: export ISCREENBAR_SIGN_IDENTITY=\"Developer ID Application: Name (B4BJ3QY8T2)\"" >&2
  exit 1
fi

if [ -z "${ISCREENBAR_NOTARY_PROFILE:-}" ]; then
  echo "ERROR: ISCREENBAR_NOTARY_PROFILE is not set." >&2
  echo "       Example: export ISCREENBAR_NOTARY_PROFILE=\"iscreenbar-notary\"" >&2
  exit 1
fi

TEAM_ID="${ISCREENBAR_TEAM_ID:-B4BJ3QY8T2}"
XCODEPROJ="iScreenBarControl.xcodeproj"
SCHEME="iScreenBarControl"
DERIVED_DATA="build/ReleaseDerivedData"
STAGE_DIR="build/ReleaseStage"
DIST_DIR="dist"
APP_NAME="iScreenBar Control.app"

echo "==> [1/6] Running unit tests..."
./scripts/build-app.sh --test

echo "==> [2/6] Building universal Release binary (arm64 + x86_64)..."
rm -rf "$DERIVED_DATA" "$STAGE_DIR"
mkdir -p "$STAGE_DIR" "$DIST_DIR"

xcodebuild build \
  -project "$XCODEPROJ" \
  -scheme "$SCHEME" \
  -configuration Release \
  -derivedDataPath "$DERIVED_DATA" \
  -destination "generic/platform=macOS" \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$ISCREENBAR_SIGN_IDENTITY" \
  ENABLE_HARDENED_RUNTIME=YES \
  OTHER_CODE_SIGN_FLAGS="--timestamp"

BUILT_APP="$DERIVED_DATA/Build/Products/Release/$APP_NAME"
STAGED_APP="$STAGE_DIR/$APP_NAME"
ditto "$BUILT_APP" "$STAGED_APP"

echo "==> [3/6] Re-signing bundle with hardened runtime and secure timestamp..."
codesign --force --deep --options runtime --timestamp \
  --sign "$ISCREENBAR_SIGN_IDENTITY" \
  "$STAGED_APP"
codesign --verify --deep --strict --verbose=2 "$STAGED_APP"

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$STAGED_APP/Contents/Info.plist")"
NOTARY_ZIP="$STAGE_DIR/iScreenBar-Control-notarize.zip"
FINAL_ZIP="$DIST_DIR/iScreenBar-Control-v${VERSION}-macOS.zip"

echo "==> [4/6] Submitting to Apple Notary Service (profile: $ISCREENBAR_NOTARY_PROFILE)..."
ditto -c -k --sequesterRsrc --keepParent "$STAGED_APP" "$NOTARY_ZIP"
xcrun notarytool submit "$NOTARY_ZIP" \
  --keychain-profile "$ISCREENBAR_NOTARY_PROFILE" \
  --wait

echo "==> [5/6] Stapling notarization ticket and verifying Gatekeeper..."
xcrun stapler staple "$STAGED_APP"
xcrun stapler validate "$STAGED_APP"
spctl --assess --type execute --verbose=4 "$STAGED_APP"

echo "==> [6/6] Creating final release archive: $FINAL_ZIP"
rm -f "$FINAL_ZIP" "$FINAL_ZIP.sha256"
ditto -c -k --sequesterRsrc --keepParent "$STAGED_APP" "$FINAL_ZIP"
shasum -a 256 "$FINAL_ZIP" > "$FINAL_ZIP.sha256"

echo "Release package ready:"
echo "  $FINAL_ZIP"
cat "$FINAL_ZIP.sha256"
