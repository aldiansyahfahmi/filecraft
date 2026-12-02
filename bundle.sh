#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="FileCraft.app"
BUNDLE_DIR="build/$APP_NAME"

echo "==> Building FileCraft in release mode..."
swift build -c release

echo "==> Creating macOS App Bundle..."
rm -rf "$BUNDLE_DIR"
rm -rf "build/TangerineRea.app"
mkdir -p "$BUNDLE_DIR/Contents/MacOS"
mkdir -p "$BUNDLE_DIR/Contents/Resources"

if [ -d "Resources" ]; then
    cp -R Resources/* "$BUNDLE_DIR/Contents/Resources/"
fi
if [ -d "$BUNDLE_DIR/Contents/Resources/Tools" ]; then
    chmod +x "$BUNDLE_DIR"/Contents/Resources/Tools/*
fi

cp .build/release/FileCraft "$BUNDLE_DIR/Contents/MacOS/FileCraft"
chmod +x "$BUNDLE_DIR/Contents/MacOS/FileCraft"

if [ -f "Resources/AppIcon.icns" ]; then
    cp "Resources/AppIcon.icns" "$BUNDLE_DIR/Contents/Resources/AppIcon.icns"
fi

cat << 'EOF' > "$BUNDLE_DIR/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>FileCraft</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.aldev.filecraft</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>FileCraft</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.2</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2025 FileCraft. All rights reserved.</string>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing (bundled tools first, then the app)..."
# Strip Finder/quarantine xattrs: codesign rejects "detritus", and quarantined helpers won't launch.
xattr -cr "$BUNDLE_DIR"
if [ -d "$BUNDLE_DIR/Contents/Resources/Tools" ]; then
    # --deep does not descend into Contents/Resources, so sign the helper binaries explicitly.
    codesign --force --sign - "$BUNDLE_DIR"/Contents/Resources/Tools/*
fi
codesign --force --deep --sign - "$BUNDLE_DIR"
codesign --verify --deep --strict "$BUNDLE_DIR"

echo "==> App bundle created successfully at $BUNDLE_DIR"
