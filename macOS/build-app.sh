#!/bin/bash
# Builds Legible.app (and the `legible` command-line tool) into macOS/dist/, ad-hoc signed.
# Usage: ./build-app.sh [--dmg] [--native]
#   --dmg     also make dist/Legible-<version>.dmg, an unsigned disk image for sharing
#   --native  build only for this Mac's architecture (faster); the default is a universal
#             binary that runs on both Apple silicon and Intel
# The version comes from the VERSION file next to this script.
# Needs the Xcode Command Line Tools (xcode-select --install) or Xcode, on macOS 14 or later.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="$(tr -d '[:space:]' < VERSION)"
[[ -n "$VERSION" ]] || { echo "VERSION is empty." >&2; exit 1; }
MAKE_DMG=0
NATIVE=0
for arg in "$@"; do
    case "$arg" in
        --dmg) MAKE_DMG=1 ;;
        --native) NATIVE=1 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done
BUNDLE_ID="com.matthewdeluxe.Legible"
DIST="dist"
APP="$DIST/Legible.app"

rm -rf "$APP" "$DIST/legible"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build

if [[ $NATIVE -eq 1 ]]; then
    echo "Building (release, this Mac's architecture)…"
    swift build -c release --product Legible
    swift build -c release --product legible-cli
    BIN="$(swift build -c release --show-bin-path)"
    cp "$BIN/Legible" "$APP/Contents/MacOS/Legible"
    cp "$BIN/legible-cli" "$DIST/legible"
else
    # One build per architecture, joined with lipo. This works with the Command Line Tools;
    # a single `swift build --arch arm64 --arch x86_64` needs full Xcode.
    for arch in arm64 x86_64; do
        echo "Building (release, $arch)…"
        swift build -c release --triple "$arch-apple-macosx14.0" --product Legible
        swift build -c release --triple "$arch-apple-macosx14.0" --product legible-cli
    done
    BIN_ARM="$(swift build -c release --triple arm64-apple-macosx14.0 --show-bin-path)"
    BIN_X86="$(swift build -c release --triple x86_64-apple-macosx14.0 --show-bin-path)"
    lipo -create "$BIN_ARM/Legible" "$BIN_X86/Legible" -output "$APP/Contents/MacOS/Legible"
    lipo -create "$BIN_ARM/legible-cli" "$BIN_X86/legible-cli" -output "$DIST/legible"
fi

# App icon, drawn by a script and packed into an .icns.
if [[ ! -f build/Legible.icns || Scripts/make-icon.swift -nt build/Legible.icns ]]; then
    echo "Drawing the icon…"
    swift Scripts/make-icon.swift build/icon.png >/dev/null
    rm -rf build/Legible.iconset && mkdir build/Legible.iconset
    for size in 16 32 128 256 512; do
        sips -z $size $size build/icon.png --out "build/Legible.iconset/icon_${size}x${size}.png" >/dev/null
        sips -z $((size * 2)) $((size * 2)) build/icon.png --out "build/Legible.iconset/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns build/Legible.iconset -o build/Legible.icns
fi
cp build/Legible.icns "$APP/Contents/Resources/Legible.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Legible</string>
    <key>CFBundleDisplayName</key><string>Legible</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>Legible</string>
    <key>CFBundleIconFile</key><string>Legible</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>MIT License</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>PDF Document</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key><array><string>com.adobe.pdf</string></array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Folder</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>None</string>
            <key>LSItemContentTypes</key><array><string>public.folder</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST

echo "Signing (ad hoc)…"
codesign --force --sign - --timestamp=none "$DIST/legible"
codesign --force --sign - --timestamp=none "$APP"

echo "Built $APP and $DIST/legible"

if [[ $MAKE_DMG -eq 1 ]]; then
    DMG="$DIST/Legible-$VERSION.dmg"
    STAGE="$(mktemp -d)"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    rm -f "$DMG"
    hdiutil create -volname "Legible $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
    rm -rf "$STAGE"
    echo "Built $DMG"
fi
