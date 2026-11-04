#!/bin/bash
# Builds a release: Stickmate-<version>.dmg, signs it for Sparkle, and adds it to docs/appcast.xml.
# Usage: scripts/make-release.sh 0.2.0 "What changed, in one line"
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: make-release.sh VERSION \"notes\"}"; NOTES="${2:-Improvements and fixes.}"
source ./release.config
VERSION="$VERSION" scripts/make-app.sh
DMG="dist/Stickmate-$VERSION.dmg"
STAGE=$(mktemp -d)
cp -R dist/Stickmate.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Stickmate" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
cp "$DMG" dist/Stickmate.dmg            # stable name for the "latest" download button
rm -rf "$STAGE"
SIG=$(build-deps/sparkle/bin/sign_update "$DMG")   # → sparkle:edSignature="…" length="…"
URL="https://github.com/${GITHUB_USER}/${REPO}/releases/download/v${VERSION}/Stickmate-${VERSION}.dmg"
BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" dist/Stickmate.app/Contents/Info.plist)
mkdir -p docs
[ -f docs/appcast.xml ] || cat > docs/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Stickmate</title>
  </channel>
</rss>
XML
ITEM="    <item>
      <title>Stickmate ${VERSION}</title>
      <pubDate>$(date -R)</pubDate>
      <sparkle:version>${BUILD}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <description><![CDATA[<p>${NOTES}</p>]]></description>
      <enclosure url=\"${URL}\" ${SIG} type=\"application/octet-stream\"/>
    </item>"
python3 - "$ITEM" <<'PY'
import sys
p='docs/appcast.xml'; s=open(p).read()
s=s.replace('  </channel>', sys.argv[1] + '\n  </channel>', 1)
open(p,'w').write(s)
PY
echo "Built $DMG ($(du -h "$DMG" | cut -f1)) and updated docs/appcast.xml"
echo "Publish: gh release create v$VERSION $DMG dist/Stickmate.dmg --title \"Stickmate $VERSION\" --notes \"$NOTES\" && git add docs && git commit -m \"Release $VERSION\" && git push"
