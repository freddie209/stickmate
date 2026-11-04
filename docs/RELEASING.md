# Releasing Stickmate (and signing it later)

## One-time setup

1. Create a free GitHub account and a **public** repository called `stickmate`. It has to be public so the download page and releases work for free.
2. Put your GitHub username in `release.config` (replace `YOUR-GITHUB-NAME`), and in `docs/index.html` (three links).
3. Push the code: `git remote add origin https://github.com/<you>/stickmate.git && git push -u origin main`
4. Turn on the download page: GitHub → repository → **Settings → Pages** → Source: *Deploy from a branch*, Branch: `main`, folder: `/docs`. The page will be at `https://<you>.github.io/stickmate/`. **That's the link you send.**
5. Sign in to the `gh` command-line tool once: `gh auth login`.

The update-signing key was created with Sparkle's `generate_keys` and lives in **your Mac's Keychain** (item "Private key for signing Sparkle updates"). Only its public half is in `release.config`. **Don't lose it.** Back it up with `build-deps/sparkle/bin/generate_keys -x sparkle-private-key.txt` and keep that file somewhere safe, never in git. Without it, existing copies can't receive updates.

## Each release

```bash
scripts/make-release.sh 0.2.0 "What changed, in one line"
gh release create v0.2.0 dist/Stickmate-0.2.0.dmg dist/Stickmate.dmg --title "Stickmate 0.2.0" --notes "What changed"
git add docs/appcast.xml && git commit -m "Release 0.2.0" && git push
```

Copies of Stickmate already installed check `docs/appcast.xml` once a day and update themselves.

## Signing and notarising (if you get an Apple Developer account)

At the moment Stickmate is **ad-hoc signed**, so the first time someone opens it they need **System Settings → Privacy & Security → Open Anyway**. With an Apple Developer account (£79/year) that step goes away:

1. In Xcode → Settings → Accounts, add your Apple ID and create a **Developer ID Application** certificate.
2. Make an app-specific password at appleid.apple.com, then store it:
   `xcrun notarytool store-credentials stickmate --apple-id <you@…> --team-id <TEAMID> --password <app-specific-password>`
3. In `scripts/make-app.sh`, replace the ad-hoc signing line with:
   ```bash
   codesign --force --deep --options runtime --timestamp --sign "Developer ID Application: <Your Name> (<TEAMID>)" "$APP"
   ```
   (Sign `Contents/Frameworks/Sparkle.framework` and the files in `Contents/Resources/bin` first, the same way.)
4. In `scripts/make-release.sh`, after creating the DMG:
   ```bash
   codesign --sign "Developer ID Application: <Your Name> (<TEAMID>)" --timestamp "$DMG"
   xcrun notarytool submit "$DMG" --keychain-profile stickmate --wait
   xcrun stapler staple "$DMG"
   ```
5. Remove step 3 ("allow it to open") from `docs/index.html`.

Sparkle keeps working the same way, and updates stay signed with the same Sparkle key.
