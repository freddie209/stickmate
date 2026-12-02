# How to use Stickmate

A quick guide. No Terminal, no settings files — everything is in the app.

## First time

When Stickmate opens for the first time, a short setup walks you through:

1. **Where your music goes:** the suggested folder (Music → Stickmate) is fine.
2. **Sign in to SoundCloud:** this uses SoundCloud's own sign-in page, so Stickmate never sees your password. If "Continue with Google" is blocked there, use email and password or Apple.
3. **Spotify:** skip it. It's optional and off.
4. **Your decks:** pick your decks. For Pioneer/AlphaTheta decks you need **rekordbox 7** (free from rekordbox.com). The setup checks for it and shows you how to install it.
5. **Choose playlists:** tick the SoundCloud playlists you want on your Mac, then click **Done**. Downloading starts.

## Every day

- **Nothing to do.** Stickmate syncs when it opens and when your Mac wakes up: new tracks download, the order updates, and removed tracks are taken out. Closing the window keeps it running in the menu bar (🎵).
- **Add or remove playlists:** use **Manage Playlists** (⇧⌘M), or drop a SoundCloud playlist link anywhere in the window.
- **Music that isn't on SoundCloud** (recorded sets, tracks you bought): choose a folder for it once: click **+** → **Your Own Music Folder…** (or **On This Mac** in the sidebar). Music straight inside it shows as one playlist, and each folder inside it becomes its own playlist. After that, just use Finder: add a file and it appears when you come back to Stickmate; delete it and it goes. Stickmate never changes anything in that folder. Dragging files onto Stickmate copies them into it. These playlists go into rekordbox and onto your USB like any other.
- **Needs Attention:** tracks Stickmate couldn't get, or ones to check.
  - **Protected / Preview only:** the label locks these to SoundCloud's app. Stickmate searches for the same mix elsewhere, and you approve the matches in **Review Matches** (press ▶︎ to listen, then **Use This**, or **Approve All Strong**). They're marked **From YouTube**, so you know to buy them properly later.
  - **Get Download:** the free download is on another site. Click it, download the file, then drag it onto the track in Stickmate.
- **Low Quality:** tracks worth buying in better quality. Right-click a track → **Find to Buy on Beatport/Bandcamp**.
- **Remove a track from a playlist in Stickmate only:** select it and press **Delete**. SoundCloud isn't touched. To undo, right-click the playlist → **Removed in Stickmate…** → **Put Back**.

## Before a gig: the USB stick

1. **Quit rekordbox**, then plug in your USB stick. Stickmate shows it in the sidebar.
2. **Tick the playlists** you want on it. Save sets of ticks as **Presets** ("Black tie", "House party").
3. Click **Update USB**. If the stick has playlists from last time that you've unticked, Stickmate asks before clearing rekordbox's old data on it (only rekordbox's own folders, never your other files).
4. **The one step in rekordbox:** switch to **EXPORT** mode, open **Playlists → Stickmate**, and drag the **USB** folder onto your stick under **Devices**. Wait for the export to finish.
5. Back in Stickmate, click **Check the Stick**, then **Eject**.

**Optional: folders on the stick** (one per gig, say "Birmingham" and "Fred's party"). On the stick's screen, click **New Folder…**, name it, then tick the playlists that go in it. Make as many as you like, and the same playlist can be in more than one. In rekordbox (step 4), open **Stickmate → USB** and drag each folder onto the stick. On the decks: choose the USB, then **Playlist**, and your folders are there. Delete the last folder to go back to plain ticks; this never deletes any music.

Not using Pioneer decks? Set the stick to **Plain folders** at the top of its screen. Stickmate then writes one folder per playlist (`01 - Artist - Title.mp3`) plus a rekordbox XML file, with no rekordbox needed.

## If something goes wrong

- **"Couldn't reach SoundCloud":** you're offline, or on a network that blocks SoundCloud (some school or work Wi-Fi). It tries again later by itself.
- **Downloads suddenly stop working everywhere:** go to Settings → Helpers → **Update yt-dlp**.
- **"Signed out of SoundCloud":** click **Reconnect** and sign in again.
- **Anything else:** Window → **Activity Log** (⇧⌘L) lists what went wrong. Click **Copy All** and send it to whoever gave you Stickmate.

Your rekordbox library is backed up before every change Stickmate makes, and Stickmate only ever edits the playlists it created.
