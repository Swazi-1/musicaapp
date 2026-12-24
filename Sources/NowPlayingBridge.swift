#if canImport(NowPlaying)
import NowPlaying
import UIKit

/// iOS 27's Now Playing framework: the Lock Screen, Control Center and Dynamic Island controls. The official feedback
/// command (the star button iOS draws) favorites the playing song, like Apple Music.
/// The framework watches this @Observable model and updates the system by itself whenever the player changes.
/// If iOS refuses the session, Player falls back to the classic MPNowPlayingInfoCenter / MPRemoteCommandCenter code.
@available(iOS 27.0, *)
@Observable @MainActor
final class NowPlayingBridge: MediaSessionRepresentable {
    let id = "aura.player"
    @ObservationIgnored private let player: Player
    @ObservationIgnored private var session: MediaSession<NowPlayingBridge>?

    init(player: Player) {
        self.player = player
    }

    var content: (any MediaContentRepresentable)? {
        guard !player.nowPlayingHidden, let t = player.current else { return nil }
        let url = t.url
        return MusicContent(
            id: url.lastPathComponent,
            songTitle: t.title,
            artistName: t.artist,
            albumName: "",
            type: .audio,
            duration: player.duration > 0 ? MediaDuration.finite(player.duration) : nil,
            // `Artwork` alone is Pulse's cover cache; the framework's type is spelled out.
            artwork: NowPlaying.Artwork(id: "\(url.lastPathComponent)#\(player.artworkVersion)") { _ in
                // A cover iOS refuses must not leave the Lock Screen blank: the small copy or the placeholder steps in.
                if let img = await Artwork.load(url, px: 1000) ?? Artwork.anySmall(url),
                   let cover = try? ArtworkRepresentation(data: Artwork.systemJPEG(img)) { return cover }
                return try ArtworkRepresentation(data: Artwork.systemJPEG(Artwork.placeholder))
            }
        )
    }

    var playbackSnapshot: MediaPlaybackSnapshot? {
        guard !player.nowPlayingHidden, player.current != nil else { return nil }
        // Read so a seek (and every song start) sends a fresh position; `time` itself isn't observed.
        _ = player.seekCount
        return MediaPlaybackSnapshot(state: player.isPlaying ? .playing(rate: 1.0) : .paused,
                                     elapsedTime: player.time, timestamp: .now)
    }

    var commands: [MediaCommand] {
        let fav = player.current.map { player.isFavorite($0) } ?? false
        return [
            .play { await self.player.remoteResume(true) },
            .pause { await self.player.remoteResume(false) },
            .togglePlayPause { await self.player.remoteResume(nil) },
            .next { await self.player.remoteSkip(forward: true) },
            .previous { await self.player.remoteSkip(forward: false) },
            .seekToPosition { time in await self.player.seek(time) },
            // Apple Music's favorite: positive = starred. Changing it here stars/unstars the song in Pulse too.
            .feedback(title: "Favorite", shortTitle: "Favorite", status: fav ? .positive : .neutral) { status in
                await self.player.setFavoriteFromSystem(status == .positive)
            }.enabled(player.current != nil),
        ]
    }

    /// Makes Pulse the app shown on the Lock Screen. Only works in the foreground (iOS ignores it in the background).
    /// Returns false if iOS refused while Pulse was in front: then the classic controls take over.
    func claim() async -> Bool {
        if session == nil { session = MediaSession(self) }
        guard let session, !session.isSystemPrimary else { return true }
        do {
            try await session.requestToBecomeSystemPrimary()
            return true
        } catch {
            return UIApplication.shared.applicationState != .active
        }
    }
}
#endif
