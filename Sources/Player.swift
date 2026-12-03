import AVFoundation
import CryptoKit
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
    var added: Date
}

enum RepeatMode: String {
    case off, all, one
    var icon: String { self == .one ? "repeat.1" : "repeat" }
}

enum SortMode: String, CaseIterable, Identifiable {
    case title = "Title", artist = "Artist", recent = "Recently Added"
    var id: Self { self }
}

/// Lifetime listening, saved on the phone. Songs are keyed by file name so they survive reloads.
struct ListenStats: Codable {
    var since = Date.now
    var seconds: Double = 0
    var plays = 0
    var artists: [String: Double] = [:]
    var songs: [String: Double] = [:]
    var songPlays: [String: Int] = [:]
    /// Seconds per calendar day ("2026-12-4"), for the week chart and the streak.
    var days: [String: Double] = [:]

    static func dayKey(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    static func load() -> ListenStats {
        guard let d = UserDefaults.standard.data(forKey: "stats"),
              let s = try? JSONDecoder().decode(ListenStats.self, from: d) else { return ListenStats() }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: "stats") }
    }
}

/// Cover art: read from the file's tags, downsampled with ImageIO (never decodes the full-size image), cached in memory.
/// Songs without art are cached too, so their tags aren't parsed again on every scroll.
enum Artwork {
    nonisolated(unsafe) private static let cache: NSCache<NSString, AnyObject> = {
        let c = NSCache<NSString, AnyObject>()
        c.countLimit = 1000
        c.totalCostLimit = 48 << 20 // ~48 MB of decoded art, so background playback stays light
        return c
    }()
    static let defaultBackground = Color(white: 0.18)

    private static func key(_ url: URL, _ px: CGFloat) -> NSString { "\(url.lastPathComponent)#\(Int(px))" as NSString }

    /// Small covers (list rows, mini player) are also saved as little JPEGs in Caches,
    /// so after iOS closes the app they show on the first frame instead of loading in.
    private static let diskMaxPx: CGFloat = 300
    private static let diskDir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("art", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static func diskPrefix(_ url: URL) -> String {
        SHA256.hash(data: Data(url.lastPathComponent.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func diskURL(_ url: URL, _ px: CGFloat) -> URL {
        diskDir.appendingPathComponent("\(diskPrefix(url))-\(Int(px))")
    }

    /// A deleted song's saved covers go too (a new song with the same file name must not show the old cover).
    static func forget(_ url: URL) {
        let p = diskPrefix(url)
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(atPath: diskDir.path)) ?? [] where f.hasPrefix(p) {
            try? fm.removeItem(at: diskDir.appendingPathComponent(f))
        }
    }

    /// Instant cache check: .some(image), .some(nil) when the song has no art, nil when not loaded yet.
    static func cached(_ url: URL, px: CGFloat) -> UIImage?? {
        if let hit = cache.object(forKey: key(url, px)) { return .some(hit as? UIImage) }
        // Saved on disk from an earlier launch: a few KB, decodes in well under a millisecond.
        guard px <= diskMaxPx, let data = FileManager.default.contents(atPath: diskURL(url, px).path) else { return nil }
        let img = data.isEmpty ? nil : UIImage(data: data)?.preparingForDisplay()
        remember(img, url, px)
        return .some(img)
    }

    static func load(_ url: URL, px: CGFloat) async -> UIImage? {
        if let hit = cached(url, px: px) { return hit }
        let img = await decode(url, px: px)
        // A cancelled load (row scrolled away) isn't "no art": don't remember it.
        if img == nil, Task.isCancelled { return nil }
        remember(img, url, px)
        if px <= diskMaxPx {
            // An empty file means "this song has no art".
            try? (img?.jpegData(compressionQuality: 0.85) ?? Data()).write(to: diskURL(url, px), options: .atomic)
        }
        return img
    }

    private static func remember(_ img: UIImage?, _ url: URL, _ px: CGFloat) {
        let cost = img?.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject((img as AnyObject?) ?? NSNull(), forKey: key(url, px), cost: cost)
    }

    private static func decode(_ url: URL, px: CGFloat) async -> UIImage? {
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
        return UIImage(cgImage: cg)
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
    private(set) var shuffle = UserDefaults.standard.bool(forKey: "shuffle")
    private(set) var repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "repeat") ?? "") ?? .off
    /// Songs added with Play Next / Add to Queue. They play before the rest of the list.
    private(set) var upNext: [Track] = []
    private(set) var sleepEnd: Date?
    private(set) var sleepAfterSong = false
    /// Set by any Delete button; the confirmation dialog reads it.
    var pendingDelete: Track?
    private(set) var stats = ListenStats.load()

    /// The shuffled play order (only used while shuffle is on).
    private var shuffled: [Track] = []
    /// Where we are in the list. Queued songs play without moving it.
    private var anchor: Track?

    @ObservationIgnored private var audio: AVAudioPlayer?
    @ObservationIgnored private var lockArt: MPMediaItemArtwork?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var reloading = false
    @ObservationIgnored private var reloadAgain = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var playingSince: Date?
    @ObservationIgnored private var listenedThisSong: TimeInterval = 0
    @ObservationIgnored private var meterLow: Float = -30
    @ObservationIgnored private var meterHigh: Float = -10
    @ObservationIgnored private var meterHistory: [Float] = [0, 0, 0, 0]
    @ObservationIgnored private let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    nonisolated static let exts: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf"]

    var time: TimeInterval { audio?.currentTime ?? 0 }
    var duration: TimeInterval { audio?.duration ?? 0 }
    var sleepActive: Bool { sleepEnd != nil || sleepAfterSong }
    var sleepStatus: String? {
        if let end = sleepEnd { return "Stops at \(end.formatted(date: .omitted, time: .shortened))" }
        return sleepAfterSong ? "Stops after this song" : nil
    }
    private var order: [Track] { shuffle ? shuffled : tracks }

    /// What plays after the queue (wraps around when repeating all). Capped so huge libraries stay fast.
    var upcoming: [Track] {
        let o = order
        guard let a = anchor, let i = o.firstIndex(of: a) else { return Array(o.prefix(100)) }
        var rest = Array(o[(i + 1)...].prefix(100))
        if repeatMode == .all, rest.count < 100 { rest += o[..<i].prefix(100 - rest.count) }
        return rest
    }

    override init() {
        super.init()
        // Long-form audio is Apple's setting for music apps (proper AirPlay 2 behavior).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        setupRemote()
        observeSession()
        // Show the saved song list on the very first frame, then check the folder for changes.
        if let data = try? Data(contentsOf: libraryFile),
           let items = try? JSONDecoder().decode([SavedTrack].self, from: data) {
            tracks = items.map { Track(url: dir.appendingPathComponent($0.name), title: $0.title, artist: $0.artist, added: $0.added) }
            syncAfterLibraryChange()
            restore()
        }
        Task {
            await reload()
            restore()
        }
    }

    // MARK: Library

    nonisolated private static func audioFiles(in dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)) ?? [])
            .filter { exts.contains($0.pathExtension.lowercased()) }
            // Built the same way as the saved list's URLs, so they always match.
            .map { dir.appendingPathComponent($0.lastPathComponent) }
    }

    /// Small file in Caches with every song's tags, so launch doesn't re-read all the files.
    private struct SavedTrack: Codable { let name, title, artist: String; let added: Date }
    @ObservationIgnored private let libraryFile = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("library.json")

    private func saveLibrary() {
        let items = tracks.map { SavedTrack(name: $0.url.lastPathComponent, title: $0.title, artist: $0.artist, added: $0.added) }
        let f = libraryFile
        Task.detached(priority: .utility) { try? JSONEncoder().encode(items).write(to: f, options: .atomic) }
    }

    /// Lists the folder off the main thread and only reads tags for files it hasn't seen before.
    func reload() async {
        // One at a time; a request that arrives meanwhile (like "Open with Tunes" at launch) runs right after.
        guard !reloading else { reloadAgain = true; return }
        reloading = true
        defer { reloading = false }
        repeat {
            reloadAgain = false
            await reloadOnce()
        } while reloadAgain
    }

    private func reloadOnce() async {
        let d = dir
        let urls = await Task.detached(priority: .utility) { Self.audioFiles(in: d) }.value
        let known = Dictionary(tracks.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        var list = urls.compactMap { known[$0] }
        let fresh = urls.filter { known[$0] == nil }
        if !fresh.isEmpty {
            // At most 8 files at once, so importing hundreds of songs doesn't spike memory.
            list += await withTaskGroup(of: Track.self) { group in
                var pending = fresh.makeIterator()
                for _ in 0..<8 { if let u = pending.next() { group.addTask { await Self.load(u) } } }
                var out: [Track] = []
                while let t = await group.next() {
                    out.append(t)
                    if let u = pending.next() { group.addTask { await Self.load(u) } }
                }
                return out
            }
        }
        list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        guard list != tracks else { return }
        tracks = list
        syncAfterLibraryChange()
        saveLibrary()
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
        let added = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
        return Track(url: url, title: title, artist: artist, added: added)
    }

    /// Copies on a background thread so big imports don't freeze the app. Skips songs already in the library.
    func importFiles(_ urls: [URL]) async {
        let d = dir
        await Task.detached(priority: .userInitiated) { Self.copyIn(urls, to: d) }.value
        await reload()
    }

    nonisolated private static func copyIn(_ urls: [URL], to dir: URL) {
        let fm = FileManager.default
        for u in urls {
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            let dest = dir.appendingPathComponent(u.lastPathComponent)
            guard u.standardizedFileURL.path != dest.standardizedFileURL.path, !fm.fileExists(atPath: dest.path) else { continue }
            try? fm.copyItem(at: u, to: dest)
        }
    }

    func delete(_ t: Track) {
        if current == t { stop() }
        if anchor == t { anchor = nil }
        try? FileManager.default.removeItem(at: t.url)
        Artwork.forget(t.url)
        tracks.removeAll { $0 == t }
        if favorites.remove(t.url.lastPathComponent) != nil { saveFavorites() }
        syncAfterLibraryChange()
        saveLibrary()
    }

    /// Keeps the queue and shuffle order in step with the library, and stops if the playing file is gone.
    private func syncAfterLibraryChange() {
        let all = Set(tracks)
        upNext.removeAll { !all.contains($0) }
        if shuffle {
            let kept = shuffled.filter { all.contains($0) }
            let keptSet = Set(kept)
            shuffled = kept + tracks.filter { !keptSet.contains($0) }.shuffled()
        }
        if let c = current, !all.contains(c) { stop() }
    }

    func isFavorite(_ t: Track) -> Bool { favorites.contains(t.url.lastPathComponent) }

    func toggleFavorite(_ t: Track) {
        let k = t.url.lastPathComponent
        if favorites.remove(k) == nil { favorites.insert(k) }
        saveFavorites()
    }

    private func saveFavorites() { UserDefaults.standard.set(Array(favorites), forKey: "favorites") }

    // MARK: Queue

    func playNext(_ t: Track) { upNext.insert(t, at: 0) }
    func addToQueue(_ t: Track) { upNext.append(t) }
    func removeFromQueue(_ offsets: IndexSet) { upNext.remove(atOffsets: offsets) }
    func moveQueue(_ from: IndexSet, _ to: Int) { upNext.move(fromOffsets: from, toOffset: to) }
    func clearQueue() { upNext.removeAll() }

    func playFromQueue(at i: Int) {
        guard upNext.indices.contains(i) else { return }
        let t = upNext[i]
        upNext.removeFirst(i + 1)
        start(t)
    }

    /// Jump to a song further down the list without reshuffling.
    func jump(to t: Track) {
        anchor = t
        start(t)
    }

    // MARK: Playback

    /// Plays a song the user picked. With shuffle on, a new shuffle order starts from it.
    func play(_ t: Track) {
        anchor = t
        if shuffle { reshuffle(first: t) }
        start(t)
    }

    private func start(_ t: Track, autoplay: Bool = true, at position: TimeInterval = 0) {
        guard let a = try? AVAudioPlayer(contentsOf: t.url) else {
            isPlaying = audio?.isPlaying ?? false
            return
        }
        logListening()
        listenedThisSong = 0
        audio?.stop()
        a.delegate = self
        a.isMeteringEnabled = true
        a.prepareToPlay()
        if position > 0, position < a.duration { a.currentTime = position }
        if autoplay {
            try? AVAudioSession.sharedInstance().setActive(true)
            a.play()
        }
        audio = a
        current = t
        isPlaying = a.isPlaying
        playingSince = a.isPlaying ? .now : nil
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
            if on, let f = shuffle ? tracks.randomElement() : tracks.first { play(f) }
            return
        }
        if on {
            try? AVAudioSession.sharedInstance().setActive(true)
            a.play()
        } else {
            a.pause()
            saveState()
        }
        isPlaying = a.isPlaying
        logListening()
        updateNowPlaying()
    }

    /// Adds the time played since the last check to the stats, then starts a new stretch if still playing.
    /// Runs on every play/pause/song change, so it costs nothing while music plays.
    func logListening() {
        let now = Date.now
        if let since = playingSince, let t = current {
            let d = min(now.timeIntervalSince(since), 6 * 3600)
            if d >= 1 {
                let song = t.url.lastPathComponent
                stats.seconds += d
                stats.artists[t.artist.isEmpty ? "Unknown Artist" : t.artist, default: 0] += d
                stats.songs[song, default: 0] += d
                stats.days[ListenStats.dayKey(since), default: 0] += d
                // A "play" = 30 seconds of the same song, like streaming services count it.
                if listenedThisSong < 30, listenedThisSong + d >= 30 {
                    stats.plays += 1
                    stats.songPlays[song, default: 0] += 1
                }
                listenedThisSong += d
                stats.save()
            }
        }
        playingSince = (audio?.isPlaying ?? false) ? now : nil
    }

    func resetStats() {
        stats = ListenStats()
        stats.save()
        listenedThisSong = 0
        playingSince = (audio?.isPlaying ?? false) ? .now : nil
    }

    /// 0...1 levels for the playing badge's 4 bars.
    /// The range adapts to the song (its recent loudest and quietest moments), so loud songs
    /// still bounce instead of sitting at the top, and quiet songs still move.
    func meter() -> [Float] {
        guard let a = audio, a.isPlaying else { return [0, 0, 0, 0] }
        a.updateMeters()
        var db: Float = 0
        for c in 0..<a.numberOfChannels { db += a.averagePower(forChannel: c) }
        db = max(-50, db / Float(max(1, a.numberOfChannels))) // silence is -160: don't let it wreck the range
        meterHigh = max(db, meterHigh - 0.15) // slowly forgets loud moments (~2 dB a second)
        meterLow = min(db, meterLow + 0.3)    // and quiet ones a bit faster
        if meterHigh - meterLow < 6 { meterLow = meterHigh - 6 }
        let v = max(0, min(1, (db - meterLow) / (meterHigh - meterLow)))
        meterHistory.insert(v, at: 0)
        meterHistory.removeLast()
        // Each bar shows a slightly different moment, so they ripple instead of moving in lockstep.
        return [meterHistory[2], meterHistory[0], meterHistory[1], meterHistory[3]].map { 0.12 + 0.88 * $0 }
    }

    func toggle() { resume(!(audio?.isPlaying ?? false)) }

    func next() {
        if !upNext.isEmpty { start(upNext.removeFirst()); return }
        step(1)
    }

    func prev() {
        if time > 3 { seek(0); return }
        // Coming back from a queued song returns to the song the list was on.
        if let a = anchor, current != a { start(a); return }
        step(-1)
    }

    func seek(_ t: TimeInterval) {
        audio?.currentTime = t
        updateNowPlaying()
    }

    func toggleShuffle() {
        shuffle.toggle()
        UserDefaults.standard.set(shuffle, forKey: "shuffle")
        if shuffle { reshuffle(first: anchor ?? current) }
    }

    func cycleRepeat() {
        repeatMode = switch repeatMode { case .off: .all; case .all: .one; case .one: .off }
        UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeat")
    }

    func stop() {
        logListening()
        playingSince = nil
        audio?.stop()
        audio = nil
        current = nil
        isPlaying = false
        art = nil
        background = Artwork.defaultBackground
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        saveState()
    }

    private func reshuffle(first: Track?) {
        var s = tracks.shuffled()
        if let f = first, let i = s.firstIndex(of: f) { s.swapAt(0, i) }
        shuffled = s
    }

    private func step(_ d: Int) {
        let o = order
        guard !o.isEmpty else { return }
        let i = anchor.flatMap { o.firstIndex(of: $0) } ?? (d > 0 ? -1 : 0)
        let t = o[((i + d) % o.count + o.count) % o.count]
        anchor = t
        start(t)
    }

    private func finished() {
        guard let t = current else { return }
        logListening()
        if sleepAfterSong {
            sleepAfterSong = false
            isPlaying = false
            updateNowPlaying()
            return
        }
        if repeatMode == .one { start(t); return }
        if upNext.isEmpty, repeatMode == .off, anchor == order.last {
            isPlaying = false
            updateNowPlaying()
            return
        }
        next()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.finished() }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        Task { @MainActor in self.next() }
    }

    // MARK: Sleep timer

    /// Fades out over the last 6 seconds, then pauses. nil turns the timer off.
    func setSleepTimer(minutes: Int?) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepAfterSong = false
        sleepEnd = nil
        audio?.volume = 1
        guard let m = minutes else { return }
        let total = Double(m * 60)
        let end = Date.now.addingTimeInterval(total)
        sleepEnd = end
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(total - 6))
            guard !Task.isCancelled, let self else { return }
            // Woke up long after the end (app was suspended while paused): the timer already ran out.
            guard Date.now < end.addingTimeInterval(20) else { self.sleepEnd = nil; return }
            self.audio?.setVolume(0, fadeDuration: 6)
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self.resume(false)
            self.audio?.volume = 1
            self.sleepEnd = nil
        }
    }

    func sleepAtEndOfSong() {
        setSleepTimer(minutes: nil)
        sleepAfterSong = true
    }

    // MARK: Remember the last song between launches

    func saveState() {
        logListening()
        let d = UserDefaults.standard
        d.set(current?.url.lastPathComponent, forKey: "lastSong")
        d.set(time, forKey: "lastTime")
    }

    private func restore() {
        guard current == nil, let name = UserDefaults.standard.string(forKey: "lastSong"),
              let t = tracks.first(where: { $0.url.lastPathComponent == name }) else { return }
        anchor = t
        start(t, autoplay: false, at: UserDefaults.standard.double(forKey: "lastTime"))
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
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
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

    private func observeSession() {
        let nc = NotificationCenter.default
        // Calls, alarms, Siri: show paused, and pick back up if iOS says we should.
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let began = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            let opts = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = opts & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0
            Task { @MainActor in
                guard let self else { return }
                if began {
                    self.resumeAfterInterruption = self.isPlaying
                    self.isPlaying = false
                    self.logListening()
                    self.updateNowPlaying()
                } else if shouldResume, self.resumeAfterInterruption {
                    self.resumeAfterInterruption = false
                    self.resume(true)
                }
            }
        }
        // Headphones unplugged or Bluetooth disconnected: pause instead of blasting the speaker.
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let reason = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in self?.resume(false) }
        }
    }
}
