# Pulse – a light iOS music player

Pulse is a SwiftUI music player for your own audio files (mp3, m4a, aac, wav, aiff, flac, caf), made to look and feel like Apple Music on iOS 26.
It needs no Mac to build: GitHub Actions makes the app, and you sideload it with AltStore or Sideloadly.

## Features

- **Library:** one Songs screen with a large title, a pull-down search bar, sort (title, artist, recently added), a favorites filter and Play / Shuffle buttons. Swipe a song right to add it to the queue. Playback follows the list you're looking at
- **Adding music:** **+** opens Files, and "Open with Pulse" works from AirDrop or Files. Songs are copied in at their original quality, untouched
- **Private storage:** songs live in a folder inside the app (Library/Application Support/Music) that the Files app doesn't show. Songs from older versions are moved there by themselves
- **Mini player:** a floating Liquid Glass pill like Apple Music's. Swipe left/right to skip, up to open the player
- **Full player:**
  - full screen (color reaches under the notch), drag down to close
  - big cover that shrinks when paused
  - background color taken from the cover (or plain gray in Settings)
  - scrub bar, volume bar, and Apple Music's bottom row: Lyrics, AirPlay with the speaker's name, Queue
  - embedded lyrics (ID3 / iTunes tags)
  - ⋯ menu with Share, Sleep Timer and Delete
- **Playback speed:** 0.5× to 2×, pitch-preserving (Apple's AVAudioPlayer rate), from the speedometer button in the player's bottom row
- **Up Next queue:** inside the player, with shuffle and repeat on top. Drag the ≡ handles to reorder anything coming up.
- **Playing bars** on the current song's cover: 7 bars from bass (left) to treble (right), from a live FFT of the song
- **Gapless playback and crossfade (0–12 s):** the next song is loaded ahead and starts on the exact end of the current one, or blends in
- **Song Stats** in every song's ⋯ menu: plays, time, rank, first and last played, file details
- **Sleep timer:** 15 to 60 min or end of song, with a soft fade-out
- **Settings** (gear): Always Shuffle, Haptics, Player Color from Cover, top 3 songs and favorites lists, stats export / import, and a full backup to a folder you choose in iCloud Drive
- **Listening stats** (in Settings):
  - lifetime listening time
  - a chart of the last 7 days
  - top artists and top songs
  - plays, day streak and most in one day
- **Lock screen and Control Center** controls with cover art
- **Instant launch:** the song list and small covers are saved, so the app opens with everything already there
- Remembers the last song and where you were in it

## How it's built

- `Sources/Player.swift` handles playback and data:
  - `AVAudioPlayer` playback
  - queue, shuffle, repeat and the sleep timer
  - lock screen info
  - listening stats
  - the library and cover-art caches
- `Sources/App.swift` has all the screens in SwiftUI: the list, mini player, full player, queue and stats
- `project.yml` is the XcodeGen project file (iOS 26.1+, iPhone, portrait)
- `.github/workflows/build.yml` is the GitHub Actions build that makes the unsigned IPA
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
