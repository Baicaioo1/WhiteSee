#!/bin/zsh
set -euo pipefail
APP_PROJECT="${0:A:h}"
APP_BUNDLE="$APP_PROJECT/build/WhiteSee.app"
DEV_MODE=0
NO_SELFTEST=0
for arg in "$@"; do
  case "$arg" in
    --dev) DEV_MODE=1 ;;
    --no-selftest) NO_SELFTEST=1 ;;
    *) echo "Usage: $0 [--dev] [--no-selftest]" >&2; exit 2 ;;
  esac
done

mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_PROJECT/build/bin"
if [[ ! -f "$APP_PROJECT/AppIcon.icns" || "$APP_PROJECT/Assets/WhiteSee-AppIcon.png" -nt "$APP_PROJECT/AppIcon.icns" || "$APP_PROJECT/Tools/MakeIcon.swift" -nt "$APP_PROJECT/AppIcon.icns" ]]; then
  mkdir -p "$APP_PROJECT/build/module-cache/icon"
  xcrun swiftc -module-cache-path "$APP_PROJECT/build/module-cache/icon" "$APP_PROJECT/Tools/MakeIcon.swift" -o "$APP_PROJECT/build/bin/MakeIcon" -framework AppKit
  "$APP_PROJECT/build/bin/MakeIcon" "$APP_PROJECT"
  /usr/bin/iconutil -c icns "$APP_PROJECT/build/AppIcon.iconset" -o "$APP_PROJECT/AppIcon.icns"
fi

SOURCES=("$APP_PROJECT"/Sources/*.swift)
if [[ "$NO_SELFTEST" == "1" ]]; then
  SOURCES=(${SOURCES:#*Test.swift})
fi
FRAMEWORKS=(-framework AppKit -framework SwiftUI -framework Vision -framework VisionKit -framework ImageIO -framework CoreImage -framework PDFKit -framework Translation -framework Carbon -framework QuickLookThumbnailing -framework AVFoundation -framework CoreMedia -framework AVKit)
SIGN_ID="${SIGN_IDENTITY:--}"

if [[ "$DEV_MODE" == "1" ]]; then
  NATIVE_ARCH="$(uname -m)"
  mkdir -p "$APP_PROJECT/build/module-cache/$NATIVE_ARCH"
  xcrun swiftc -swift-version 5 -Onone -target "$NATIVE_ARCH-apple-macos15.0" -module-cache-path "$APP_PROJECT/build/module-cache/$NATIVE_ARCH" "${SOURCES[@]}" -o "$APP_BUNDLE/Contents/MacOS/WhiteSee" "${FRAMEWORKS[@]}"
else
  PIDS=()
  for APP_ARCH in arm64 x86_64; do
    mkdir -p "$APP_PROJECT/build/module-cache/$APP_ARCH"
    xcrun swiftc -swift-version 5 -O -target "$APP_ARCH-apple-macos15.0" -module-cache-path "$APP_PROJECT/build/module-cache/$APP_ARCH" "${SOURCES[@]}" -o "$APP_PROJECT/build/bin/WhiteSee-$APP_ARCH" "${FRAMEWORKS[@]}" &
    PIDS+=($!)
  done
  for pid in "${PIDS[@]}"; do
    wait "$pid"
  done
  xcrun lipo -create "$APP_PROJECT/build/bin/WhiteSee-arm64" "$APP_PROJECT/build/bin/WhiteSee-x86_64" -output "$APP_BUNDLE/Contents/MacOS/WhiteSee"
fi

cp "$APP_PROJECT/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [[ -f "$APP_PROJECT/AppIcon.icns" ]]; then cp "$APP_PROJECT/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"; fi
codesign --force --options runtime --timestamp=none --sign "$SIGN_ID" "$APP_BUNDLE"
printf 'Built: %s\n' "$APP_BUNDLE"
