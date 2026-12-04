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
# Check the bundled ffmpeg can do every job Stickmate gives it, on a real sound, before shipping.
if [ -x "$APP/Contents/Resources/bin/ffmpeg" ]; then
  FF="$APP/Contents/Resources/bin/ffmpeg"; FP="$APP/Contents/Resources/bin/ffprobe"; T=$(mktemp -d)
  say -o "$T/in.aiff" "Stickmate check one two" 
  fail() { echo "Bundled ffmpeg can't $1 — fix scripts/build-ffmpeg.sh, then run it again." >&2; rm -rf "$T"; exit 1; }
  [ "$("$FF" -v error -nostdin -i "$T/in.aiff" -vn -ac 1 -ar 44100 -f f32le pipe:1 | wc -c)" -gt 1000 ] || fail "decode audio for BPM/key (f32le)"
  "$FF" -v error -nostdin -y -i "$T/in.aiff" -c:a libmp3lame -b:a 320k "$T/out.mp3" || fail "make MP3s"
  "$FF" -v error -nostdin -y -i "$T/in.aiff" -c:a aac -b:a 256k "$T/out.m4a" || fail "make M4As"
  "$FF" -v error -nostdin -y -i "$T/out.m4a" -map 0:a:0 -c:a copy "$T/copy.m4a" || fail "copy M4A audio"
  "$FF" -v error -nostdin -y -i "$T/in.aiff" -c:a pcm_s24be "$T/out.aiff" || fail "make AIFFs"
  "$FP" -v error -show_entries format=duration -of csv=p=0 "$T/out.mp3" | grep -q . || fail "read lengths (ffprobe)"
  rm -rf "$T"; echo "Bundled ffmpeg checked OK"
fi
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
