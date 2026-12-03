import AVFoundation
import ImageIO
import MediaPlayer
import Observation
import SwiftUI
import UIKit

struct Track: Identifiable, Hashable, Sendable {
    let url: URL
    var id: URL { url }
    var title: String
    var artist: String
}

enum RepeatMode {
    case off, all, one
    var icon: String { self == .one ? "repeat.1" : "repeat" }
}

/// Cover art: read from the file's tags, downsampled with ImageIO (never decodes the full-size image), cached in memory.
enum Artwork {
    nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()
    static let defaultBackground = Color(white: 0.18)

    static func load(_ url: URL, px: CGFloat) async -> UIImage? {
        let key = "\(url.lastPathComponent)#\(Int(px))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let items = try? await AVURLAsset(url: url).load(.commonMetadata),
              let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first,
              let data = try? await item.load(.dataValue),
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: px,
              ] as CFDictionary)
        else { return nil }
        let img = UIImage(cgImage: cg)
        cache.setObject(img, forKey: key)
        return img
    }

    /// Big art for the player plus a background color taken from it, both made off the main thread.
    static func forPlayer(_ url: URL) async -> (UIImage?, Color) {
        guard let img = await load(url, px: 1000) else { return (nil, defaultBackground) }
        return (img, background(of: img))
    }

    /// Averages the art down to 8×8 pixels, then keeps the hue but caps brightness so white text stays readable.
    private static func background(of img: UIImage) -> Color {
        guard let cg = img.cgImage else { return defaultBackground }
        var px = [UInt8](repeating: 0, count: 8 * 8 * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 8, height: 8))
            return true
        }
        guard ok else { return defaultBackground }
        var r = 0, g = 0, b = 0
        for i in stride(from: 0, to: px.count, by: 4) { r += Int(px[i]); g += Int(px[i + 1]); b += Int(px[i + 2]) }
        let n = CGFloat(64 * 255)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
        UIColor(red: CGFloat(r) / n, green: CGFloat(g) / n, blue: CGFloat(b) / n, alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: nil)
        return Color(hue: h, saturation: min(s, 0.6), brightness: min(max(v, 0.22), 0.42))
    }

    /// Shown on the lock screen when a song has no cover art.
    static let placeholder: UIImage = {
        let s: CGFloat = 600
        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s)).image { ctx in
            let colors = [UIColor.systemPink.cgColor, UIColor.systemPurple.cgColor] as CFArray
            if let g = CGGradient(colorsSpace: nil, colors: colors, locations: nil) {
                ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: s, y: s), options: [])
            }
            let cfg = UIImage.SymbolConfiguration(pointSize: 250, weight: .semibold)
            if let note = UIImage(systemName: "music.note", withConfiguration: cfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                note.draw(at: CGPoint(x: (s - note.size.width) / 2, y: (s - note.size.height) / 2))
            }
        }
    }()

    /// Built outside the main actor with a @Sendable handler: MediaPlayer calls it on a background
    /// thread, and a main-actor closure here traps at runtime.
    static func nowPlaying(_ img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { @Sendable _ in img }
    }
}

@MainActor @Observable
final class Player: NSObject, AVAudioPlayerDelegate {
    private(set) var tracks: [Track] = []
    private(set) var current: Track?
    private(set) var isPlaying = false
    private(set) var art: UIImage?
    private(set) var background = Artwork.defaultBackground
    private(set) var favorites = Set(UserDefaults.standard.stringArray(forKey: "favorites") ?? [])
    var shuffle = false
    var repeatMode = RepeatMode.off

    @ObservationIgnored private var audio: AVAudioPlayer?
    @ObservationIgnored private var lockArt: MPMediaItemArtwork?
    @ObservationIgnored private let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    nonisolated static let exts: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf"]

    var time: TimeInterval { audio?.currentTime ?? 0 }
    var duration: TimeInterval { audio?.duration ?? 0 }

    override init() {
        super.init()
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        setupRemote()
        observeInterruptions()
        Task { await reload() }
    }

    // MARK: Library

    func reload() async {
        let urls = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { Self.exts.contains($0.pathExtension.lowercased()) }
        let list = await withTaskGroup(of: Track.self) { group in
            for u in urls { group.addTask { await Self.load(u) } }
            return await group.reduce(into: [Track]()) { $0.append($1) }
        }
        tracks = list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    nonisolated static func load(_ url: URL) async -> Track {
        var title = url.deletingPathExtension().lastPathComponent, artist = ""
        if let items = try? await AVURLAsset(url: url).load(.commonMetadata) {
            for i in items {
                guard let v = try? await i.load(.stringValue), !v.isEmpty else { continue }
                if i.commonKey == .commonKeyTitle { title = v }
                if i.commonKey == .commonKeyArtist { artist = v }
            }
        }
        return Track(url: url, title: title, artist: artist)
    }

    func importFiles(_ urls: [URL]) async {
        for u in urls {
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            let dest = dir.appendingPathComponent(u.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: u, to: dest)
        }
        await reload()
    }

    func delete(_ t: Track) {
        if current == t { stop() }
        try? FileManager.default.removeItem(at: t.url)
        tracks.removeAll { $0 == t }
    }

    func isFavorite(_ t: Track) -> Bool { favorites.contains(t.url.lastPathComponent) }

    func toggleFavorite(_ t: Track) {
        let k = t.url.lastPathComponent
        if favorites.remove(k) == nil { favorites.insert(k) }
        UserDefaults.standard.set(Array(favorites), forKey: "favorites")
    }

    // MARK: Playback

    func play(_ t: Track) {
        guard let a = try? AVAudioPlayer(contentsOf: t.url) else { return }
        audio?.stop()
        a.delegate = self
        try? AVAudioSession.sharedInstance().setActive(true)
        a.play()
        audio = a
        current = t
        isPlaying = true
        lockArt = nil
        updateNowPlaying()
        Task {
            let (img, bg) = await Artwork.forPlayer(t.url)
            guard current == t else { return }
            art = img
            background = bg
            lockArt = Artwork.nowPlaying(img ?? Artwork.placeholder)
            updateNowPlaying()
        }
    }

    func resume(_ on: Bool) {
        guard let a = audio else {
            if on, let f = tracks.first { play(f) }
            return
        }
        if on { a.play() } else { a.pause() }
        isPlaying = a.isPlaying
        updateNowPlaying()
    }

    func toggle() { resume(!(audio?.isPlaying ?? false)) }

    func next() { step(1) }

    func prev() {
        if let a = audio, a.currentTime > 3 { seek(0); return }
        step(-1)
    }

    func seek(_ t: TimeInterval) {
        audio?.currentTime = t
        updateNowPlaying()
    }

    func cycleRepeat() {
        repeatMode = switch repeatMode { case .off: .all; case .all: .one; case .one: .off }
    }

    func stop() {
        audio?.stop()
        audio = nil
        current = nil
        isPlaying = false
        art = nil
        background = Artwork.defaultBackground
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func step(_ d: Int) {
        guard !tracks.isEmpty else { return }
        if shuffle, let r = tracks.randomElement() { play(r); return }
        let i = current.flatMap { tracks.firstIndex(of: $0) } ?? -d
        play(tracks[((i + d) % tracks.count + tracks.count) % tracks.count])
    }

    private func finished() {
        guard let t = current else { return }
        if repeatMode == .one { play(t); return }
        if repeatMode == .off, !shuffle, tracks.last == t {
            isPlaying = false
            updateNowPlaying()
            return
        }
        next()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.finished() }
    }

    // MARK: Lock screen / Control Center

    private func updateNowPlaying() {
        guard let t = current, let a = audio else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyPlaybackDuration: a.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: a.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: a.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let lockArt { info[MPMediaItemPropertyArtwork] = lockArt }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume(true) }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume(false) }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.prev() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let pos = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(pos) }
            return .success
        }
    }

    private func observeInterruptions() {
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let began = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            let opts = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = opts & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0
            Task { @MainActor in
                if began { self?.isPlaying = false } else if shouldResume { self?.resume(true) }
            }
        }
    }
}
