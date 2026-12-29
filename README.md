# Pulse – a personal iOS music player

Pulse is a SwiftUI music player for your own audio files (mp3, m4a, aac, wav, aiff, flac, caf) on iOS 26, with its own Liquid Glass look.
It needs no Mac to build: GitHub Actions makes the app, and you sideload it with AltStore or Sideloadly.

## Features

- **Library:** one Songs screen with search (title, artist or both, or a line from the lyrics once indexed in Settings → Search → Lyrics Search), sort (title, artist, recently added), a favorites filter and Play / Shuffle buttons. Swipe a song right to add it to the queue. Playback follows the list you're looking at
- **Adding music:** **+** opens Files, and "Open with Pulse" works from AirDrop or Files. Songs are copied in at their original quality, untouched
- **Private storage:** songs live in a folder inside the app (Library/Application Support/Music) that the Files app doesn't show
- **Mini player:** a floating glass pill. Swipe left/right to skip, up to open the player
- **Full player:**
  - swipe the cover left or right to skip
  - full screen, drag down to close
  - big cover that shrinks when paused
  - background color from the cover, a living background, or plain
  - scrub bar, volume bar, Lyrics, AirPlay with the speaker's name, and Queue
  - ⋯ menu with Share and Delete
- **Lyrics:** timed lyrics that light up line by line (from the song's tags or LRCLIB), plain lyrics otherwise. Saved so they work offline. ⋯ → Choose Lyrics picks another version, or goes back to Automatic
- **Up Next queue:** inside the player, with shuffle and repeat. Drag the ≡ handles to reorder what's coming up
- **Playing bars** on the current song's cover, driven by a live FFT of the song
- **Gapless playback and crossfade (0–12 s):** the next song is loaded ahead and starts on the exact end of the current one, or blends in
- **Song Stats** in every song's ⋯ menu: plays, time, rank, first and last played, file details
- **Listening Stats:** lifetime listening time, the last 7 days (tap a day for its time), top artists and songs, and achievements
- **Monthly Wrapped:** like Spotify, on the 1st Pulse shows last month's Wrapped by itself (once, only if you listened), and a notification on the 1st at 10:00 says it's ready. Tapping it opens the recap on any day
- **Wrapped:** a story-style recap of the month, shown by itself on the 1st: minutes, top artist, top songs, highlights (days with music, longest streak, best day, favorites) and your listening type, with a shareable summary card
- **Settings:** player color, Always Shuffle, Haptics, Crossfade, favorites and most played and storage breakdown
- **Backup:** songs, lyrics, stats and favorites are in the iPhone's own iCloud backup automatically. Listening Stats → Backup also exports the stats as a file and imports them again (add or replace)
- **Instant launch:** the song list and small covers are saved, so the app opens with everything already there
- Remembers the last song and where you were in it

## How it's built

- `Sources/Player.swift`: playback (`AVAudioPlayer`), queue, shuffle, repeat, gapless/crossfade, lock screen info, listening stats, the library and cover-art caches
- `Sources/App.swift`: the main screens: song list, mini player, full player, queue and song stats
- `Sources/Lyrics.swift`: lyrics parsing, the offline lyrics store and the lyrics view
- `Sources/Stats.swift`: the Listening Stats screen
- `Sources/Wrapped.swift`: the Wrapped recap
- `Sources/LyricsSearchSettings.swift`: Settings → Lyrics Search and its indexing sheet
- `Sources/MonthlyWrapped.swift`: the monthly Wrapped pop-up and its notification
- `Sources/Settings.swift`: the Settings screen
- `Sources/NowPlayingBridge.swift`: iOS 27 Now Playing session (Lock Screen, Control Center, Favorite star)
- `project.yml`: the XcodeGen project file (iOS 26.1+, iPhone, portrait)
- `.github/workflows/build.yml`: the GitHub Actions build that makes the unsigned IPA
- Battery and speed:
  - `@Observable` state means views only redraw when their own data changes
  - covers are shrunk with ImageIO and cached in memory and on disk
  - the progress bar and playing bars only update while music plays

## Build without a Mac

Push to GitHub, and the **Build IPA** action builds an unsigned IPA.
Download **MusicPlayer-ipa** from the run's **Artifacts** section, unzip it, then sideload the `.ipa` with AltStore or Sideloadly. They sign it with your Apple ID.

## Build on a Mac

```sh
brew install xcodegen
xcodegen generate
open MusicPlayer.xcodeproj
```

Pick your team under Signing & Capabilities, then run it on your iPhone.
