#!/bin/bash
# Builds CineBlink-<version>.dmg: the app (Apple Silicon + Intel) in a classic "drag to Applications" disk image.
# Run it on a Mac:   bash make_dmg.sh      (or double-click "Build-Installer.command")
#
# Options, as environment variables:
#   VERSION=1.25          version number in the file name
#   BUNDLE_FFMPEG=1       put ffmpeg / ffprobe / ffplay inside the app: a bigger installer that works without internet.
#                         Without it the app offers to install ffmpeg itself on its first start.
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"   sign with your Apple Developer ID (default: ad hoc)
#   NOTARY_PROFILE=name   notarize and staple (needs a Developer ID and a saved `xcrun notarytool store-credentials` profile)
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-1.25}"
APP="CineBlink.app"; VOL="CineBlink"; DMG="CineBlink-$VERSION.dmg"
OUT="dist"; STAGE="$OUT/stage"; RW="$OUT/rw.dmg"
step() { printf '\n==> %s\n' "$1"; }

command -v swift >/dev/null 2>&1 || { echo "Swift was not found. Install the command line tools first:  xcode-select --install"; exit 1; }
mkdir -p "$OUT"
rm -rf "$STAGE" "$OUT/$APP" "$RW" "$OUT/$DMG" "$OUT/CineBlinkApp"

# ---------------------------------------------------------------- 1. build
step "Building the app"
BUILT=()
for arch in arm64 x86_64; do
  if swift build -c release --triple "$arch-apple-macosx12.0" --build-path ".build-$arch" --product CineBlinkApp >"$OUT/build-$arch.log" 2>&1; then
    BIN="$(swift build -c release --triple "$arch-apple-macosx12.0" --build-path ".build-$arch" --show-bin-path)/CineBlinkApp"
    BUILT+=("$BIN"); echo "    $arch: ok"
  else
    echo "    $arch: failed (details in $OUT/build-$arch.log)"; tail -n 15 "$OUT/build-$arch.log" | sed 's/^/        /'
  fi
done
[ "${#BUILT[@]}" -gt 0 ] || { echo "The build failed. See $OUT/build-*.log"; exit 1; }
if [ "${#BUILT[@]}" -eq 2 ]; then
  lipo -create "${BUILT[@]}" -output "$OUT/CineBlinkApp"
else
  cp "${BUILT[0]}" "$OUT/CineBlinkApp"
  echo "    WARNING: built for one processor type only: $(lipo -archs "$OUT/CineBlinkApp"). The installer will only run on those Macs."
fi

# ---------------------------------------------------------------- 2. app bundle
step "Assembling $APP"
mkdir -p "$OUT/$APP/Contents/MacOS" "$OUT/$APP/Contents/Resources"
cp "$OUT/CineBlinkApp" "$OUT/$APP/Contents/MacOS/CineBlink"
cp Resources/AppIcon.icns "$OUT/$APP/Contents/Resources/AppIcon.icns"
cat > "$OUT/$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>CineBlink</string>
<key>CFBundleDisplayName</key><string>CineBlink</string>
<key>CFBundleExecutable</key><string>CineBlink</string>
<key>CFBundleIdentifier</key><string>local.cineblink</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSApplicationCategoryType</key><string>public.app-category.video</string>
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

if [ "${BUNDLE_FFMPEG:-0}" = "1" ]; then
  step "Putting ffmpeg inside the app (this downloads about 170 MB)"
  for arch in arm64 amd64; do
    mkdir -p "$OUT/$APP/Contents/Resources/bin/$arch"
    for tool in ffmpeg ffprobe; do      # sound is played by the app itself, no ffplay needed
      echo "    $arch/$tool"
      TMP="$(mktemp -d)"
      FINAL="$(curl -fsSL -o "$TMP/$tool.zip" -w '%{url_effective}' "https://ffmpeg.martin-riedl.de/redirect/latest/macos/$arch/release/$tool.zip")"
      SUM="$(curl -fsSL "$FINAL.sha256" 2>/dev/null | head -c 64 || true)"
      if [ "${#SUM}" -eq 64 ] && [ "$(shasum -a 256 "$TMP/$tool.zip" | cut -c1-64)" != "$SUM" ]; then
        echo "The checksum of $arch/$tool does not match. Try again."; exit 1
      fi
      ditto -x -k "$TMP/$tool.zip" "$TMP/x"
      cp "$TMP/x/$tool" "$OUT/$APP/Contents/Resources/bin/$arch/$tool"
      chmod 755 "$OUT/$APP/Contents/Resources/bin/$arch/$tool"
      rm -rf "$TMP"
    done
  done
fi

step "Signing"
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$OUT/$APP"
  echo "    signed with: $SIGN_IDENTITY"
else
  codesign --force --deep --sign - "$OUT/$APP"
  echo "    signed ad hoc (on another Mac the first start needs: System Settings > Privacy & Security > Open Anyway)"
fi

# ---------------------------------------------------------------- 3. disk image
step "Building the disk image"
mkdir -p "$STAGE/.background"
cp -R "$OUT/$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
if command -v tiffutil >/dev/null 2>&1; then
  tiffutil -cathidpicheck Resources/dmg/background.png Resources/dmg/background@2x.png -out "$STAGE/.background/background.tiff" >/dev/null 2>&1 \
    && BG="background.tiff" || { cp Resources/dmg/background.png "$STAGE/.background/background.png"; BG="background.png"; }
else
  cp Resources/dmg/background.png "$STAGE/.background/background.png"; BG="background.png"
fi
SIZE_MB=$(( $(du -sm "$STAGE" | cut -f1) + 40 ))
hdiutil detach "/Volumes/$VOL" -force >/dev/null 2>&1 || true
hdiutil create -srcfolder "$STAGE" -volname "$VOL" -fs HFS+ -format UDRW -size "${SIZE_MB}m" -ov "$RW" >/dev/null
DEVICE="$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk '/^\/dev\// && !done {print $1; done=1}')"
sleep 2

# window look: icon positions, background picture (needs Finder; if it is refused, the DMG is still fine, just plainer)
osascript >/dev/null 2>&1 <<APPLESCRIPT || echo "    (Finder styling was skipped - the disk image still works)"
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 860, 548}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 128
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:$BG"
    set position of item "$APP" of container window to {170, 200}
    set position of item "Applications" of container window to {490, 200}
    update without registering applications
    delay 2
    close
  end tell
end tell
APPLESCRIPT

# disk icon
cp Resources/AppIcon.icns "/Volumes/$VOL/.VolumeIcon.icns" 2>/dev/null || true
SetFile -c icnC "/Volumes/$VOL/.VolumeIcon.icns" 2>/dev/null || true
SetFile -a C "/Volumes/$VOL" 2>/dev/null || true

sync; sleep 2
hdiutil detach "$DEVICE" >/dev/null 2>&1 || { sleep 3; hdiutil detach "$DEVICE" -force >/dev/null; }
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$OUT/$DMG" -ov >/dev/null
rm -f "$RW"; rm -rf "$STAGE"

if [ -n "${SIGN_IDENTITY:-}" ]; then codesign --force --sign "$SIGN_IDENTITY" "$OUT/$DMG"; fi
if [ -n "${NOTARY_PROFILE:-}" ]; then
  step "Notarizing (this takes a few minutes)"
  xcrun notarytool submit "$OUT/$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$OUT/$DMG"
fi

step "Done"
echo "    $(pwd)/$OUT/$DMG   ($(du -h "$OUT/$DMG" | cut -f1))"
open -R "$OUT/$DMG" 2>/dev/null || true
