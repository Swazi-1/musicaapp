# Aura – a personal iOS music player

Aura is a SwiftUI music player for your own audio files (mp3, m4a, aac, wav, aiff, flac, caf) on iOS 26, with its own Liquid Glass look.
It needs no Mac to build: GitHub Actions makes the app, and you sideload it with AltStore or Sideloadly.

## Features

- **Library:** one Songs screen with search, sort (title, artist, recently added), a favorites filter and Play / Shuffle buttons. Swipe a song right to add it to the queue. Playback follows the list you're looking at
- **Adding music:** **+** opens Files, and "Open with Aura" works from AirDrop or Files. Songs are copied in at their original quality, untouched
- **Private storage:** songs live in a folder inside the app (Library/Application Support/Music) that the Files app doesn't show
- **Mini player:** a floating glass pill. Swipe left/right to skip, up to open the player
- **Full player:**
  - full screen, drag down to close
  - big cover that shrinks when paused
  - background color from the cover, a living background, or plain
  - scrub bar, volume bar, Lyrics, AirPlay with the speaker's name, and Queue
  - ⋯ menu with Share and Delete
- **Lyrics:** timed karaoke lyrics, word by word where available (from the song's tags or LRCLIB), plain lyrics otherwise. Saved so they work offline
- **Up Next queue:** inside the player, with shuffle and repeat. Drag the ≡ handles to reorder what's coming up
- **Playing bars** on the current song's cover, driven by a live FFT of the song
- **Music Haptics:** like Apple Music's. Each song is prepared once (Settings → Playback → Music Haptics → Prepare songs): Aura analyses the whole file and saves a small haptic track, so every kick, snare, 808 and drop lands within a few milliseconds of the music. Strength is a pop-up menu (Light, Medium, Strong); timing and what to feel are worked out per song. Screen off it plays the stronger hits as the iPhone's own taps. New songs prepare by themselves; unprepared songs use a live version
- **Gapless playback and crossfade (0–12 s):** the next song is loaded ahead and starts on the exact end of the current one, or blends in
- **Song Stats** in every song's ⋯ menu: plays, time, rank, first and last played, file details
- **Listening Stats:** lifetime listening time, the last 7 days, top artists and songs, streaks, best day and achievements
- **Wrapped:** a story-style recap for all time, a year or a month: minutes, top artist, top songs, habits and your listening type, with a shareable summary card
- **Settings:** accent color, player color, Always Shuffle, Haptics, Crossfade, favorites and most played, storage breakdown, and listening stats export / import
- **Backup:** songs, lyrics, stats and favorites are in the iPhone's own iCloud backup automatically
- **Lock screen and Control Center** controls with cover art. On iOS 27 they use Apple's new Now Playing framework, where the star (Apple's feedback command) turns Music Haptics on and off; older iOS or a refused session uses the classic controls
- **Instant launch:** the song list and small covers are saved, so the app opens with everything already there
- Remembers the last song and where you were in it

## How it's built

- `Sources/Player.swift`: playback (`AVAudioPlayer`), queue, shuffle, repeat, gapless/crossfade, lock screen info, listening stats, the library and cover-art caches
- `Sources/App.swift`: the main screens: song list, mini player, full player, queue and song stats
- `Sources/Lyrics.swift`: lyrics parsing, the offline lyrics store and the karaoke lyrics view
- `Sources/Stats.swift`: the Listening Stats screen
- `Sources/Wrapped.swift`: the Wrapped recap
- `Sources/Settings.swift`: the Settings screen
- `Sources/NowPlayingBridge.swift`: iOS 27 Now Playing session (Lock Screen, Control Center, haptics star)
- `Sources/HapticAnalyzer.swift`: prepares a song's haptics once (drum/melody split, kick/snare/hat/note attacks, beat grid, 808 rumbles, drops) and saves it
- `Sources/MusicHaptics.swift`: plays prepared tracks exactly on time (Core Haptics on screen, system taps screen off), live version for unprepared songs
- `Sources/HapticsSettings.swift`: the Music Haptics screen, Strength menu and the prepare sheet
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
