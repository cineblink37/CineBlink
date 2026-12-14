#!/bin/bash
# Builds CineBlink.app (no Xcode needed). ffmpeg must be installed: brew install ffmpeg
set -e
cd "$(dirname "$0")"
swift build -c release --product CineBlinkApp
APP=CineBlink.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/CineBlinkApp "$APP/Contents/MacOS/CineBlink"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>CineBlink</string>
<key>CFBundleDisplayName</key><string>CineBlink</string>
<key>CFBundleExecutable</key><string>CineBlink</string>
<key>CFBundleIdentifier</key><string>local.cineblink</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.25</string>
<key>CFBundleVersion</key><string>1.25</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>CineBlink Project</string>
<key>CFBundleTypeExtensions</key><array><string>cineblink</string></array>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>LSHandlerRank</key><string>Owner</string>
</dict></array>
</dict></plist>
PL
# refresh Finder's icon cache for the new bundle
touch "$APP"
echo "Done: $(pwd)/$APP"
