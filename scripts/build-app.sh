#!/bin/sh
# Builds Lid Bloom.app into ./build. Use Xcode 27 with Swift Build to include
# both Control Center controls and the Shortcuts and Focus metadata.
#
#   scripts/build-app.sh
#
# Environment overrides:
#   VERSION          marketing version (default: 1.7.0)
#   BUILD_NUMBER     build number      (default: 226)
#   BUNDLE_ID        bundle identifier (default: com.assandhole.lidbloom)
#   SIGN_IDENTITY    codesign identity (default: "-", ad-hoc)
#   DEVELOPER_DIR    where the compiler and the SDK come from (default: what xcode-select names).
#                    On a Mac whose Xcode is older than its macOS, the Command Line Tools have the
#                    newer ones: DEVELOPER_DIR=/Library/Developer/CommandLineTools
set -eu

cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.7.0}"
BUILD_NUMBER="${BUILD_NUMBER:-226}"
BUNDLE_ID="${BUNDLE_ID:-com.assandhole.lidbloom}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

# actool, appintentsmetadataprocessor and xcodebuild are Xcode's alone. With DEVELOPER_DIR on the
# Command Line Tools, for their compiler and SDK, these three come from the Xcode xcode-select names.
XCODE_DIR="$(xcode-select -p)"
xcrun --find actool > /dev/null 2>&1 || XCODE_DIR="$(env -u DEVELOPER_DIR xcode-select -p)"
xcode_tool() { DEVELOPER_DIR="$XCODE_DIR" xcrun "$@"; }

# The app is put together in build/staging and moved to build/ only once it's whole and signed, and the
# last build is removed first. So a build that fails leaves no app there, rather than a half-made one
# or the one before it, for `open` or notarize.sh to pick up.
FINAL="build/Lid Bloom.app"
APP="build/staging/Lid Bloom.app"
APPEX="$APP/Contents/PlugIns/LidBloomControls.appex"
rm -rf "$FINAL" build/staging

# Fills in a template's $(BUNDLE_ID), $(VERSION) and $(BUILD_NUMBER).
fill() {
    sed -e "s/\$(BUNDLE_ID)/$BUNDLE_ID/g" \
        -e "s/\$(VERSION)/$VERSION/g" \
        -e "s/\$(BUILD_NUMBER)/$BUILD_NUMBER/g" \
        "$1" > "$2"
    plutil -lint "$2" >/dev/null
}

echo "==> Building release binary"
# SwiftPM's default build system records the deployment target (14.0) as the SDK the app was built
# with, so newer macOS treats it as an old app. Control Center's gallery then showed a blank icon for
# it (Xcode-built apps, which record the real SDK, are fine). So tell the linker the real SDK.
# The 14.0 must match `platforms` in Package.swift and LSMinimumSystemVersion in Resources/Info.plist.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
# Check the SDK before signing a release. The system uses the linked SDK
# version when deciding how to present Control Center controls.
OS_VERSION="$(sw_vers -productVersion)"
if [ "$SIGN_IDENTITY" != "-" ] && [ "${SDK_VERSION%%.*}" -lt "${OS_VERSION%%.*}" ] && [ "${ALLOW_OLD_SDK:-0}" != 1 ]; then
    echo "error: a release would be built with the macOS $SDK_VERSION SDK, which is older than this macOS ($OS_VERSION)." >&2
    echo "       If the Command Line Tools have a newer one, build with them:" >&2
    echo "       DEVELOPER_DIR=/Library/Developer/CommandLineTools (or set ALLOW_OLD_SDK=1)" >&2
    exit 1
fi
swift build -c release --product LidBloom \
    -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$SDK_VERSION"
BIN="$(swift build -c release --product LidBloom --show-bin-path)/LidBloom"
vtool -show-build "$BIN" | grep -q "sdk $SDK_VERSION" || { echo "error: $BIN doesn't record SDK $SDK_VERSION" >&2; exit 1; }

echo "==> Assembling $FINAL"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Lid Bloom"
fill Resources/Info.plist "$APP/Contents/Info.plist"
# Drawn by scripts/make-icon.swift. With Xcode's actool, it also goes in an asset catalog
# (CFBundleIconName), which newer parts of macOS, like Control Center's gallery, look for.
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
if xcode_tool --find actool > /dev/null 2>&1; then
    ASSETS="build/assets/Assets.xcassets"
    rm -rf build/assets
    mkdir -p "$ASSETS/AppIcon.appiconset"
    iconutil -c iconset Resources/AppIcon.icns -o build/assets/AppIcon.iconset
    cp build/assets/AppIcon.iconset/*.png "$ASSETS/AppIcon.appiconset/"
    {
        printf '{ "images": [\n'
        sep=""
        for size in 16 32 128 256 512; do
            for scale in 1 2; do
                [ "$scale" = 1 ] && file="icon_${size}x${size}.png" || file="icon_${size}x${size}@2x.png"
                printf '%s  { "idiom": "mac", "size": "%sx%s", "scale": "%sx", "filename": "%s" }' "$sep" "$size" "$size" "$scale" "$file"
                sep=",
"
            done
        done
        printf '\n], "info": { "version": 1, "author": "xcode" } }\n'
    } > "$ASSETS/AppIcon.appiconset/Contents.json"
    printf '{ "info": { "version": 1, "author": "xcode" } }\n' > "$ASSETS/Contents.json"
    xcode_tool actool --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 14.0 \
        --app-icon AppIcon --output-partial-info-plist build/assets/partial.plist \
        --output-format human-readable-text --errors "$ASSETS" > build/assets/actool.log 2>&1 \
        || { cat build/assets/actool.log >&2; exit 1; }
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$APP/Contents/Info.plist"
fi

# Control Center uses one WidgetKit extension for both toggles.
# The system needs its App Intents metadata, which Xcode's appintentsmetadataprocessor extracts from
# the constant values swiftc writes (the protocol list in Controls/const_extract_protocols.json is
# the one Xcode passes). It's an Apple-silicon-only app (the logo is on Apple silicon MacBooks), so arm64.
PROCESSOR="$(xcode_tool --find appintentsmetadataprocessor 2>/dev/null || true)"
SDK_MAJOR="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null | cut -d. -f1)"
if [ -n "$PROCESSOR" ] && [ "${SDK_MAJOR:-0}" -ge 26 ]; then
    echo "==> Building the Control Center control"
    OBJ="build/controls"
    TARGET="arm64-apple-macos26.0"
    SDK="$(xcrun --sdk macosx --show-sdk-path)"
    TOOLCHAIN="$(cd "$(dirname "$PROCESSOR")/../.." && pwd)"
    rm -rf "$OBJ"
    mkdir -p "$OBJ" "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"
    SOURCES="Controls/BacklightControl.swift Sources/LidBloomCore/ControlLink.swift"
    # Xcode 27's swiftc takes the protocol list as its own option. Xcode 26's doesn't know that one
    # ("unknown argument"), but its frontend takes the same list under another name.
    PROTOCOLS="-const-gather-protocols-list Controls/const_extract_protocols.json"
    # shellcheck disable=SC2086 # PROTOCOLS is an option and its value
    if xcrun swiftc $PROTOCOLS -typecheck - < /dev/null 2>&1 \
        | grep -q "unknown argument: '-const-gather-protocols-list'"; then
        PROTOCOLS="-Xfrontend -const-gather-protocols-file -Xfrontend Controls/const_extract_protocols.json"
    fi
    # shellcheck disable=SC2086 # SOURCES is a list, PROTOCOLS an option and its value
    xcrun swiftc -module-name LidBloomControls -O -whole-module-optimization -swift-version 6 \
        -sdk "$SDK" -target "$TARGET" -application-extension -parse-as-library \
        -emit-const-values-path "$OBJ/LidBloomControls.swiftconstvalues" \
        $PROTOCOLS \
        -Xlinker -application_extension -Xlinker -e -Xlinker _NSExtensionMain \
        -o "$APPEX/Contents/MacOS/LidBloomControls" $SOURCES
    fill Controls/Info.plist "$APPEX/Contents/Info.plist"
    xcode_tool actool --compile "$APPEX/Contents/Resources" --platform macosx --minimum-deployment-target 26.0 \
        --output-format human-readable-text --warnings --errors Controls/ControlIcons.xcassets > "$OBJ/actool.log" 2>&1 \
        || { cat "$OBJ/actool.log" >&2; exit 1; }
    test -s "$APPEX/Contents/Resources/Assets.car"
    # shellcheck disable=SC2086 # one source per line
    printf '%s\n' $SOURCES > "$OBJ/sources.txt"
    echo "$OBJ/LidBloomControls.swiftconstvalues" > "$OBJ/constvalues.txt"
    : > "$OBJ/none.txt"
    DEVELOPER_DIR="$XCODE_DIR" "$PROCESSOR" --toolchain-dir "$TOOLCHAIN" --module-name LidBloomControls --sdk-root "$SDK" \
        --xcode-version "$(xcode_tool xcodebuild -version | awk '/Build version/ { print $3 }')" \
        --platform-family macOS --deployment-target 26.0 --target-triple "$TARGET" \
        --bundle-identifier "$BUNDLE_ID.Controls" --output "$APPEX/Contents/Resources" \
        --binary-file "$APPEX/Contents/MacOS/LidBloomControls" --source-file-list "$OBJ/sources.txt" \
        --swift-const-vals-list "$OBJ/constvalues.txt" --metadata-file-list "$OBJ/none.txt" \
        --static-metadata-file-list "$OBJ/none.txt" --compile-time-extraction --deployment-aware-processing \
        --no-app-shortcuts-localization > "$OBJ/metadata.log" 2>&1 \
        || { cat "$OBJ/metadata.log" >&2; exit 1; }
    test -d "$APPEX/Contents/Resources/Metadata.appintents" \
        || { echo "error: no App Intents metadata (see $OBJ/metadata.log)" >&2; exit 1; }
    fill Controls/Controls.entitlements "$OBJ/Controls.entitlements"

    # SwiftPM emits the main app's intent constants but doesn't package them
    # when the executable is wrapped in a .app by this script.
    echo "==> Packaging Shortcuts and the Focus filter"
    MAIN_VALUES="$(find .build -path '*/Release/*' -name 'LidBloom-primary.swiftconstvalues' -print -quit)"
    if [ -z "$MAIN_VALUES" ]; then
        echo "error: SwiftPM didn't emit the app intent constants. Use Xcode 27 with Swift Build." >&2
        exit 1
    fi
    printf '%s\n' "$MAIN_VALUES" > "$OBJ/main-values.txt"
    printf '%s\n' Sources/LidBloom/*.swift > "$OBJ/main-sources.txt"
    DEVELOPER_DIR="$XCODE_DIR" "$PROCESSOR" --toolchain-dir "$TOOLCHAIN" --module-name LidBloom --sdk-root "$SDK" \
        --xcode-version "$(xcode_tool xcodebuild -version | awk '/Build version/ { print $3 }')" \
        --platform-family macOS --deployment-target 14.0 --target-triple arm64-apple-macos14.0 \
        --bundle-identifier "$BUNDLE_ID" --output "$APP/Contents/Resources" \
        --binary-file "$APP/Contents/MacOS/Lid Bloom" --source-file-list "$OBJ/main-sources.txt" \
        --swift-const-vals-list "$OBJ/main-values.txt" --metadata-file-list "$OBJ/none.txt" \
        --static-metadata-file-list "$OBJ/none.txt" --compile-time-extraction --deployment-aware-processing \
        --no-app-shortcuts-localization > "$OBJ/app-metadata.log" 2>&1 \
        || { cat "$OBJ/app-metadata.log" >&2; exit 1; }
    test -s "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata" \
        || { cat "$OBJ/app-metadata.log" >&2; exit 1; }
elif [ "$SIGN_IDENTITY" != "-" ] && [ "${ALLOW_NO_CONTROLS:-0}" != 1 ]; then
    echo "error: a release would be missing the Control Center control: it needs Xcode 26 or later" >&2
    echo "       (select it with xcode-select, or set ALLOW_NO_CONTROLS=1 to build without it)" >&2
    exit 1
else
    echo "==> Leaving out the Control Center control (it needs Xcode 26 or later)"
fi

echo "==> Signing ($SIGN_IDENTITY)"
# Always with the hardened runtime (notarization requires it), so ad-hoc test builds run
# the same way as signed releases. A real identity also gets a secure timestamp.
# Inside out: the extension, with its sandbox, then the app around it.
if [ "$SIGN_IDENTITY" = "-" ]; then TIMESTAMP="--timestamp=none"; else TIMESTAMP="--timestamp"; fi
if [ -d "$APPEX" ]; then
    codesign --force --sign "$SIGN_IDENTITY" --options runtime "$TIMESTAMP" \
        --entitlements build/controls/Controls.entitlements "$APPEX"
fi
codesign --force --sign "$SIGN_IDENTITY" --options runtime "$TIMESTAMP" "$APP"
codesign --verify --strict --deep "$APP"
mv "$APP" "$FINAL"
rmdir build/staging

echo "==> Built $FINAL ($VERSION, build $BUILD_NUMBER)"
