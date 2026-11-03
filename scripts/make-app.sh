#!/bin/bash
# Builds Stickmate.app into dist/. Uses only the Command Line Tools (no Xcode needed).
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-0.0.1}"
swift build -c release --product StickmateApp
APP=dist/Stickmate.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin"
cp .build/release/StickmateApp "$APP/Contents/MacOS/Stickmate"
# Bundle the rekordbox helper if it's been built.
if [ -x Helpers/rekordbox-helper/target/release/rekordbox-helper ]; then
  cp Helpers/rekordbox-helper/target/release/rekordbox-helper "$APP/Contents/Resources/bin/stickmate-rekordbox"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Stickmate</string>
  <key>CFBundleDisplayName</key><string>Stickmate</string>
  <key>CFBundleIdentifier</key><string>app.stickmate.Stickmate</string>
  <key>CFBundleExecutable</key><string>Stickmate</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>GPL-3.0</string>
</dict></plist>
PLIST
# Ad-hoc signature (no Apple Developer account needed). See docs/SIGNING.md for proper signing later.
codesign --force --deep --sign - "$APP"
echo "Built $APP"
