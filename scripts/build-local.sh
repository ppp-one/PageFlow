#!/bin/bash
# Builds PageFlow.app with the Swift 6.1 Command Line Tools and the macOS 15
# SDK. Xcode is not needed.
#
# The app is sandboxed with no network entitlement, so macOS blocks all of its
# network connections. It is signed ad hoc, so it runs only on this Mac.
#
# Output: LocalBuild/PageFlow.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}"

BUNDLE_ID="com.raccoontechnologies.PageFlow.local"
APP_NAME="PageFlow"
SCRATCH=".build"
# PAGEFLOW_LOCAL_SNAPSHOT=1 builds a separate test app with its own sandbox
# container. It can save pictures of its own window; see LocalSnapshot.swift.
if [ "${PAGEFLOW_LOCAL_SNAPSHOT:-}" = "1" ]; then
    BUNDLE_ID="com.raccoontechnologies.PageFlow.snapshot"
    APP_NAME="PageFlowSnapshot"
    SCRATCH=".build-snapshot"
fi
VERSION="$(sed -n 's/.*MARKETING_VERSION = \(.*\);/\1/p' PageFlow.xcodeproj/project.pbxproj | head -1)"
BUILD="$(sed -n 's/.*CURRENT_PROJECT_VERSION = \(.*\);/\1/p' PageFlow.xcodeproj/project.pbxproj | head -1)"
ENTITLEMENTS="PageFlow/PageFlow.entitlements"
OUT="LocalBuild"
APP="$OUT/$APP_NAME.app"
# PAGEFLOW_STAGE=1 builds into LocalBuild/stage/ and leaves the app in
# LocalBuild/ alone. Use it while that app is open, then swap the two.
if [ "${PAGEFLOW_STAGE:-}" = "1" ]; then
    mkdir -p "$OUT/stage"
    APP="$OUT/stage/$APP_NAME.app"
fi

if /usr/libexec/PlistBuddy -c "Print :com.apple.security.network.client" "$ENTITLEMENTS" >/dev/null 2>&1 \
   || /usr/libexec/PlistBuddy -c "Print :com.apple.security.network.server" "$ENTITLEMENTS" >/dev/null 2>&1; then
    echo "error: $ENTITLEMENTS still grants network access" >&2
    exit 1
fi

echo "==> Writing sources with the default @MainActor"
python3 -I scripts/add-default-mainactor.py PageFlow "$OUT/Sources/PageFlow"

echo "==> Compiling (release)"
swift build -c release --scratch-path "$SCRATCH"
BIN_DIR="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/PageFlow" "$APP/Contents/MacOS/PageFlow"

sed -e "s/\$(EXECUTABLE_NAME)/PageFlow/" \
    -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$BUNDLE_ID/" \
    -e "s/\$(PRODUCT_NAME)/PageFlow/" \
    -e "s/\$(MARKETING_VERSION)/$VERSION/" \
    -e "s/\$(CURRENT_PROJECT_VERSION)/$BUILD/" \
    -e "s/\$(MACOSX_DEPLOYMENT_TARGET)/15.0/" \
    PageFlow/PageFlow-Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$APP/Contents/PkgInfo"

ICONSET="$OUT/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
SRC_ICONS="PageFlow/Assets.xcassets/AppIcon.appiconset"
for size in 16 32 128 256 512; do
    cp "$SRC_ICONS/icon_$size.png" "$ICONSET/icon_${size}x${size}.png"
    double=$((size * 2))
    cp "$SRC_ICONS/icon_$double.png" "$ICONSET/icon_${size}x${size}@2x.png" 2>/dev/null \
        || sips -z "$double" "$double" "$SRC_ICONS/icon_1024.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cp PageFlow/Resources/ThirdPartyNotices.txt "$APP/Contents/Resources/"

# The sandbox needs Info.plist bound to the signature, so sign the bundle.
codesign --force --sign - --options runtime --entitlements "$ENTITLEMENTS" "$APP"

# SwiftPM's generated code looks for its resource bundles at the top of the
# .app (Bundle.main.bundleURL). A bundle signature does not allow files there,
# so they are added after signing. They are data only (CSS, JS, fonts).
# Launch checks the executable and the bound Info.plist, not these files.
for bundle in "$BIN_DIR"/*.bundle; do
    name="$(basename "$bundle")"
    case "$name" in
        *MermaidPlayground*) continue ;;   # demo app resources, not used
    esac
    cp -R "$bundle" "$APP/$name"
done

echo "==> Checking the signature"
codesign -d --entitlements - --xml "$APP/Contents/MacOS/PageFlow" 2>/dev/null \
    | plutil -convert xml1 -o - - | grep -E "<key>" | sed 's/^/    /'
echo "Built $APP ($VERSION, build $BUILD)"
