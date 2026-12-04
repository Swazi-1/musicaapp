# Pulse – a light iOS music player

Pulse is a SwiftUI music player for your own audio files (mp3, m4a, aac, wav, aiff, flac, caf), made to look and feel like Apple Music on iOS 26.
It needs no Mac to build: GitHub Actions makes the app, and you sideload it with AltStore or Sideloadly.

## Features

- **Library:** one Songs screen with a large title, a pull-down search bar, sort (title, artist, recently added) and a favorites filter
- **Adding music:** **+** opens Files, "Open with Pulse" works from AirDrop or Files, and songs dropped into the app's folder show up on their own
- **Mini player:** a floating Liquid Glass pill like Apple Music's, on a blurred bar with a thin line above it
- **Full player:**
  - big cover that shrinks when paused
  - background color taken from the cover
  - scrub bar, volume bar, shuffle, queue and repeat
  - ⋯ menu with Share, Sleep Timer and Delete
- **Up Next queue:** swipe a song right for Play Next, or use Add to Queue. Drag to reorder.
- **Playing bars** on the current song's cover that move with the music
- **Sleep timer:** 15 to 60 min or end of song, with a soft fade-out
- **Listening stats** (the **i** button):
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
