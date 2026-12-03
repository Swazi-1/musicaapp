# Tunes – a light iOS music player

A small SwiftUI music player for your own audio files (mp3, m4a, aac, wav, aiff, flac, caf).

- Plays in the background, with lock screen and Control Center controls
- Import songs with **+** (Files app), or drop them into the app's folder via Finder / iTunes file sharing
- Search, swipe to delete, shuffle, scrub, mini player
- iOS 26.1+ Liquid Glass design: glass tab bar with search tab, Apple Music style bottom mini player, glass controls, zoom transition
- Cover art on the lock screen and in the list (downsampled with ImageIO, cached)
- Light on battery: `AVAudioPlayer` for local files, `@Observable` so views only redraw when needed, progress bar updates twice a second only while playing

## Build without a Mac

Push to GitHub. The **Build IPA** action builds an unsigned `MusicPlayer-unsigned.ipa`.
Download it from the run's **Artifacts** section, then sideload it with AltStore or Sideloadly, which sign it with your Apple ID.

## Build on a Mac

```sh
brew install xcodegen
xcodegen generate
open MusicPlayer.xcodeproj
```

Pick your team under Signing & Capabilities, then run it on your iPhone.
