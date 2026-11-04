#!/bin/bash
# Builds Stickmate.app into dist/. Uses only the Command Line Tools (no Xcode needed).
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-0.0.1}"
BUILD="${BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
source ./release.config
FEED="https://${GITHUB_USER}.github.io/${REPO}/appcast.xml"
swift build -c release --product StickmateApp
APP=dist/Stickmate.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin"
cp .build/release/StickmateApp "$APP/Contents/MacOS/Stickmate"
# Sparkle (in-app updates) framework.
SPARKLE=$(find .build -path "*Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" -maxdepth 8 -type d | head -1)
if [ -n "$SPARKLE" ]; then mkdir -p "$APP/Contents/Frameworks" && cp -R "$SPARKLE" "$APP/Contents/Frameworks/"; fi
# App icon.
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Self-contained ffmpeg/ffprobe (scripts/build-ffmpeg.sh) and yt-dlp.
for t in ffmpeg ffprobe; do [ -x build-deps/out/bin/$t ] && cp build-deps/out/bin/$t "$APP/Contents/Resources/bin/$t"; done
YT="$HOME/Library/Application Support/Stickmate/bin/yt-dlp"
[ -x "$YT" ] && cp "$YT" "$APP/Contents/Resources/bin/yt-dlp"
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
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>SUFeedURL</key><string>${FEED}</string>
  <key>SUPublicEDKey</key><string>${SPARKLE_PUBLIC_KEY}</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><true/>
  <key>SUScheduledCheckInterval</key><integer>86400</integer>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>GPL-3.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
</dict></plist>
PLIST
# Ad-hoc signature (no Apple Developer account needed). See docs/SIGNING.md for proper signing later.
codesign --force --deep --sign - "$APP"
echo "Built $APP"
