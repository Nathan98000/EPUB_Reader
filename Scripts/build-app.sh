#!/bin/zsh
# Builds a release binary and assembles "EPUB Reader.app" in ./dist.
set -euo pipefail

cd "$(dirname "$0")/.."

echo "Building release binary…"
swift build -c release

APP="dist/EPUB Reader.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp .build/release/EPUBReader "$APP/Contents/MacOS/EPUB Reader"

if [[ ! -f Assets/AppIcon.icns ]]; then
    ./Scripts/make-icon.sh
fi
cp Assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>EPUB Reader</string>
    <key>CFBundleIdentifier</key>
    <string>org.epubreader.app</string>
    <key>CFBundleName</key>
    <string>EPUB Reader</string>
    <key>CFBundleDisplayName</key>
    <string>EPUB Reader</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>EPUB Book</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>org.idpf.epub-container</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"

echo "Built: $APP"
