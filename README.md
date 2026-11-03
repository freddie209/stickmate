# Stickmate

A Mac app for DJs that:
- keeps your SoundCloud playlists downloaded and tagged on your Mac,
- keeps them up to date in **rekordbox** (in a "Stickmate" folder, in SoundCloud order),
- and gets your chosen playlists onto a USB stick for Pioneer/AlphaTheta decks (OPUS-QUAD, XDJ-AZ, CDJ-3000X…) through rekordbox's own OneLibrary export.

> Status: **Phase 0 (spike)**. The engine works from Terminal. The Mac app UI comes in Phase 1.

## What's here

| Folder | What it is |
|---|---|
| `Sources/StickmateCore` | Title parsing, Camelot keys, quality badges, diffs, SoundCloud (via yt-dlp), downloading, checking, tagging |
| `Sources/CAnalysis` | BPM (qm-dsp, as used by Mixxx) and key (libkeyfinder) detection, compiled in |
| `Sources/StickmateCLI` | `stickmate` command-line tool used for testing |
| `Helpers/rekordbox-helper` | Small Rust program (built on [rbox](https://github.com/dylanljones/rbox)) that safely updates rekordbox's library |
| `Tests/StickmateCoreTests` | Unit tests |

## Building (developers)

Needs only Apple's Command Line Tools (no Xcode) and Rust.

```bash
swift build                     # the app engine + CLI
swift run StickmateTests        # unit tests
(cd Helpers/rekordbox-helper && cargo build --release)
```

## Trying the engine

```bash
swift run stickmate analyse ~/Music/some-track.mp3          # BPM + key
swift run stickmate playlist https://soundcloud.com/user/sets/name
```

Files go to `~/Music/Stickmate/Tracks`, each named `Artist - Title [sc<SoundCloud ID>].mp3|m4a|aiff`.

## Rules the code follows

- Every file comes from **that exact SoundCloud track ID**: never YouTube, Spotify or a search. Length is checked against SoundCloud's (±2 s); 30-second Go+ previews are rejected.
- Best source first: the uploader's original file, otherwise the best stream your account can get. **Lossy files are never re-encoded** (MP3 stays MP3, AAC stays .m4a). Lossless originals become MP3 320 or AIFF (setting). The quality badge always shows the *source*.
- rekordbox: a **backup before every change** (the last 10 are kept). Writes happen only while rekordbox is closed, and only to playlists Stickmate created.

## Licence

GPL-3.0 (because it uses rbox, libkeyfinder and qm-dsp, which are GPL).
