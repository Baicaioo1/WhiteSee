#!/bin/zsh
set -euo pipefail
APP_PROJECT="${0:A:h}"
APP_BUNDLE="$APP_PROJECT/build/WhiteSee.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_PROJECT/build/bin"
if [[ ! -f "$APP_PROJECT/AppIcon.icns" || "$APP_PROJECT/Assets/WhiteSee-AppIcon.png" -nt "$APP_PROJECT/AppIcon.icns" || "$APP_PROJECT/Tools/MakeIcon.swift" -nt "$APP_PROJECT/AppIcon.icns" ]]; then
  mkdir -p "$APP_PROJECT/build/module-cache/icon"
  xcrun swiftc -module-cache-path "$APP_PROJECT/build/module-cache/icon" "$APP_PROJECT/Tools/MakeIcon.swift" -o "$APP_PROJECT/build/bin/MakeIcon" -framework AppKit
  "$APP_PROJECT/build/bin/MakeIcon" "$APP_PROJECT"
  /usr/bin/iconutil -c icns "$APP_PROJECT/build/AppIcon.iconset" -o "$APP_PROJECT/AppIcon.icns"
fi
for APP_ARCH in arm64 x86_64; do
  mkdir -p "$APP_PROJECT/build/module-cache/$APP_ARCH"
  xcrun swiftc -swift-version 5 -O -target "$APP_ARCH-apple-macos15.0" -module-cache-path "$APP_PROJECT/build/module-cache/$APP_ARCH" "$APP_PROJECT"/Sources/*.swift -o "$APP_PROJECT/build/bin/WhiteSee-$APP_ARCH" -framework AppKit -framework SwiftUI -framework Vision -framework VisionKit -framework ImageIO -framework CoreImage -framework PDFKit -framework Translation -framework Carbon -framework QuickLookThumbnailing -framework AVFoundation -framework CoreMedia -framework AVKit
done
xcrun lipo -create "$APP_PROJECT/build/bin/WhiteSee-arm64" "$APP_PROJECT/build/bin/WhiteSee-x86_64" -output "$APP_BUNDLE/Contents/MacOS/WhiteSee"
cp "$APP_PROJECT/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [[ -f "$APP_PROJECT/AppIcon.icns" ]]; then cp "$APP_PROJECT/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"; fi
codesign --force --options runtime --timestamp=none --sign - "$APP_BUNDLE"
printf 'Built: %s\n' "$APP_BUNDLE"
