import Accelerate
import AVFoundation
import CryptoKit
import Dispatch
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
struct ListenStats: Codable, Sendable {
    var since = Date.now
    var seconds: Double = 0
    var plays = 0
    var artists: [String: Double] = [:]
    var songs: [String: Double] = [:]
    var songPlays: [String: Int] = [:]
    /// Seconds per calendar day ("2026-12-4"), for the week chart and the streak.
    var days: [String: Double] = [:]
    /// When each song was first and last played (only known for listening after this was added).
    var firstPlayed: [String: Date] = [:]
    var lastPlayed: [String: Date] = [:]
    /// Seconds per hour of the day ("0"..."23"), for When You Listen (only known for listening after this was added).
    var hours: [String: Double] = [:]
    /// Per calendar month ("2026-12"), for the Wrapped recap of a month or a year (only known from 3.0 on).
    var months: [String: Period] = [:]
    /// When month tracking began (3.0): days before it have no month data, so Wrapped's month/year leaves them out.
    var monthsSince: Date?

    struct Period: Codable, Sendable {
        var seconds: Double = 0
        var plays = 0
        var songs: [String: Double] = [:]
        var songPlays: [String: Int] = [:]
        var artists: [String: Double] = [:]

        mutating func merge(_ o: Period) {
            seconds += o.seconds
            plays += o.plays
            songs.merge(o.songs, uniquingKeysWith: +)
            songPlays.merge(o.songPlays, uniquingKeysWith: +)
            artists.merge(o.artists, uniquingKeysWith: +)
        }
    }

    static func monthKey(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: d)
        return "\(c.year ?? 0)-\(c.month ?? 0)"
    }

    /// A play that counted, for the totals and its month.
    mutating func countPlay(_ song: String, at d: Date) {
        plays += 1
        songPlays[song, default: 0] += 1
        months[Self.monthKey(d), default: Period()].plays += 1
        months[Self.monthKey(d), default: Period()].songPlays[song, default: 0] += 1
    }

    static func dayKey(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    /// Its own file: UserDefaults is read whole at launch and rewritten whole on every save, so a growing stats blob
    /// there slowed launch and every pause/skip. Older versions kept it in UserDefaults: read once, moved on next save.
    static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("stats.json", isDirectory: false)
    /// The last good copy, renewed once per launch, for when stats.json is damaged.
    static let backup = file.deletingPathExtension().appendingPathExtension("backup.json")
    /// stats.json exists but can't be read right now: saving would replace the real numbers with a near-empty file.
    nonisolated(unsafe) private static var blocked = false

    static func load() -> ListenStats {
        func decode(_ d: Data?) -> ListenStats? { d.flatMap { try? JSONDecoder().decode(ListenStats.self, from: $0) } }
        let main = try? Data(contentsOf: file)
        if let main, let s = decode(main) {
            DispatchQueue.global(qos: .utility).async { try? main.write(to: backup, options: .atomic) }
            return s
        }
        if let s = decode(try? Data(contentsOf: backup)) ?? decode(UserDefaults.standard.data(forKey: "stats")) { return s }
        blocked = main == nil && FileManager.default.fileExists(atPath: file.path)
        return ListenStats()
    }

    /// Reset Listening Stats: the old copy goes too, so it can't come back.
    static func forgetSaved() {
        blocked = false
        try? FileManager.default.removeItem(at: backup)
    }

    /// Import → Replace: the user chose these numbers over the unreadable file, so they may be saved.
    static func allowSaving() { blocked = false }

    func save() {
        guard !Self.blocked, let d = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? d.write(to: Self.file, options: .atomic)) != nil { UserDefaults.standard.removeObject(forKey: "stats") }
    }

    /// Adds a listening stretch, split at hour (and so day) boundaries: a stretch over midnight lands on both days,
    /// and the When You Listen chart doesn't get a multi-hour blob in one bucket.
    mutating func addListening(_ d: TimeInterval, from start: Date, to end: Date, song: String, artist: String) {
        guard d > 0, end > start else { return }
        seconds += d
        artists[artist, default: 0] += d
        songs[song, default: 0] += d
        if firstPlayed[song] == nil { firstPlayed[song] = start }
        lastPlayed[song] = end
        let cal = Calendar.current
        var cursor = start
        while cursor < end {
            // A DST change can make an "hour" odd: always move forward, or a whole-day jump would loop here.
            let hourEnd = cal.dateInterval(of: .hour, for: cursor)?.end ?? end
            let chunkEnd = min(max(hourEnd, cursor.addingTimeInterval(1)), end)
            let chunk = chunkEnd.timeIntervalSince(cursor)
            days[Self.dayKey(cursor), default: 0] += chunk
            let m = Self.monthKey(cursor)
            if monthsSince == nil { monthsSince = cursor }
            months[m, default: Period()].seconds += chunk
            months[m, default: Period()].songs[song, default: 0] += chunk
            months[m, default: Period()].artists[artist, default: 0] += chunk
            hours[String(cal.component(.hour, from: cursor)), default: 0] += chunk
            cursor = chunkEnd
        }
    }

    /// Adds another set of stats on top of this one (Import → Add).
    mutating func merge(_ o: ListenStats) {
        since = min(since, o.since)
        seconds += o.seconds
        plays += o.plays
        artists.merge(o.artists, uniquingKeysWith: +)
        songs.merge(o.songs, uniquingKeysWith: +)
        songPlays.merge(o.songPlays, uniquingKeysWith: +)
        days.merge(o.days, uniquingKeysWith: +)
        firstPlayed.merge(o.firstPlayed, uniquingKeysWith: min)
        lastPlayed.merge(o.lastPlayed, uniquingKeysWith: max)
        hours.merge(o.hours, uniquingKeysWith: +)
        for (k, v) in o.months { months[k, default: Period()].merge(v) }
        if let a = o.monthsSince { monthsSince = min(monthsSince ?? a, a) }
    }

    /// Readable JSON file for Export. nil if it couldn't be made, so an empty file is never saved as a backup.
    func exported() -> Data? {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try? e.encode(self)
    }

    /// nil if the file isn't a stats export. Every field is optional when decoding, so any JSON object would pass as
    /// empty stats: the two totals every export has must be there, with believable numbers.
    static func imported(from data: Data) -> ListenStats? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["seconds"] != nil, object["plays"] != nil else { return nil }
        let iso = JSONDecoder()
        iso.dateDecodingStrategy = .iso8601
        guard let s = (try? iso.decode(ListenStats.self, from: data)) ?? (try? JSONDecoder().decode(ListenStats.self, from: data))
        else { return nil }
        func sane(_ v: Double) -> Bool { v >= 0 && v <= 1e10 }
        guard sane(s.seconds), sane(Double(s.plays)),
              s.artists.values.allSatisfy(sane), s.songs.values.allSatisfy(sane), s.days.values.allSatisfy(sane),
              s.songPlays.values.allSatisfy({ sane(Double($0)) }) else { return nil }
        return s
    }

    /// A deleted song's own numbers go (lifetime totals stay), so a new file with the same name starts from zero.
    mutating func forgetSong(_ name: String) {
        songs[name] = nil
        songPlays[name] = nil
        firstPlayed[name] = nil
        lastPlayed[name] = nil
        for k in months.keys {
            months[k]?.songs[name] = nil
            months[k]?.songPlays[name] = nil
        }
    }

}

/// Reads every field as optional, so adding a field later can never fail the decode and wipe someone's lifetime stats.
extension ListenStats {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        since = try c.decodeIfPresent(Date.self, forKey: .since) ?? since
        seconds = try c.decodeIfPresent(Double.self, forKey: .seconds) ?? 0
        plays = try c.decodeIfPresent(Int.self, forKey: .plays) ?? 0
        artists = try c.decodeIfPresent([String: Double].self, forKey: .artists) ?? [:]
        songs = try c.decodeIfPresent([String: Double].self, forKey: .songs) ?? [:]
        songPlays = try c.decodeIfPresent([String: Int].self, forKey: .songPlays) ?? [:]
        days = try c.decodeIfPresent([String: Double].self, forKey: .days) ?? [:]
        firstPlayed = (try? c.decodeIfPresent([String: Date].self, forKey: .firstPlayed)) ?? [:]
        lastPlayed = (try? c.decodeIfPresent([String: Date].self, forKey: .lastPlayed)) ?? [:]
        hours = (try? c.decodeIfPresent([String: Double].self, forKey: .hours)) ?? [:]
        months = (try? c.decodeIfPresent([String: Period].self, forKey: .months)) ?? [:]
        monthsSince = try? c.decodeIfPresent(Date.self, forKey: .monthsSince)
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
    /// Posted with the file URLs whose saved covers were cleared, so visible rows reload a replaced cover.
    static let cacheCleared = Notification.Name("PulseArtworkCacheCleared")

    private static let lock = NSLock()
    /// Bumped when a song's covers are forgotten: its old cache entries just stop matching (the rest stay cached).
    nonisolated(unsafe) private static var generation: [String: Int] = [:]
    /// Keys with no saved cover on disk yet, so a loading row doesn't re-read the disk on every redraw.
    nonisolated(unsafe) private static var diskMisses = Set<NSString>()
    /// Coalesces concurrent loads for the same (song, size, generation) so two views never decode the same file twice.
    nonisolated(unsafe) private static var inFlight: [String: Task<UIImage?, Never>] = [:]

    private static func currentGeneration(_ url: URL) -> Int {
        lock.withLock { generation[url.lastPathComponent] ?? 0 }
    }

    private static func keyString(_ url: URL, _ px: CGFloat, gen: Int) -> String {
        "\(url.lastPathComponent)#\(Int(px))#\(gen)"
    }

    private static func key(_ url: URL, _ px: CGFloat) -> NSString {
        keyString(url, px, gen: currentGeneration(url)) as NSString
    }

    /// Small covers (list rows, mini player, stats) share one canonical JPEG in Caches,
    /// so after iOS closes the app they show on the first frame instead of loading in.
    private static let diskMaxPx: CGFloat = 192
    private static let diskDir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("art", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// Where the saved covers live, for Settings → Storage.
    static var folder: URL { diskDir }

    /// File name → hashed prefix. Worked out once per song.
    nonisolated(unsafe) private static var prefixes: [String: String] = [:]
    private static let hex = Array("0123456789abcdef".utf8)

    private static func diskPrefix(_ url: URL) -> String {
        let n = url.lastPathComponent
        if let p = lock.withLock({ prefixes[n] }) { return p }
        var out = [UInt8]()
        out.reserveCapacity(24)
        for b in SHA256.hash(data: Data(n.utf8)).prefix(12) {
            out.append(hex[Int(b >> 4)])
            out.append(hex[Int(b & 0x0f)])
        }
        let p = String(decoding: out, as: UTF8.self)
        lock.withLock { prefixes[n] = p }
        return p
    }

    private static func diskURL(_ url: URL) -> URL {
        diskDir.appendingPathComponent("\(diskPrefix(url))-\(Int(diskMaxPx))", isDirectory: false)
    }

    private static func slot(_ px: CGFloat) -> CGFloat { px <= diskMaxPx ? diskMaxPx : px }

    /// Deleted songs' covers go too (a new song with the same file name must not show the old cover).
    static func forget(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Memory keys are per pixel size and NSCache can't list them: a new generation makes only these songs miss.
        lock.withLock {
            for u in urls { generation[u.lastPathComponent, default: 0] += 1 }
            diskMisses.removeAll()
        }
        // Delete each song's canonical disk thumbnail directly (no full-folder scan on the main thread).
        let fm = FileManager.default
        for u in urls { try? fm.removeItem(at: diskURL(u)) }
        // Rows keep their own copy of a loaded image; tell them this song's cover is no longer current.
        NotificationCenter.default.post(name: Self.cacheCleared, object: Set(urls))
    }

    /// Instant cache check: .some(image), .some(nil) when the song has no art, nil when not loaded yet.
    static func cached(_ url: URL, px: CGFloat) -> UIImage?? {
        let s = slot(px)
        let k = key(url, s)
        if let hit = cache.object(forKey: k) { return .some(hit as? UIImage) }
        if lock.withLock({ diskMisses.contains(k) }) { return nil }
        // Saved on disk from an earlier launch: a few KB. `UIImage(data:)` decodes lazily, unlike
        // `preparingForDisplay()`, which Apple documents as synchronous and says not to use on the main thread.
        // This method is called from view bodies, so it must stay cheap.
        guard s <= diskMaxPx else { return nil }
        guard let data = FileManager.default.contents(atPath: diskURL(url).path) else {
            lock.withLock {
                if diskMisses.count > 4096 { diskMisses.removeAll() }
                _ = diskMisses.insert(k)
            }
            return nil
        }
        let img = data.isEmpty ? nil : UIImage(data: data)
        remember(img, key: k)
        return .some(img)
    }

    /// The small copy saved on disk/memory for this song (list rows, mini player), or nil if there's none or it has no art.
    static func anySmall(_ url: URL) -> UIImage? {
        if case .some(let img) = cached(url, px: diskMaxPx) { return img }
        return nil
    }

    static func load(_ url: URL, px: CGFloat) async -> UIImage? {
        let s = slot(px)
        if let hit = cached(url, px: s) { return hit }
        let gen = currentGeneration(url)
        let ks = keyString(url, s, gen: gen)
        let k = ks as NSString
        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = inFlight[ks] { return existing }
            let t = Task<UIImage?, Never> {
                defer { lock.withLock { _ = inFlight.removeValue(forKey: ks) } }
                let (img, sure) = await decode(url, px: s)
                // A failed load (file busy) isn't "no art": don't remember it, or the empty marker would hide the cover.
                if img == nil, !sure { return nil }
                // If `forget` ran while decoding, drop this stale cover instead of poisoning the new generation.
                guard currentGeneration(url) == gen else { return nil }
                remember(img, key: k)
                if s <= diskMaxPx {
                    // An empty file means "this song has no art".
                    try? (img?.jpegData(compressionQuality: 0.85) ?? Data()).write(to: diskURL(url), options: .atomic)
                }
                return img
            }
            inFlight[ks] = t
            return t
        }
        return await task.value
    }

    private static func remember(_ img: UIImage?, key k: NSString) {
        let cost = img?.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        lock.withLock { _ = diskMisses.remove(k) }
        cache.setObject((img as AnyObject?) ?? NSNull(), forKey: k, cost: cost)
    }

    /// `sure` is false when the tags couldn't be read at all (a transient failure), true when the answer is final.
    private static func decode(_ url: URL, px: CGFloat) async -> (UIImage?, sure: Bool) {
        guard let items = try? await AVURLAsset(url: url).load(.commonMetadata) else { return (nil, false) }
        guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first
        else { return (nil, true) }
        guard let data = try? await item.load(.dataValue) else { return (nil, false) }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: px,
              ] as CFDictionary)
        else { return (nil, true) }
        return (UIImage(cgImage: cg), true)
    }

    /// Big art for the player plus its colors, all made off the main thread.
    static func forPlayer(_ url: URL) async -> UIImage? {
        guard let img = await load(url, px: 1000) else { return nil }
        _ = shades(of: img)
        return img
    }

    /// A cover's background color and 3×3 mesh colors, worked out once per image and kept with it
    /// (a song change with the cover already in memory then does no drawing on the main thread).
    final class Shades: Sendable {
        let background: Color
        let palette: [Color]
        init(background: Color, palette: [Color]) { self.background = background; self.palette = palette }
    }

    nonisolated(unsafe) private static let shadesKey = UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))

    static func shades(of img: UIImage) -> Shades {
        if let s = objc_getAssociatedObject(img, shadesKey) as? Shades { return s }
        let s = computeShades(of: img)
        objc_setAssociatedObject(img, shadesKey, s, .OBJC_ASSOCIATION_RETAIN)
        return s
    }

    static let defaultPalette = [Color](repeating: Color(white: 0.18), count: 9)

    /// One 6×6 downsample feeds both the overall background (all 36 pixels) and the 3×3 moving mesh (each 2×2 block),
    /// halving image resampling work on song changes while keeping colors readable under white text.
    private static func computeShades(of img: UIImage) -> Shades {
        guard let cg = img.cgImage else { return Shades(background: defaultBackground, palette: defaultPalette) }
        var px = [UInt8](repeating: 0, count: 6 * 6 * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: 6, height: 6, bitsPerComponent: 8, bytesPerRow: 24,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 6, height: 6))
            return true
        }
        guard ok else { return Shades(background: defaultBackground, palette: defaultPalette) }

        var totalR = 0, totalG = 0, totalB = 0
        var colors: [Color] = []
        colors.reserveCapacity(9)
        for row in 0..<3 {
            for col in 0..<3 {
                var r = 0, g = 0, b = 0
                for dy in 0..<2 {
                    for dx in 0..<2 {
                        let i = ((row * 2 + dy) * 6 + (col * 2 + dx)) * 4
                        r += Int(px[i]); g += Int(px[i + 1]); b += Int(px[i + 2])
                    }
                }
                totalR += r; totalG += g; totalB += b
                var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
                UIColor(red: CGFloat(r) / 1020, green: CGFloat(g) / 1020, blue: CGFloat(b) / 1020, alpha: 1)
                    .getHue(&h, saturation: &s, brightness: &v, alpha: nil)
                colors.append(Color(hue: h, saturation: min(s * 1.5, 0.85), brightness: min(max(v * 1.1, 0.22), 0.58)))
            }
        }
        let n = CGFloat(36 * 255)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
        UIColor(red: CGFloat(totalR) / n, green: CGFloat(totalG) / n, blue: CGFloat(totalB) / n, alpha: 1)
            .getHue(&h, saturation: &s, brightness: &v, alpha: nil)
        let bg = Color(hue: h, saturation: min(s, 0.6), brightness: min(max(v, 0.22), 0.42))
        return Shades(background: bg, palette: colors)
    }

    /// Shown on the lock screen when a song has no cover art.
    static let placeholder: UIImage = {
        let s: CGFloat = 600
        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s)).image { ctx in
            let colors = [UIColor(red: 99 / 255, green: 99 / 255, blue: 102 / 255, alpha: 1).cgColor,
                          UIColor(red: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: nil, colors: colors, locations: nil) {
                ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: s, y: s), options: [])
            }
            let cfg = UIImage.SymbolConfiguration(pointSize: 250, weight: .semibold)
            if let note = UIImage(systemName: "music.note", withConfiguration: cfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                note.draw(at: CGPoint(x: (s - note.size.width) / 2, y: (s - note.size.height) / 2))
            }
        }
    }()

    /// The cover as a plain 8-bit sRGB JPEG for iOS 27's Lock Screen. Gray, CMYK, 16-bit or see-through covers show fine
    /// in the app, but iOS refuses a picture in a format it doesn't support and leaves the cover blank.
    static func systemJPEG(_ img: UIImage) -> Data {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        f.preferredRange = .standard
        return UIGraphicsImageRenderer(size: img.size, format: f).jpegData(withCompressionQuality: 0.9) { _ in
            img.draw(in: CGRect(origin: .zero, size: img.size))
        }
    }

    /// Built outside the main actor with a @Sendable handler: MediaPlayer calls it on a background
    /// thread, and a main-actor closure here traps at runtime.
    static func nowPlaying(_ img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { @Sendable _ in img }
    }
}

/// What Pulse keeps on disk, split up for Settings → Storage.
struct StorageBreakdown: Sendable {
    var songs: Int64 = 0
    var artwork: Int64 = 0
    var lyrics: Int64 = 0
    var data: Int64 = 0
    var songCount = 0
    var total: Int64 { songs + artwork + lyrics + data }
}

/// How far an import is, shown under the library's title.
struct ImportProgress {
    var done = 0
    let total: Int
    var text: String { total == 1 ? "Adding song…" : "Adding \(min(done + 1, total)) of \(total)…" }
}

/// A file an import had to leave out, and why (the raw value is what the alert says).
struct SkippedFile: Sendable {
    enum Reason: String, Sendable {
        case format = "Pulse plays MP3, AAC (M4A, M4B), WAV, AIFF, FLAC and CAF files that aren't damaged or copy-protected."
        case space = "Your iPhone is out of storage."
        case unreadable = "The file couldn't be read. If it's in iCloud, check your connection and try again."
    }
    let name: String
    let reason: Reason

    init(_ name: String, _ reason: Reason) { self.name = name; self.reason = reason }
    init(_ name: String, error: any Error) {
        self.init(name, (error as? CocoaError)?.code == .fileWriteOutOfSpace ? .space : .unreadable)
    }
}

@MainActor @Observable
final class Player: NSObject, AVAudioPlayerDelegate {
    private(set) var tracks: [Track] = []
    private(set) var current: Track?
    private(set) var isPlaying = false {
        didSet { if isPlaying, !oldValue { resumeAfterInterruption = false; claimNowPlaying() } }
    }
    /// iOS 27: the Now Playing framework runs the Lock Screen (with a Favorite control). Kept as AnyObject so this
    /// file still builds without iOS 27 types; nil = the classic MPNowPlayingInfoCenter code below is in charge.
    @ObservationIgnored private var nowPlayingBridge: AnyObject?
    /// False while iOS has only woken Pulse in the background (Play in Control Center after it was closed).
    private var opened = false
    /// Set through `show(_:)`, which also sets the colors made from it.
    private(set) var art: UIImage?
    /// Part of the cover's id for iOS 27, which caches covers by id. New at every launch and bumped when the playing song's
    /// cover is replaced, so an old or failed cover never sticks.
    private(set) var artworkVersion = Int(Date.now.timeIntervalSince1970)
    /// Nine colors from the cover, row by row (top left first), for the moving background in the full player.
    private(set) var palette = Artwork.defaultPalette
    private(set) var background = Artwork.defaultBackground
    private(set) var favorites = Set(UserDefaults.standard.stringArray(forKey: "favorites") ?? [])
    private(set) var shuffle = UserDefaults.standard.bool(forKey: "shuffle")
    /// The playing song's lyrics: timed (LRCLIB) or plain (the file's own tags, or LRCLIB's plain text).
    private(set) var lyrics: Lyrics?
    /// Still looking: the saved copy, the file's tags, then LRCLIB.
    private(set) var lyricsLoading = false
    @ObservationIgnored private var lyricsTask: Task<Void, Never>?
    /// File name the lyrics belong to, so repeat-one doesn't load them again.
    @ObservationIgnored private var lyricsFor: String?
    /// LRCLIB couldn't be asked (offline): the next start of this song asks again.
    @ObservationIgnored private var lyricsRetry = false
    private(set) var repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "repeat") ?? "") ?? .off
    /// Songs added with Play Next / Add to Queue. They play before the rest of the list.
    private(set) var upNext: [Track] = []
    /// Set by any Delete button; the confirmation dialog reads it.
    var pendingDelete: Track?
    /// Set by a song's ⋯ → Song Stats; the library shows the sheet.
    var infoTrack: Track?
    private(set) var stats = ListenStats.load()
    /// Set after an import that skipped files (a format Pulse can't play, a failed copy); the library shows it once.
    var importNotice: String?
    /// Set when a song's file couldn't be deleted: the song stays, and the screen in front says so.
    var deleteNotice: String?
    private(set) var importProgress: ImportProgress?
    /// No saved song list yet: the folder is still being read, so an empty library isn't really empty.
    private(set) var libraryLoading = true

    /// The shuffled play order (only used while shuffle is on).
    private var shuffled: [Track] = []
    /// The list playback runs through when shuffle is off: the songs as shown when you picked one
    /// (favorites only, search, sort), or your own order after dragging in the queue. nil = whole library.
    private var context: [Track]?
    /// Where we are in the list. Queued songs play without moving it.
    private var anchor: Track?
    /// The list is the whole library in another order (sorted or dragged): songs added later still join its end.
    @ObservationIgnored private var contextFollowsLibrary = false

    @ObservationIgnored private var audio: AVAudioPlayer?
    @ObservationIgnored private var lockArt: MPMediaItemArtwork?
    /// Gapless: the next song, opened and buffered before this one ends, then started at the exact end.
    @ObservationIgnored private var preload: (track: Track, player: AVAudioPlayer, armed: Bool)?
    @ObservationIgnored private var gaplessTask: Task<Void, Never>?
    /// Crossfade: the old song keeps fading out here after the new one has taken over.
    @ObservationIgnored private var fadingOut: AVAudioPlayer?
    /// The saved queue is back. Saving before that would replace it with an empty one.
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var reloading = false
    @ObservationIgnored private var reloadAgain = false
    /// Callers that asked for a reload while one was already running, woken when that reload (and its follow-up) is done.
    @ObservationIgnored private var reloadWaiters: [CheckedContinuation<Void, Never>] = []
    /// File names whose tags must be read again (a song replaced by a re-tagged version).
    @ObservationIgnored private var metadataRefresh: Set<String> = []
    /// Imports run one after another (multi-file AirDrop can send several "Open with" events at once).
    @ObservationIgnored private var importTail: Task<Void, Never>?
    /// One writer at a time, so two quick library changes can't land on disk in the wrong order.
    @ObservationIgnored private var librarySaveTask: Task<Void, Never>?
    /// One serial queue for stats.json and queue.json. Each file has a latest-wins writer: skipping through ten songs
    /// encodes and writes each file once instead of ten times, and a flush still waits for both.
    nonisolated private static let saver = DispatchQueue(label: "Pulse.queue-save", qos: .utility)
    nonisolated private static let queueURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("queue.json", isDirectory: false)
    @ObservationIgnored private let statsWriter = LatestWriter<ListenStats>(queue: Player.saver) { $0.save() }
    @ObservationIgnored private let queueWriter = LatestWriter<QueueSnapshot>(queue: Player.saver) { $0.write(to: Player.queueURL) }
    @ObservationIgnored private var positionTask: Task<Void, Never>?
    /// Seconds already counted towards a play for the song restored at launch, so a relaunch mid-song doesn't count it twice.
    @ObservationIgnored private var resumedListening: (name: String, seconds: Double)?
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var interruptedOnHeadphones = false
    @ObservationIgnored private var playingSince: Date?
    @ObservationIgnored private var listenedThisSong: TimeInterval = 0
    @ObservationIgnored private var meterLow: Float = -30
    @ObservationIgnored private var meterHigh: Float = -10
    @ObservationIgnored private var meterHistory: [Float] = [0, 0, 0, 0, 0, 0, 0]
    @ObservationIgnored private let spectrum = Spectrum()
    /// The FFT reads and decodes a slice of the file: done here, off the main thread, one slice at a time.
    @ObservationIgnored private let spectrumQueue = DispatchQueue(label: "spectrum", qos: .userInitiated)
    @ObservationIgnored private var spectrumBusy = false
    @ObservationIgnored private var spectrumBands: [Float]?
    @ObservationIgnored private var spectrumFailed: URL?
    @ObservationIgnored private let dir = Player.musicFolder()
    nonisolated static let exts: Set<String> = ["mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "aifc", "flac", "caf"]

    /// Songs live in a private folder inside the app (Library/Application Support/Music) that the Files app can't see.
    nonisolated private static func musicFolder() -> URL {
        let fm = FileManager.default
        let music = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Music", isDirectory: true)
        try? fm.createDirectory(at: music, withIntermediateDirectories: true)
        return music
    }

    /// Background startup housekeeping: clean stray `.incoming-` temps, migrate legacy Documents audio files,
    /// and return any stranded `Documents/Inbox` files to import through the normal deduplicated path.
    nonisolated private static func startupHousekeeping(music: URL) -> [URL] {
        let fm = FileManager.default
        for old in (try? fm.contentsOfDirectory(at: music, includingPropertiesForKeys: nil, options: [])) ?? []
        where old.lastPathComponent.hasPrefix(".incoming-") {
            try? fm.removeItem(at: old)
        }
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var moved: [URL] = []
        for u in (try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        where exts.contains(u.pathExtension.lowercased()) {
            guard audioDuration(u) != nil else { continue }
            let dest = music.appendingPathComponent(u.lastPathComponent, isDirectory: false)
            if !fm.fileExists(atPath: dest.path), (try? fm.moveItem(at: u, to: dest)) != nil {
                moved.append(dest)
            }
        }
        if !moved.isEmpty { keepReadableWhenLocked(moved) }
        let inbox = docs.appendingPathComponent("Inbox", isDirectory: true)
        return ((try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { exts.contains($0.pathExtension.lowercased()) }
    }

    var time: TimeInterval { audio?.currentTime ?? 0 }
    /// How long sound takes from the app to your ears: tiny on the speaker, ~0.15–0.3 s over Bluetooth.
    @ObservationIgnored private(set) var outputLatency = AVAudioSession.sharedInstance().outputLatency
    /// The position you're actually hearing. Lyrics follow this, so they don't run ahead on Bluetooth speakers.
    /// Right after a jump (a tapped lyric line, the scrub bar) the delay would light the line before the one you
    /// picked for a moment: never show earlier than where you jumped to.
    var lyricsTime: TimeInterval { max(0, time - outputLatency, min(lyricsFloor, time)) }
    @ObservationIgnored private var lyricsFloor: TimeInterval = 0
    var duration: TimeInterval { audio?.duration ?? 0 }
    private var order: [Track] { shuffle ? shuffled : (context ?? tracks) }

    /// What plays after the queue (wraps around when repeating all). Capped so huge libraries stay fast.
    var upcoming: [Track] {
        // Repeat One only has the current song coming up. While Playing Next still has songs, they are shown there
        // instead; this section would be a lie (the last queued song is what repeats after them).
        if repeatMode == .one {
            guard upNext.isEmpty, let c = current else { return [] }
            return [c]
        }
        let o = order
        guard let a = anchor, let i = o.firstIndex(of: a) else { return Array(o.prefix(100)) }
        var rest = Array(o[(i + 1)...].prefix(100))
        if repeatMode == .all, rest.count < 100 {
            rest += o[..<i].prefix(100 - rest.count)
            // After the last song the next cycle starts at the anchor again (on a one-song loop, that's all there is).
            if rest.count < 100 { rest.append(o[i]) }
        }
        return rest
    }

    /// True when `upcoming`'s last row is the wrapped-around current anchor (Repeat All with ≤ 100 songs).
    var upcomingEndsWithWrappedAnchor: Bool {
        guard repeatMode == .all, let a = anchor else { return false }
        let o = order
        return o.count <= 100 && o.contains(a)
    }

    /// Full count of upcoming songs (before the 100-row UI cap), so the queue can show "…and X more".
    var upcomingTotalCount: Int {
        if repeatMode == .one { return (upNext.isEmpty && current != nil) ? 1 : 0 }
        let o = order
        guard let a = anchor, let i = o.firstIndex(of: a) else { return o.count }
        return repeatMode == .all ? o.count : o.count - 1 - i
    }

    override init() {
        super.init()
        // A relaunch while a song was playing: its 30-second play already counted, don't count it again.
        if let n = UserDefaults.standard.string(forKey: "listenedSong") {
            resumedListening = (n, UserDefaults.standard.double(forKey: "listenedSeconds"))
        }
        // Long-form audio is Apple's setting for music apps (proper AirPlay 2 behavior).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        useModernNowPlaying()
        // Music Haptics was removed (3.6): its saved tracks and settings go.
        let fm = FileManager.default
        let haptics = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Haptics", isDirectory: true)
        if fm.fileExists(atPath: haptics.path) { try? fm.removeItem(at: haptics) }
        for k in ["musicHaptics", "musicHapticsPaused", "musicHapticsStrength"] { UserDefaults.standard.removeObject(forKey: k) }
        observeSession()
        // Up to 4.0.6 the song list was in Caches, which iOS empties when storage is low.
        try? fm.moveItem(at: fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("library.json"), to: libraryFile)
        // Show the saved song list on the very first frame, then check the folder for changes.
        if let data = try? Data(contentsOf: libraryFile),
           let items = try? JSONDecoder().decode([SavedTrack].self, from: data) {
            tracks = items.map { Track(url: dir.appendingPathComponent($0.name, isDirectory: false), title: $0.title, artist: $0.artist, added: $0.added) }
            libraryLoading = false
            restore()
        }
        let d = dir
        let housekeeping = Task.detached(priority: .utility) { Self.startupHousekeeping(music: d) }
        // Imports wait for it: its cleanup of leftover copies could delete a song that's just being added
        // (an AirDrop that launched the app).
        importTail = Task { _ = await housekeeping.value }
        Task {
            let inbox = await housekeeping.value
            if !inbox.isEmpty { await importFiles(inbox) }
            await reload()
            restore()
        }
        // One-time sweep so songs added by earlier versions stay readable while the phone is locked.
        if !UserDefaults.standard.bool(forKey: "migratedFileProtection") {
            Task.detached(priority: .utility) {
                Self.keepReadableWhenLocked([d] + (Self.audioFiles(in: d) ?? []))
                UserDefaults.standard.set(true, forKey: "migratedFileProtection")
            }
        }
    }

    /// Songs must stay readable with the screen off. A file that arrives by AirDrop or "Open with" carries iOS's strictest
    /// protection ("complete"): about 10 seconds after the phone locks it can't be read anymore. The song that was playing
    /// then hit a read error and skipped, and the next song (or the gapless one opened ahead) wouldn't open, so Pulse jumped
    /// to some other song. That's the "phone off in the bus, and it changes song" bug. Every song (and the folder, so new
    /// files inherit it) gets the normal app protection: readable once the phone has been unlocked after a restart.
    nonisolated static func keepReadableWhenLocked(_ urls: [URL]) {
        let fm = FileManager.default
        let wanted = FileProtectionType.completeUntilFirstUserAuthentication
        for u in urls {
            let now = (try? fm.attributesOfItem(atPath: u.path))?[.protectionKey] as? FileProtectionType
            guard now != wanted, now != FileProtectionType.none else { continue }
            try? fm.setAttributes([.protectionKey: wanted], ofItemAtPath: u.path)
        }
    }

    // MARK: Library

    /// nil if the folder can't be read (then the library is left alone instead of being wiped).
    nonisolated private static func audioFiles(in dir: URL) -> [URL]? {
        guard let all = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)
        else { return nil }
        return all
            .filter { exts.contains($0.pathExtension.lowercased()) }
            // Built the same way as the saved list's URLs, so they always match.
            // isDirectory: false skips a disk check per file.
            .map { dir.appendingPathComponent($0.lastPathComponent, isDirectory: false) }
    }

    /// Small file with every song's tags, so launch doesn't re-read all the files.
    private struct SavedTrack: Codable { let name, title, artist: String; let added: Date }
    @ObservationIgnored private let libraryFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("library.json", isDirectory: false)

    private func saveLibrary() {
        let items = tracks.map { SavedTrack(name: $0.url.lastPathComponent, title: $0.title, artist: $0.artist, added: $0.added) }
        let f = libraryFile
        // Chain the writes: an older snapshot finishing last used to win the atomic-write race.
        let previous = librarySaveTask
        librarySaveTask = Task.detached(priority: .utility) {
            _ = await previous?.value
            _ = try? JSONEncoder().encode(items).write(to: f, options: .atomic)
        }
    }

    /// Lists the folder off the main thread and only reads tags for files it hasn't seen before.
    /// `refreshing` re-reads the tags of those file names (a song replaced by a re-tagged version).
    func reload(refreshing names: Set<String> = []) async {
        metadataRefresh.formUnion(names)
        // One at a time; a request that arrives meanwhile runs right after, and its caller waits for that run too.
        guard !reloading else {
            reloadAgain = true
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in reloadWaiters.append(c) }
            return
        }
        reloading = true
        repeat {
            reloadAgain = false
            await reloadOnce()
        } while reloadAgain
        reloading = false
        libraryLoading = false
        let waiters = reloadWaiters
        reloadWaiters.removeAll()
        for w in waiters { w.resume() }
    }

    private func reloadOnce() async {
        let d = dir
        guard let urls = await Task.detached(priority: .utility, operation: { Self.audioFiles(in: d) }).value else { return }
        let refresh = metadataRefresh
        metadataRefresh.removeAll()
        let before = Set(tracks.map(\.url))
        // Files removed outside the app (Files, a computer): drop everything keyed by their name too. A new file
        // with the same name must not inherit the old song's stats, favorite or lyrics.
        let removed = before.subtracting(urls)
        if !removed.isEmpty {
            Artwork.forget(Array(removed))
            let names = Set(removed.map(\.lastPathComponent))
            for name in names {
                LyricsStore.forget(name)
                LyricsIndex.shared.forget(name)
                stats.forgetSong(name)
            }
            let favoriteCount = favorites.count
            favorites.subtract(names)
            if favorites.count != favoriteCount { saveFavorites() }
            saveStats()
            if let t = pendingDelete, names.contains(t.url.lastPathComponent) { pendingDelete = nil }
            if let t = infoTrack, names.contains(t.url.lastPathComponent) { infoTrack = nil }
        }
        let fresh = urls.filter { !before.contains($0) || refresh.contains($0.lastPathComponent) }
        // Nothing new or gone (almost every time the app opens): don't rebuild and sort the whole library again.
        guard !removed.isEmpty || !fresh.isEmpty else { return }
        var loaded: [Track] = []
        if !fresh.isEmpty {
            // At most 8 files at once, so importing hundreds of songs doesn't spike memory.
            loaded = await withTaskGroup(of: Track.self) { group in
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
        // Built after the await: a song deleted while tags were loading stays deleted.
        // Refreshed tracks aren't reused: their tags were just read again (a corrected title must not stay stale).
        let known = Dictionary(tracks.filter { !refresh.contains($0.url.lastPathComponent) }.map { ($0.url, $0) },
                               uniquingKeysWith: { a, _ in a })
        var list = urls.compactMap { known[$0] }
        let fm = FileManager.default
        list += loaded.filter {
            (known[$0.url] == nil || refresh.contains($0.url.lastPathComponent)) && fm.fileExists(atPath: $0.url.path)
        }
        list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        guard list != tracks else { return }
        updateTracks(list)
        syncAfterLibraryChange()
        saveLibrary()
    }

    /// Puts a freshly read library in place and points the current song, queue and play order at the new values
    /// (a re-tagged song used to keep its old title everywhere until relaunch).
    private func updateTracks(_ list: [Track]) {
        let byURL = Dictionary(list.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        let fixed = { (t: Track) -> Track in byURL[t.url] ?? t }
        tracks = list
        context = context?.map(fixed)
        shuffled = shuffled.map(fixed)
        upNext = upNext.map(fixed)
        if let a = anchor { anchor = fixed(a) }
        if let c = current {
            current = fixed(c)
            updateNowPlaying()
        }
        if let t = pendingDelete { pendingDelete = byURL[t.url] }
        if let t = infoTrack { infoTrack = byURL[t.url] }
    }

    /// Reloads the playing song's cover after its file was replaced. `Artwork.forget` clears the caches, but the
    /// player (and lock screen) holds its own image, so without this it kept the old cover until the next song.
    private func refreshCurrentArtwork() {
        guard let t = current else { return }
        artworkVersion &+= 1
        show(Artwork.anySmall(t.url))
        lockArt = Artwork.nowPlaying(art ?? Artwork.placeholder)
        updateNowPlaying()
        Task {
            let img = await Artwork.forPlayer(t.url)
            guard current?.url == t.url else { return }
            show(img)
            lockArt = Artwork.nowPlaying(img ?? Artwork.placeholder)
            updateNowPlaying()
        }
    }

    /// The cover and the colors made from it (cached with the image, so usually no drawing here).
    private func show(_ img: UIImage?) {
        let s = img.map { Artwork.shades(of: $0) }
        art = img
        palette = s?.palette ?? Artwork.defaultPalette
        background = s?.background ?? Artwork.defaultBackground
    }

    nonisolated static func load(_ url: URL) async -> Track {
        let t = await tags(url)
        let added = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
        return Track(url: url, title: t.title, artist: t.artist, added: added)
    }

    /// Copies on a background thread so big imports don't freeze the app. Skips songs already in the library.
    /// Files that can't be added are named in `importNotice` instead of vanishing without a word.
    func importFiles(_ urls: [URL]) async {
        // AirDrop can deliver several files as separate "Open with" events: run them one after another so two copies
        // can't both decide the same destination name is free (or produce "Name 2" in the wrong order).
        let previous = importTail
        let work = Task { [weak self] in
            _ = await previous?.value
            guard let self else { return }
            await self.performImport(urls)
        }
        importTail = work
        await work.value
    }

    private func performImport(_ urls: [URL]) async {
        let d = dir
        importProgress = ImportProgress(total: urls.count)
        defer { importProgress = nil }
        let report: @Sendable (Int) async -> Void = { [weak self] n in await self?.importReached(n) }
        let (skipped, replaced) = await Task.detached(priority: .userInitiated) { await Self.copyIn(urls, to: d, report: report) }.value
        if !replaced.isEmpty {
            // A new version of a song: its cover, tags and lyrics are read again (it keeps its place, plays and favorite).
            Artwork.forget(replaced.map { dir.appendingPathComponent($0, isDirectory: false) })
            // The old file's saved lyrics must not survive the replacement (a synced copy would win over the new file's),
            // and it's indexed again. A version picked by hand in Choose Lyrics stays.
            for name in replaced where LyricsStore.saved(name)?.pinned != true {
                LyricsStore.forget(name)
                LyricsIndex.shared.forget(name)
            }
            await reload(refreshing: Set(replaced))
            if let c = current, replaced.contains(c.url.lastPathComponent) {
                lyricsFor = nil
                loadLyrics(c, duration: duration)
                refreshCurrentArtwork()
            }
        } else {
            await reload()
        }
        guard !skipped.isEmpty else { return }
        let names = skipped.map(\.name)
        var parts = [names.count == 1 ? "“\(names[0])” couldn't be added."
                     : "\(names.count) files couldn't be added (\(names.prefix(3).joined(separator: ", "))\(names.count > 3 ? "…" : ""))."]
        for s in skipped where !parts.contains(s.reason.rawValue) { parts.append(s.reason.rawValue) }
        importNotice = parts.joined(separator: " ")
    }

    private func importReached(_ n: Int) { importProgress?.done = n }

    /// Total size of everything Pulse keeps on disk (songs, covers, lyrics, small state files), for Settings.
    func storageUsed() async -> Int64 { await storageBreakdown().total }

    /// Where that space goes, for the Storage sheet.
    func storageBreakdown() async -> StorageBreakdown {
        let music = dir
        let art = Artwork.folder
        let lyrics = LyricsStore.folder
        let lyricsIndex = LyricsIndex.file
        let queue = queueFile
        let library = libraryFile
        return await Task.detached(priority: .utility) {
            var b = StorageBreakdown()
            let files = Self.audioFiles(in: music) ?? []
            b.songCount = files.count
            b.songs = files.reduce(Int64(0)) { $0 + Self.bytes(of: $1) }
            b.artwork = Self.bytes(in: art)
            b.lyrics = Self.bytes(in: lyrics) + Self.bytes(of: lyricsIndex)
            b.data = Self.bytes(of: queue) + Self.bytes(of: library) + Self.bytes(of: ListenStats.file) + Self.bytes(of: ListenStats.backup)
            return b
        }.value
    }

    /// Allocated size, like iPhone Storage shows it (falls back to the logical size).
    nonisolated private static func bytes(of url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
        return Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
    }

    nonisolated private static func bytes(in folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return 0 }
        var total: Int64 = 0
        while let file = files.nextObject() as? URL { total += bytes(of: file) }
        return total
    }

    /// Title and artist as the library would show them, used to tell a re-tagged song from a different song with the same name.
    private struct Tags {
        var title = ""
        var artist = ""
    }

    nonisolated private static func tags(_ u: URL) async -> Tags {
        var t = Tags(title: u.deletingPathExtension().lastPathComponent)
        if let items = try? await AVURLAsset(url: u).load(.commonMetadata) {
            for i in items {
                guard let v = try? await i.load(.stringValue), !v.isEmpty else { continue }
                if i.commonKey == .commonKeyTitle { t.title = v }
                if i.commonKey == .commonKeyArtist { t.artist = v }
            }
        }
        return t
    }

    nonisolated private static func normalized(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    /// 0...1 edit similarity, so a corrected typo ("Rapsody" → "Rhapsody") still counts as the same title.
    nonisolated private static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return x.isEmpty && y.isEmpty ? 1 : 0 }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// True when the file at `dest` is the same recording as `src` with a new tag, not a different song that happens to
    /// share its file name and length. Different tags win no update: it becomes "Name 2" instead of destroying the old file.
    nonisolated private static func sameRecording(_ a: Tags, _ b: Tags) -> Bool {
        let at = normalized(a.title), bt = normalized(b.title)
        let aa = normalized(a.artist), ba = normalized(b.artist)
        let artistsKnown = !aa.isEmpty && !ba.isEmpty
        if at == bt { return !artistsKnown || aa == ba }
        // A corrected title: same (known) artist and an almost identical, long-enough title (so "Song 1" vs "Song 2"
        // isn't mistaken for a typo).
        guard artistsKnown, aa == ba, max(at.count, bt.count) >= 8 else { return false }
        return similarity(at, bt) >= 0.8
    }

    /// Duration when the playback engine can open the file and it has a real duration; nil otherwise.
    nonisolated private static func audioDuration(_ url: URL) -> TimeInterval? {
        guard let player = try? AVAudioPlayer(contentsOf: url),
              player.duration.isFinite, player.duration > 0 else { return nil }
        return player.duration
    }

    /// Copies through a file coordinator, so a file in iCloud Drive is downloaded and read with the daemon's cooperation.
    nonisolated private static func coordinatedCopy(from src: URL, to dest: URL) throws {
        var coordError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: src, options: [], error: &coordError) { read in
            do { try FileManager.default.copyItem(at: read, to: dest) } catch { copyError = error }
        }
        if let e = coordError ?? copyError { throw e }
    }

    /// Returns the files that couldn't be added, and the names of the songs replaced by a new version.
    nonisolated private static func copyIn(_ urls: [URL], to dir: URL, report: @Sendable (Int) async -> Void) async
        -> (skipped: [SkippedFile], replaced: [String]) {
        let fm = FileManager.default
        // AirDrop / share sheet copies land in an "Inbox" folder inside the app (Documents/Inbox or tmp/…-Inbox):
        // move those (no second copy left behind). Anything else (Files, iCloud Drive) is copied, the original stays.
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        var inboxes = Set<URL>()
        var skipped: [SkippedFile] = []
        var replaced: [String] = []
        func size(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1 }
        // Library files by size, so an exact copy under another file name is caught too (only same-size files are compared).
        var bySize: [Int: [URL]] = [:]
        for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? [] {
            bySize[size(f), default: []].append(f)
        }
        for (i, u) in urls.enumerated() {
            await report(i)
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            let src = u.resolvingSymlinksInPath()
            let parent = src.deletingLastPathComponent()
            let fromInbox = parent.lastPathComponent.hasSuffix("Inbox") && src.path.hasPrefix(home)
            if fromInbox { inboxes.insert(parent) }
            // Only formats the library can show, so nothing gets copied in and then "vanishes".
            guard exts.contains(u.pathExtension.lowercased()) else {
                skipped.append(SkippedFile(u.lastPathComponent, .format))
                if fromInbox { try? fm.removeItem(at: u) }
                continue
            }
            // Already a file of the library itself.
            if src.deletingLastPathComponent().path == dir.resolvingSymlinksInPath().path { continue }
            // AirDrop that launched the app: launch and "Open with" both bring it here, and the first one already took it.
            if fromInbox, !fm.fileExists(atPath: src.path) { continue }
            // Bring the file in first (a coordinated copy downloads an iCloud file that isn't on the phone yet), then run
            // every check on that local copy. Checking the original first failed on iCloud files still in the cloud.
            // Hidden ".incoming-" name: a kill mid-copy never leaves a half song in the library (cleaned at launch).
            let tmp = dir.appendingPathComponent(".incoming-\(UUID().uuidString).\(u.pathExtension)", isDirectory: false)
            do {
                if fromInbox { try fm.moveItem(at: u, to: tmp) } else { try coordinatedCopy(from: u, to: tmp) }
            } catch {
                try? fm.removeItem(at: tmp)
                skipped.append(SkippedFile(u.lastPathComponent, error: error))
                continue
            }
            guard let tmpDuration = audioDuration(tmp) else {
                try? fm.removeItem(at: tmp)
                skipped.append(SkippedFile(u.lastPathComponent, .format))
                continue
            }
            // Already in the library under another name: same size and the very same bytes.
            if (bySize[size(tmp)] ?? []).contains(where: { fm.contentsEqual(atPath: $0.path, andPath: tmp.path) }) {
                try? fm.removeItem(at: tmp)
                continue
            }
            let base = u.deletingPathExtension().lastPathComponent, ext = u.pathExtension
            var dest = dir.appendingPathComponent(u.lastPathComponent, isDirectory: false)
            var n = 1, dup = false, update = false
            while fm.fileExists(atPath: dest.path) {
                // Same name and same size = already in the library. Same name and length but another size = a new
                // version of that song (lyrics or a cover added to its tags). Same name, different song = "Name 2.mp3".
                // Tags decide the last two cases: an identical file name and length alone must never destroy a song.
                if size(dest) == size(tmp) {
                    // Same name and size: only an exact copy is already in the library. A different file of the same
                    // size is a different song, so it gets "Name 2" instead of being dropped.
                    if fm.contentsEqual(atPath: dest.path, andPath: tmp.path) { dup = true; break }
                } else if let a = audioDuration(dest), abs(a - tmpDuration) < 1 {
                    // Same name, same length, another size: a re-tagged version. Tags confirm it's the same recording;
                    // otherwise it gets "Name 2" instead of destroying the old file.
                    let old = await tags(dest), new = await tags(tmp)
                    if sameRecording(old, new) { update = true; break }
                }
                n += 1
                dest = dir.appendingPathComponent("\(base) \(n).\(ext)", isDirectory: false)
            }
            do {
                if dup {
                    try? fm.removeItem(at: tmp)
                } else if update {
                    // Swapped in under the old file's name, so its plays, favorite and place in the queue stay.
                    // Replacing doesn't keep the old creation date, and without it a purged Caches folder would make
                    // this song jump to the top of Recently Added.
                    let added = (try? dest.resourceValues(forKeys: [.creationDateKey]).creationDate)
                    _ = try fm.replaceItemAt(dest, withItemAt: tmp)
                    keepReadableWhenLocked([dest])
                    if let added { try? fm.setAttributes([.creationDate: added], ofItemAtPath: dest.path) }
                    replaced.append(dest.lastPathComponent)
                } else {
                    try fm.moveItem(at: tmp, to: dest)
                    bySize[size(dest), default: []].append(dest)
                    keepReadableWhenLocked([dest])
                    // A copy keeps the original file's creation date: stamp it as added now, for Recently Added.
                    try? fm.setAttributes([.creationDate: Date.now], ofItemAtPath: dest.path)
                }
            } catch {
                try? fm.removeItem(at: tmp)
                skipped.append(SkippedFile(u.lastPathComponent, error: error))
            }
        }
        // Don't leave empty "Inbox" folders behind.
        for i in inboxes where (try? fm.contentsOfDirectory(atPath: i.path))?.isEmpty == true { try? fm.removeItem(at: i) }
        return (skipped, replaced)
    }

    func delete(_ t: Track) {
        // The file first: if iOS won't remove it, the song keeps its stats, favorite and lyrics (it used to lose them and
        // then come back at the next reload). A file that's already gone counts as deleted.
        do {
            try FileManager.default.removeItem(at: t.url)
        } catch {
            if FileManager.default.fileExists(atPath: t.url.path) {
                deleteNotice = "“\(t.title)” is still in your library. Try again in a moment."
                return
            }
        }
        let wasCurrent = current?.url == t.url, wasPlaying = isPlaying
        // Its last stretch counts in the totals now, before its own numbers go below: counted later (when the next song
        // starts) it brought them back, so the deleted song stayed in the stats and a new file with its name inherited them.
        if wasCurrent { logListening(); playingSince = nil }
        Artwork.forget([t.url])
        // The list position moves to the song before it while the order still has it, so playing on goes to the song
        // after the deleted one (the whole library's order is the library itself: removing it first lost the spot).
        if anchor?.url == t.url {
            let o = order
            if let i = o.firstIndex(where: { $0.url == t.url }) { anchor = i > 0 ? o[i - 1] : nil }
        }
        tracks.removeAll { $0.url == t.url }
        if favorites.remove(t.url.lastPathComponent) != nil { saveFavorites() }
        // Its own plays and times go too, so a later song with the same file name starts from zero.
        stats.forgetSong(t.url.lastPathComponent)
        saveStats()
        LyricsStore.forget(t.url.lastPathComponent)
        LyricsIndex.shared.forget(t.url.lastPathComponent)
        pruneLists()
        // Like skipping: the queue or the list carries on (paused if it was paused) instead of everything stopping.
        if wasCurrent {
            if !advance(autoplay: wasPlaying) { stop() }
        } else {
            replan()
        }
        saveLibrary()
    }

    /// Keeps the queue and shuffle order in step with the library, and stops if the playing file is gone.
    private func syncAfterLibraryChange() {
        pruneLists()
        if let c = current, !tracks.contains(c) { stop() }
        // A song lined up for gapless/crossfade may just have been deleted.
        replan()
    }

    private func pruneLists() {
        let all = Set(tracks)
        // A deleted list position hands over to the closest earlier song that's still there,
        // so playback carries on after it instead of starting over from the top of the list.
        if let a = anchor, !all.contains(a) {
            let o = order
            anchor = o.firstIndex(of: a).flatMap { i in o[..<i].last(where: { all.contains($0) }) }
        }
        upNext.removeAll { !all.contains($0) }
        if let c = context {
            var left = c.filter { all.contains($0) }
            if contextFollowsLibrary {
                let have = Set(left)
                left += tracks.filter { !have.contains($0) }
            }
            context = left.isEmpty ? nil : left
        }
        if shuffle {
            let base = context ?? tracks
            let baseSet = Set(base)
            let kept = shuffled.filter { baseSet.contains($0) }
            let keptSet = Set(kept)
            shuffled = kept + base.filter { !keptSet.contains($0) }.shuffled()
            ensureShuffleAhead()
        }
    }

    /// Shuffle never runs out: on the last song of a round (repeat off) a fresh round is lined up right after it.
    /// Keeps the song that just played right before the anchor (when 3+ songs) so Previous still returns to it.
    private func ensureShuffleAhead() {
        guard shuffle, repeatMode == .off, let a = anchor, shuffled.count > 1, shuffled.last == a else { return }
        let base = context ?? tracks
        if shuffled.count > 2 {
            let prev = shuffled[shuffled.count - 2]
            if prev != a, base.contains(prev) {
                let rest = base.filter { $0 != a && $0 != prev }.shuffled()
                shuffled = [prev, a] + rest
                return
            }
        }
        reshuffle(first: a)
    }

    func isFavorite(_ t: Track) -> Bool { favorites.contains(t.url.lastPathComponent) }

    func toggleFavorite(_ t: Track) {
        let k = t.url.lastPathComponent
        if favorites.remove(k) == nil { favorites.insert(k) }
        saveFavorites()
    }

    private func saveFavorites() { UserDefaults.standard.set(Array(favorites), forKey: "favorites") }

    // MARK: Queue

    func playNext(_ t: Track) { upNext.insert(t, at: 0); replan() }
    func addToQueue(_ t: Track) { upNext.append(t); replan() }
    func moveQueue(_ from: IndexSet, _ to: Int) { upNext.move(fromOffsets: from, toOffset: to); replan() }
    func clearQueue() { upNext.removeAll(); replan() }

    /// Rows act by index and song: if the queue moved on since the row was drawn (a song ended), the song is found again.
    /// With the same song queued twice, the copy closest to the row that was tapped wins (not the first one in the list).
    private func queueIndex(of t: Track, near i: Int) -> Int? {
        if upNext.indices.contains(i), upNext[i] == t { return i }
        let matches = upNext.indices.filter { upNext[$0] == t }
        guard !matches.isEmpty else { return nil }
        return matches.min { abs($0 - i) < abs($1 - i) }
    }

    func removeFromQueue(_ t: Track, at i: Int) {
        guard let j = queueIndex(of: t, near: i) else { return }
        upNext.remove(at: j)
        replan()
    }

    /// Drag in the queue's Up Next list: changes the real play order (shuffled or not).
    /// Matches `upcoming`: the songs after the current one, wrapping round when repeating all.
    func moveUpcoming(_ from: IndexSet, _ to: Int) {
        var o = order
        guard !o.isEmpty else { return }
        if let a = anchor, let i = o.firstIndex(of: a) {
            var rest = Array(o[(i + 1)...])
            if repeatMode == .all {
                rest += o[..<i]
            }
            // The queue can show a wrapped row that isn't part of this list (a one-song loop): don't drag beyond it.
            guard let last = from.max(), last < rest.count, to <= rest.count else { return }
            rest.move(fromOffsets: from, toOffset: to)
            o = repeatMode == .all ? [a] + rest : Array(o[...i]) + rest
        } else {
            o.move(fromOffsets: from, toOffset: to)
        }
        if shuffle {
            shuffled = o
        } else {
            // Dragging the whole library keeps it the whole library: songs added later still join the end.
            if context == nil { contextFollowsLibrary = true }
            context = o
        }
        replan()
    }

    /// Plays a queued song now. The ones above it stay queued and play after it (they used to be dropped).
    func playFromQueue(_ t: Track, at i: Int) {
        guard let j = queueIndex(of: t, near: i) else { return }
        upNext.remove(at: j)
        // Won't open: carry on with whatever comes next.
        if !start(t) { next() }
    }

    /// Jump to a song further down the list without reshuffling. If it won't open, the list stays where it was.
    /// Shuffled, the picked song is moved to right after the one playing, so Back returns to the song you were on
    /// (it used to go to whatever sat above the picked song in the shuffle order). The songs you skipped over stay up next.
    func jump(to t: Track) {
        // Repeat One's only row is the playing song, which may come from Playing Next: start it over, the list keeps its place.
        if repeatMode == .one, t == current { start(t); return }
        let was = anchor, wasShuffled = shuffled
        if shuffle, let a = was, a != t, let j = shuffled.firstIndex(of: t) {
            shuffled.remove(at: j)
            shuffled.insert(t, at: (shuffled.firstIndex(of: a) ?? -1) + 1)
        }
        anchor = t
        if !start(t) { anchor = was; shuffled = wasShuffled }
    }

    // MARK: Playback

    /// Plays a song the user picked from a list. The list (favorites only, search results, sort) is what plays after it.
    /// With shuffle on (or Always Shuffle), a new shuffle order starts from it.
    func play(_ t: Track, in list: [Track]? = nil) {
        setContext(list)
        anchor = t
        if UserDefaults.standard.bool(forKey: "alwaysShuffle"), !shuffle { setShuffle(true) }
        if shuffle { reshuffle(first: t) }
        // A file that won't open plays the next song instead.
        if !start(t) { step(1) }
    }

    /// The Play / Shuffle buttons at the top of the song list.
    func playAll(_ list: [Track], shuffled on: Bool) {
        guard !list.isEmpty else { return }
        setContext(list)
        setShuffle(on)
        let first = on ? list.randomElement()! : list[0]
        anchor = first
        if on { reshuffle(first: first) }
        if !start(first) { step(1) }
    }

    private func setContext(_ list: [Track]?) {
        context = (list == nil || list == tracks || list?.isEmpty == true) ? nil : list
        // The whole library in another sort order is still the whole library: songs added later join its end.
        contextFollowsLibrary = context != nil && list?.count == tracks.count
    }

    private func setShuffle(_ on: Bool) {
        shuffle = on
        UserDefaults.standard.set(on, forKey: "shuffle")
    }

    /// False if the file won't open (corrupt, half-copied), so callers can skip to the next one.
    /// `ready` is a gapless player that's already running the song.
    @discardableResult
    private func start(_ t: Track, autoplay: Bool = true, at position: TimeInterval = 0, ready: AVAudioPlayer? = nil) -> Bool {
        if ready == nil { discardPreload() }
        guard let a = ready ?? (try? AVAudioPlayer(contentsOf: t.url)) else {
            isPlaying = audio?.isPlaying ?? false
            updateNowPlaying()
            // The current song plays on: line its next one up again, or it would end with a gap and no crossfade.
            planGapless()
            return false
        }
        if ready == nil {
            fadeAway(fadingOut)
            fadingOut = nil
        }
        logListening()
        // A relaunch continues the same listen: keep the seconds already counted towards its play (no double count).
        if let r = resumedListening, r.name == t.url.lastPathComponent {
            listenedThisSong = r.seconds
        } else {
            listenedThisSong = 0
        }
        resumedListening = nil
        if audio !== a, audio !== fadingOut { fadeAway(audio) }
        a.delegate = self
        // No prepareToPlay(): it turns on the audio session, which would stop other apps' music
        // just from opening Pulse. play() prepares by itself.
        if ready == nil {
            if position > 0, position < a.duration { a.currentTime = position }
            if autoplay {
                try? AVAudioSession.sharedInstance().setActive(true)
                a.volume = 0
                a.play()
                a.setVolume(1, fadeDuration: 0.03)
            }
        }
        if current?.url != t.url {
            spectrumBands = nil
            spectrumFailed = nil
        }
        audio = a
        current = t
        lyricsFloor = ready == nil ? position : 0
        isPlaying = a.isPlaying
        playingSince = a.isPlaying ? .now : nil
        if a.isPlaying { startPositionSaving() } else { positionTask?.cancel() }
        // Also when the same song starts over (repeat one, tapping it again): the lyrics follow from its start again
        // instead of staying stuck on the last line.
        seekCount &+= 1
        // Remember it now: if iOS kills the app in the background later, launch picks up on this song.
        UserDefaults.standard.set(t.url.lastPathComponent, forKey: "lastSong")
        UserDefaults.standard.set(position, forKey: "lastTime")
        ensureShuffleAhead()
        saveQueue()
        loadLyrics(t, duration: a.duration)
        // Art already in memory (the next song's is fetched ahead) shows on the same frame as the new title, also on
        // the lock screen. Otherwise the placeholder shows while it loads: never the previous song's cover.
        let hit = Artwork.cached(t.url, px: 1000)
        if let hit {
            show(hit)
            lockArt = Artwork.nowPlaying(hit ?? Artwork.placeholder)
        } else {
            // Not in memory (iOS empties it while the app is in the background): a small copy saved for the song list
            // stands in for the moment the big one takes to load, instead of a one-frame flash of the no-cover placeholder.
            // Without one, the colors stay on the last song's until the cover is read (no flash to gray and back).
            if let small = Artwork.anySmall(t.url) { show(small) } else { art = nil }
            lockArt = nil
        }
        updateNowPlaying()
        if hit == nil {
            Task {
                let img = await Artwork.forPlayer(t.url)
                guard current?.url == t.url else { return }
                show(img)
                lockArt = Artwork.nowPlaying(img ?? Artwork.placeholder)
                updateNowPlaying()
            }
        }
        planGapless()
        if let n = gaplessNext(), n != t { Task { _ = await Artwork.load(n.url, px: 1000) } }
        return true
    }

    // MARK: Gapless

    /// What finished() will play next, or nil if playback stops there.
    private func gaplessNext() -> Track? {
        guard audio != nil else { return nil }
        // An explicit Play Next / Add to Queue wins over Repeat One: it plays once, then whatever is current repeats.
        if let q = upNext.first { return q }
        if repeatMode == .one { return current }
        let o = order
        guard !o.isEmpty else { return nil }
        guard let an = anchor, let i = o.firstIndex(of: an) else { return o.first }
        if i == o.count - 1 { return repeatMode == .all ? o[0] : nil }
        return o[i + 1]
    }

    /// Settings → Crossfade, in seconds (0 = off, then gapless).
    private var crossfade: TimeInterval { min(max(UserDefaults.standard.double(forKey: "crossfade"), 0), 12) }

    /// Runs on every song start, resume and seek: opens the next song a few seconds before the end
    /// (file open + buffering is the "short time" between songs). Without crossfade it's scheduled ~1 s before
    /// the end to start on the exact sample the current one stops. With crossfade the two overlap and blend.
    private func planGapless() {
        gaplessTask?.cancel()
        discardPreload()
        guard let a = audio, a.isPlaying else { return }
        gaplessTask = Task { [weak self] in
            // Crossfade is read when it's needed (and Settings re-plans on a change), so a new length counts for this song too.
            guard let self, await self.wait(untilLeft: max(6, self.crossfade + 5), a) else { return }
            guard let t = self.gaplessNext() else { return }
            let u = t.url
            // Open and buffer off the main thread so large FLAC/WAV files never hitch scrolling or animations.
            let p = await Task.detached(priority: .userInitiated) { () -> AVAudioPlayer? in
                guard let player = try? AVAudioPlayer(contentsOf: u) else { return nil }
                player.prepareToPlay()
                return player
            }.value
            guard !Task.isCancelled, self.audio === a, a.isPlaying, self.gaplessNext() == t, let p else { return }
            p.delegate = self
            self.preload = (t, p, false)
            // Short songs never get more than half of themselves faded.
            let cf = min(self.crossfade, a.duration / 2, p.duration / 2)
            if cf >= 0.5 {
                guard await self.wait(untilLeft: cf, a), self.preload?.player === p, self.gaplessNext() == t else { return }
                self.preload = nil
                // Woken a little late: fade over what's really left, so the old song still reaches silence instead of cutting off.
                self.blend(from: a, to: p, track: t, over: max(0.3, min(cf, a.duration - a.currentTime)))
            } else {
                guard await self.wait(untilLeft: 1, a), self.preload?.player === p, self.gaplessNext() == t else { return }
                // If it couldn't be scheduled, drop it: the song end then starts the next one normally instead of
                // taking over a player that never started (silence).
                if p.play(atTime: a.deviceCurrentTime + max(0, a.duration - a.currentTime)) {
                    self.preload?.armed = true
                } else {
                    self.discardPreload()
                }
            }
        }
    }

    /// New song fades in while the old one fades out; the player shows the new song straight away.
    private func blend(from old: AVAudioPlayer, to p: AVAudioPlayer, track t: Track, over cf: TimeInterval) {
        // Always fade up to full player volume: reading `old.volume` mid-fade caused permanent volume decay.
        p.volume = 0
        // Won't start: this song plays to its end, which then starts the next one normally.
        guard p.play() else { return }
        endFade()
        p.setVolume(1, fadeDuration: cf)
        old.setVolume(0, fadeDuration: cf)
        fadingOut = old
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(cf + 0.3))
            guard let self, self.fadingOut === old else { return }
            self.endFade()
        }
        adopt(t, p)
    }

    /// Ends a song that's being skipped with a very short fade: a stop in the middle of the sound crackles.
    private func fadeAway(_ p: AVAudioPlayer?) {
        guard let p else { return }
        p.delegate = nil
        guard p.isPlaying else { return p.stop() }
        p.setVolume(0, fadeDuration: 0.08)
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            p.stop()
        }
    }

    private func endFade() {
        fadingOut?.stop()
        fadingOut = nil
    }

    /// Takes over a next song that's already playing, moving the queue/list along like next() would.
    private func adopt(_ t: Track, _ p: AVAudioPlayer) {
        // A queued song is consumed whatever the repeat mode is; only a list step moves the anchor.
        if let q = upNext.first, q.url == t.url {
            upNext.removeFirst()
        } else if repeatMode != .one {
            anchor = t
        }
        start(t, ready: p)
    }

    private func wait(untilLeft s: TimeInterval, _ a: AVAudioPlayer) async -> Bool {
        while !Task.isCancelled {
            guard audio === a, a.isPlaying else { return false }
            let left = a.duration - a.currentTime - s
            if left <= 0 { return true }
            // One long sleep can wake up seconds late (iOS bunches timers together, more with the screen off), which missed
            // the crossfade/gapless moment and left a short gap between songs. Sleeping half the time left each round
            // (about 9 wake-ups per song) lands on time: the early naps may run late (iOS then joins them with other work,
            // which saves battery), only the last ones are exact. Pause, seek, skip and calls cancel it.
            try? await Task.sleep(for: .seconds(left > 1 ? left / 2 : left),
                                  tolerance: left > 4 ? .seconds(left / 8) : .milliseconds(10))
        }
        return false
    }

    private func discardPreload() {
        preload?.player.stop()
        preload = nil
    }

    /// Queue, order or repeat changed: line up the right next song. Always, also when nothing was
    /// lined up (last song, then Play Next): otherwise that song started with a gap instead of gapless/crossfade.
    /// Also saves the queue and play order, so a shuffle toggle, Play Next or a drag survives iOS closing the app.
    private func replan() {
        planGapless()
        saveQueue()
    }

    /// Settings changed (crossfade length): plan the end of this song again with the new value.
    func refreshPlan() { planGapless() }

    nonisolated static func embeddedLyrics(_ url: URL) async -> String? {
        guard let items = try? await AVURLAsset(url: url).load(.metadata) else { return nil }
        for i in items where i.identifier == .iTunesMetadataLyrics || i.identifier == .id3MetadataUnsynchronizedLyric {
            if let v = try? await i.load(.stringValue) {
                let s = v.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { return s }
            }
        }
        return nil
    }

    /// Timed lyrics saved earlier, else the file's own lyrics, then LRCLIB (once per song, saved for offline after):
    /// timed lyrics found there replace the file's plain ones.
    private func loadLyrics(_ t: Track, duration: TimeInterval) {
        let key = t.url.lastPathComponent
        let again = lyricsFor == key
        guard !again || lyricsRetry else { return }
        lyricsFor = key
        lyricsRetry = false
        lyricsTask?.cancel()
        // The saved copy is a few KB: read right away, so saved timed lyrics show on the same frame as the new song
        // (waiting for it flashed the loading spinner at every song change).
        let saved = LyricsStore.saved(key)
        // A version picked by hand in Choose Lyrics always wins over embedded tags and LRCLIB.
        if saved?.pinned == true {
            lyrics = saved?.synced.flatMap { Lyrics(synced: $0, key: key) }
                ?? saved?.plain.flatMap { Lyrics(plain: $0, key: key, online: true) }
            lyricsLoading = false
            return
        }
        if !again { lyrics = saved?.synced.flatMap { Lyrics(synced: $0, key: key) } }
        lyricsLoading = true
        let stale = saved?.stale(artist: t.artist) == true
        lyricsTask = Task { [weak self] in
            let embedded = await Player.embeddedLyrics(t.url)
            guard let self, !Task.isCancelled, self.lyricsFor == key else { return }
            // Timed lyrics inside the file itself (LRC text in its lyrics tag) win: someone put them there on purpose.
            if let e = embedded, let l = Lyrics(synced: e, key: key, online: false) {
                self.lyrics = l
                self.lyricsLoading = false
                return
            }
            // Saved before word timing was read: keep showing them, but ask LRCLIB once more for a karaoke version.
            // Also saved word-timed versions (from 3.1–3.5.2): asked again once, so they're replaced by the normal
            // line-timed lyrics (a word-timed copy is kept only if LRCLIB has nothing else).
            let upgrade = saved.map { ($0.v == nil && $0.synced != nil) || (($0.v ?? 0) < 2 && $0.synced?.contains("<") == true) } ?? false
            if self.lyrics?.synced == true, !upgrade, !stale { self.lyricsLoading = false; return }
            let own = embedded.flatMap { Lyrics(plain: $0, key: key, online: false) }
            if self.lyrics == nil { self.lyrics = own }
            var s = saved
            // Not asked yet, or LRCLIB had no timed lyrics yet (it keeps growing, and plain-only can later gain them): ask.
            let ask = saved?.pinned != true && (stale || upgrade || (s.map { $0.synced == nil && !$0.instrumental && $0.checked.timeIntervalSinceNow < -7 * 86400 } ?? true))
            if ask {
                let fresh = await LyricsStore.fetch(title: t.title, artist: t.artist, duration: duration)
                if let fresh {
                    // An upgrade that found nothing timed keeps the old timed lyrics (just marked as asked).
                    if upgrade, !stale, fresh.synced == nil, var old = saved {
                        old.v = LyricsStore.Saved.version
                        s = old
                    } else {
                        s = fresh
                        // The old copy may be another song's: nothing of it stays on screen.
                        if stale, fresh.synced == nil, self.lyricsFor == key { self.lyrics = own }
                    }
                } else if !Task.isCancelled, self.lyricsFor == key {
                    self.lyricsRetry = true
                }
                if fresh != nil, let s, LyricsStore.saved(key)?.pinned != true {
                    await LyricsStore.save(s, key)
                    // Already indexed songs get the new lyrics (no new songs are added here: that's Settings' job).
                    LyricsIndex.shared.update(key, s.synced ?? s.plain)
                }
            }
            guard !Task.isCancelled, self.lyricsFor == key else { return }
            if let sy = s?.synced, let l = Lyrics(synced: sy, key: key) {
                self.lyrics = l
            } else if self.lyrics == nil, let p = s?.plain {
                self.lyrics = Lyrics(plain: p, key: key, online: true)
            }
            self.lyricsLoading = false
        }
    }

    /// A lyrics version picked by hand (Choose Lyrics): saved as pinned, so LRCLIB's own pick never replaces it.
    func useLyrics(_ o: LyricsStore.Option, for t: Track) {
        let key = t.url.lastPathComponent
        let s = LyricsStore.Saved(synced: o.synced, plain: o.plain, instrumental: o.instrumental, pinned: true)
        Task { await LyricsStore.save(s, key) }
        LyricsIndex.shared.update(key, s.synced ?? s.plain)
        guard lyricsFor == key else { return }
        lyricsTask?.cancel()
        lyricsRetry = false
        lyricsLoading = false
        lyrics = o.synced.flatMap { Lyrics(synced: $0, key: key) } ?? o.plain.flatMap { Lyrics(plain: $0, key: key, online: true) }
    }

    /// Choose Lyrics → Automatic: forgets the pick, so the file's own lyrics or LRCLIB's best match show again.
    func useAutomaticLyrics(for t: Track) {
        let key = t.url.lastPathComponent
        LyricsStore.forget(key)
        Task { LyricsIndex.shared.update(key, await Player.embeddedLyrics(t.url)) }
        guard lyricsFor == key else { return }
        lyricsFor = nil
        loadLyrics(t, duration: duration)
    }

    func resume(_ on: Bool) {
        guard let a = audio else {
            // Nothing loaded (first launch, or the last song was deleted): the queue and the list come first.
            if on, !advance(), let f = shuffle ? tracks.randomElement() : tracks.first { play(f) }
            return
        }
        if on {
            try? AVAudioSession.sharedInstance().setActive(true)
            // A pause in the middle of a crossfade leaves the volume part-way: back to full.
            a.volume = 1
            a.play()
            outputLatency = AVAudioSession.sharedInstance().outputLatency
            startPositionSaving()
            planGapless()
        } else {
            a.pause()
            positionTask?.cancel()
            gaplessTask?.cancel()
            discardPreload()
            endFade()
            // A real pause (lock screen, headphones unplugged during a call) cancels auto-resume after the call.
            resumeAfterInterruption = false
            saveState(flush: false)
        }
        isPlaying = a.isPlaying
        logListening()
        updateNowPlaying()
    }

    /// A play counts after 30 seconds, like streaming services, or near the end of a shorter song so a complete
    /// 20-second track can count too.
    private func playThreshold(_ duration: TimeInterval) -> TimeInterval {
        guard duration.isFinite, duration > 0 else { return 30 }
        // With crossfade a song hands over before its end: a short one played right up to there counts too.
        return min(30, max(1, (duration - min(crossfade, duration / 2)) * 0.9))
    }

    /// Adds the time played since the last check to the stats, then starts a new stretch if still playing.
    /// Runs on every play/pause/song change, so it costs nothing while music plays.
    func logListening() {
        let now = Date.now
        if let since = playingSince, let t = current {
            let d = min(now.timeIntervalSince(since), 6 * 3600)
            if d >= 1 {
                let song = t.url.lastPathComponent
                stats.addListening(d, from: since, to: since.addingTimeInterval(d), song: song,
                                   artist: t.artist.isEmpty ? "Unknown Artist" : t.artist)
                let threshold = playThreshold(audio?.duration ?? 30)
                if listenedThisSong < threshold, listenedThisSong + d >= threshold {
                    stats.countPlay(song, at: now)
                }
                listenedThisSong += d
                // Always what the stats already count, so a play is never counted twice or missed after a relaunch.
                UserDefaults.standard.set(listenedThisSong, forKey: "listenedSeconds")
                saveStats()
            }
        }
        playingSince = (audio?.isPlaying ?? false) ? now : nil
    }

    /// Encodes and writes the stats off the main thread (a big library makes this JSON large), on the same serial queue
    /// as queue.json, so saves land in order and saveState's flush also waits for the last one.
    private func saveStats() { statsWriter.submit(stats) }

    /// Listening Stats → Backup → Import: adds the file's numbers to these, or swaps these for them.
    func importStats(_ s: ListenStats, merge: Bool) {
        logListening()
        if merge {
            stats.merge(s)
        } else {
            ListenStats.allowSaving()
            stats = s
            // The playing song starts its play threshold again instead of adding a play onto the imported numbers.
            listenedThisSong = 0
            resumedListening = nil
            UserDefaults.standard.removeObject(forKey: "listenedSeconds")
            UserDefaults.standard.removeObject(forKey: "listenedSong")
        }
        saveStats()
    }

    func resetStats() {
        ListenStats.forgetSaved()
        stats = ListenStats()
        saveStats()
        listenedThisSong = 0
        resumedListening = nil
        UserDefaults.standard.removeObject(forKey: "listenedSeconds")
        UserDefaults.standard.removeObject(forKey: "listenedSong")
        playingSince = (audio?.isPlaying ?? false) ? .now : nil
    }

    /// 0...1 levels for the playing badge's 7 bars, left to right from bass to treble, like Apple Music.
    /// A small window of the song right at the play position is read and split into frequency bands,
    /// so a kick drum lifts the left bar and hi-hats the right one. Falls back to loudness if the file can't be read.
    func meter() -> [Float] {
        guard let a = audio, a.isPlaying, let t = current else { return Array(repeating: 0, count: Spectrum.bands) }
        // What you hear, not what was just decoded: on Bluetooth the bars ran ~0.2 s ahead of the beat (lyrics already wait).
        if spectrumFailed != t.url {
            if !spectrumBusy {
                spectrumBusy = true
                // One tick (1/12 s) ahead, since the result shows on the next tick.
                let s = spectrum, u = t.url, at = max(0, a.currentTime - outputLatency + 1.0 / 12)
                spectrumQueue.async { [weak self] in
                    let r = s.levels(url: u, at: at)
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.spectrumBusy = false
                        if let r { self.spectrumBands = r } else { self.spectrumFailed = u }
                    }
                }
            }
            if spectrumFailed != t.url { return spectrumBands ?? Array(repeating: 0, count: Spectrum.bands) }
        }
        // Metering costs a little on every audio buffer: only switch it on when it's needed.
        if !a.isMeteringEnabled { a.isMeteringEnabled = true }
        a.updateMeters()
        var db: Float = 0
        for c in 0..<a.numberOfChannels { db += a.averagePower(forChannel: c) }
        db = max(-50, db / Float(max(1, a.numberOfChannels))) // silence is -160: don't let it wreck the range
        meterHigh = max(db, meterHigh - 0.15)
        meterLow = min(db, meterLow + 0.3)
        if meterHigh - meterLow < 6 { meterLow = meterHigh - 6 }
        let v = max(0, min(1, (db - meterLow) / (meterHigh - meterLow)))
        meterHistory.insert(v, at: 0)
        meterHistory.removeLast()
        return [meterHistory[4], meterHistory[2], meterHistory[0], meterHistory[1], meterHistory[3], meterHistory[5], meterHistory[6]]
            .map { 0.15 + 0.75 * $0 }
    }

    /// The loudness fallback above costs a little on every bit of audio: off whenever the bars aren't showing,
    /// and release the open FFT file/buffer so we don't keep a file descriptor pinned in the background.
    func stopMeter() {
        if audio?.isMeteringEnabled == true { audio?.isMeteringEnabled = false }
        let s = spectrum
        spectrumQueue.async { s.reset() }
    }

    func toggle() { resume(!(audio?.isPlaying ?? false)) }

    /// "Block AirPods Press": true for a press on Bluetooth headphones, never for the Lock Screen or Control Center.
    /// Both send the same commands, but iOS notes the sender in the event: Bluetooth's "AVRCP" service or the headphones'
    /// address.
    nonisolated private static func isBlockedPress(_ event: MPRemoteCommandEvent) -> Bool {
        guard UserDefaults.standard.bool(forKey: "blockHeadphonePlay") else { return false }
        let key = "mediaRemoteOptions"
        let options = event.responds(to: NSSelectorFromString(key)) ? event.value(forKey: key) : nil
        return "\(event) \(String(describing: options))"
            .range(of: "avrcp|([0-9a-f]{2}[:-]){5}[0-9a-f]{2}", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Play / pause from outside the app. nil = toggle.
    func remoteResume(_ on: Bool?) {
        let play = on ?? !(audio?.isPlaying ?? false)
        if play, staysClosed { return }
        resume(play)
    }

    /// Next / previous from outside the app.
    func remoteSkip(forward: Bool) {
        guard !staysClosed else { return }
        if forward { next() } else { prev() }
    }

    /// Next button, lock screen, mini player swipe. Past the last song with repeat off it stops there, like the song ending
    /// (it used to wrap round to the first song).
    func next() { if !advance() { endOfList() } }

    /// The queue first (skipping files that won't open), then the list. False if nothing could start.
    @discardableResult
    private func advance(autoplay: Bool = true) -> Bool {
        while !upNext.isEmpty { if start(upNext.removeFirst(), autoplay: autoplay) { return true } }
        return step(1, autoplay: autoplay)
    }

    /// Paused at the start of the song, as if it had played to the end.
    private func endOfList() {
        guard let a = audio else { return }
        resume(false)
        a.currentTime = 0
        // Starting over from 0:00 is a fresh listen if the user presses Play again.
        listenedThisSong = 0
        // resume(false) saved the old spot: a relaunch must find it at the start too, as shown.
        UserDefaults.standard.set(0.0, forKey: "lastTime")
        UserDefaults.standard.set(0.0, forKey: "listenedSeconds")
        seekCount &+= 1
        updateNowPlaying()
        releaseSession()
    }

    /// `restart: false` always goes to the previous song (mini player swipe), like Apple Music.
    func prev(restart: Bool = true) {
        // Starting over is a new listen, and a new start: jumping back inside the playing song crackles.
        if restart, time > 3, let t = current, start(t, autoplay: isPlaying) { return }
        // Coming back from a queued song returns to the song the list was on.
        if let a = anchor, current != a, start(a) { return }
        // First song with repeat off: back to its start, instead of jumping to the end of the list.
        if !step(-1) { seek(0) }
    }

    /// Bumped on every seek so the paused progress bar redraws (its timer is stopped while paused).
    private(set) var seekCount = 0

    @ObservationIgnored private var seekID = 0

    func seek(_ t: TimeInterval) {
        guard let a = audio else { return }
        let target = min(max(0, t), max(0, a.duration - 0.5))
        // AVAudioPlayer can drop a jump made while it plays and snap back to where it was a moment later.
        // Pausing around the jump makes it stick; a check shortly after redoes it once if it still didn't.
        let wasPlaying = a.isPlaying
        if wasPlaying { a.pause() }
        a.currentTime = target
        if wasPlaying { a.play() }
        lyricsFloor = target
        seekCount &+= 1
        seekID &+= 1
        planGapless()
        updateNowPlaying()
        guard wasPlaying else { return }
        let id = seekID, asked = Date.now
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, self.seekID == id, self.audio === a, a.isPlaying else { return }
            let expected = target + Date.now.timeIntervalSince(asked)
            guard abs(a.currentTime - expected) > 2, expected < a.duration - 1 else { return }
            a.currentTime = expected
            self.seekCount &+= 1
            self.updateNowPlaying()
        }
    }

    func toggleShuffle() {
        setShuffle(!shuffle)
        if shuffle { reshuffle(first: anchor ?? current) }
        replan()
    }

    func cycleRepeat() {
        repeatMode = switch repeatMode { case .off: .all; case .all: .one; case .one: .off }
        UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeat")
        ensureShuffleAhead()
        replan()
    }

    func stop() {
        positionTask?.cancel()
        gaplessTask?.cancel()
        discardPreload()
        endFade()
        logListening()
        playingSince = nil
        audio?.stop()
        audio = nil
        current = nil
        isPlaying = false
        show(nil)
        lyricsTask?.cancel()
        lyricsFor = nil
        lyrics = nil
        lyricsLoading = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        saveState(flush: false)
        releaseSession()
    }

    /// Playback is over (end of the list, stopped): hand the audio back so a podcast or another app
    /// that Pulse interrupted can carry on. A normal pause keeps it, like Apple Music.
    private func releaseSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func reshuffle(first: Track?) {
        var s = (context ?? tracks).shuffled()
        if let f = first, let i = s.firstIndex(of: f) { s.swapAt(0, i) }
        shuffled = s
    }

    /// False at the start or end of the list with repeat off (nothing to move to), or if nothing would open.
    @discardableResult
    private func step(_ d: Int, autoplay: Bool = true) -> Bool {
        let o = order
        guard !o.isEmpty else { return false }
        let was = anchor
        var i = anchor.flatMap { o.firstIndex(of: $0) } ?? (d > 0 ? -1 : 0)
        // A broken file doesn't stop the whole playlist: try up to 10 songs in a row.
        for _ in 0..<min(o.count, 10) {
            i += d
            if !o.indices.contains(i) {
                guard repeatMode == .all else { anchor = was; return false }
                i = (i % o.count + o.count) % o.count
            }
            anchor = o[i]
            if start(o[i], autoplay: autoplay) { return true }
        }
        anchor = was
        return false
    }

    private func finished() {
        // A pause (or a call) in the moment the song ends must not start the next one: a real pause clears isPlaying,
        // a natural end doesn't (the delegate runs on the main actor, a moment after the end).
        guard isPlaying, let t = current else { return }
        logListening()
        // The next song is already playing from the exact end: just take it over.
        let pre = preload
        preload = nil
        if let pre, pre.armed, pre.track == gaplessNext() {
            adopt(pre.track, pre.player)
            return
        }
        pre?.player.stop()
        if repeatMode == .one, upNext.isEmpty { start(t); return }
        // End of the list with repeat off (or nothing left that opens).
        if !advance() {
            positionTask?.cancel()
            isPlaying = false
            // Finished cleanly: pressing Play again from 0:00 should count as a new play.
            listenedThisSong = 0
            // The song ended: the last 20-second save was near its end, so a relaunch resumed there.
            UserDefaults.standard.set(0.0, forKey: "lastTime")
            UserDefaults.standard.set(0.0, forKey: "listenedSeconds")
            seekCount &+= 1
            updateNowPlaying()
            releaseSession()
        }
    }

    // Only react if it's still the current player: retaining `ref` avoids pointer-reuse ABA on a rapid skip.
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        nonisolated(unsafe) let ref = player
        Task { @MainActor in
            guard self.audio === ref else { return }
            self.finished()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        nonisolated(unsafe) let ref = player
        Task { @MainActor in
            guard self.audio === ref else { return }
            self.next()
        }
    }

    // MARK: Remember the last song between launches

    /// `flush` waits for the queue file to be written: going to the background or a call, where iOS may close the app.
    /// A normal pause or stop doesn't need to hold up the main thread for it.
    func saveState(flush: Bool = true) {
        stopMeter()
        logListening()
        guard restored else { return }
        let d = UserDefaults.standard
        d.set(current?.url.lastPathComponent, forKey: "lastSong")
        d.set(time, forKey: "lastTime")
        d.set(listenedThisSong, forKey: "listenedSeconds")
        d.set(current?.url.lastPathComponent, forKey: "listenedSong")
        saveQueue(flush: flush)
    }

    /// Keeps the saved position and listening stats close while playing, so a background kill doesn't lose hours of a long track.
    /// One small value every 30 s, with slack so iOS can do it while the phone is awake anyway. The stats are saved on every
    /// pause and song change, so in between only long tracks need it.
    private func startPositionSaving() {
        positionTask?.cancel()
        UserDefaults.standard.set(current?.url.lastPathComponent, forKey: "listenedSong")
        UserDefaults.standard.set(listenedThisSong, forKey: "listenedSeconds")
        positionTask = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30), tolerance: .seconds(15))
                guard !Task.isCancelled, let self, self.isPlaying else { return }
                ticks += 1
                if ticks % 10 == 0 { self.logListening() }
                UserDefaults.standard.set(self.time, forKey: "lastTime")
            }
        }
    }

    @ObservationIgnored private let queueFile = Player.queueURL
    /// The lists as last written to queue.json.
    @ObservationIgnored private var savedQueue: QueueSnapshot?

    private func saveQueue(flush: Bool = false) {
        // A snapshot (copy-on-write, no copying here) is encoded on the background queue: with shuffle on, or a
        // whole-library custom sort, it can be every file name in the library. `flush` is used when the app is going
        // to the background, where a detached write might not get a chance to finish.
        guard restored else { return }
        // Every song moves the place in the list, but the lists themselves rarely change: then only that name is saved
        // instead of writing every song name of the shuffle order again.
        UserDefaults.standard.set(anchor?.url.lastPathComponent ?? "", forKey: "queueAnchor")
        let q = QueueSnapshot(upNext: upNext, context: context, followsLibrary: contextFollowsLibrary, shuffled: shuffle ? shuffled : [])
        if q == savedQueue {
            // Still waits for stats that are being written.
            if flush { Self.saver.sync {} }
            return
        }
        savedQueue = q
        queueWriter.submit(q, flush: flush)
    }

    /// True if a saved shuffle order came back (then it isn't reshuffled).
    private func restoreQueue() -> Bool {
        guard let data = try? Data(contentsOf: queueFile),
              let q = try? JSONDecoder().decode(SavedQueue.self, from: data) else { return false }
        let byName = Dictionary(tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
        let named = { (names: [String]) -> [Track] in names.compactMap { byName[$0] } }
        upNext = named(q.upNext)
        if let c = q.context.map(named), !c.isEmpty { context = c } else { context = nil }
        contextFollowsLibrary = q.followsLibrary && context != nil
        anchor = (UserDefaults.standard.string(forKey: "queueAnchor") ?? q.anchor).flatMap { byName[$0] }
        let hadShuffle = shuffle && !q.shuffled.isEmpty
        if hadShuffle { shuffled = named(q.shuffled) }
        // Songs added or removed since then are folded in.
        pruneLists()
        return hadShuffle
    }

    private func restore() {
        guard current == nil else {
            // A song picked before the saved queue was back wins: from here on the queue is saved again.
            if !restored { restored = true; saveQueue() }
            return
        }
        // The queue, play order and shuffle round are worth restoring even without a song left playing
        // (deleting the last song clears lastSong), so the saved Up Next isn't silently dropped.
        let hadShuffle = restoreQueue()
        restored = true
        guard let name = UserDefaults.standard.string(forKey: "lastSong"),
              let t = tracks.first(where: { $0.url.lastPathComponent == name }) else { return }
        if anchor == nil { anchor = t }
        // With shuffle on (and no saved order), the restored song goes first so the rest of the library still plays after it.
        if shuffle, !hadShuffle { reshuffle(first: t) }
        guard start(t, autoplay: false, at: UserDefaults.standard.double(forKey: "lastTime")), let a = audio else { return }
        // Nothing else playing: get the audio hardware and this song ready now, so the first tap on play is instant.
        // With other music playing, leave it alone (turning the session on would stop it).
        guard !AVAudioSession.sharedInstance().isOtherAudioPlaying else { return }
        let id = ObjectIdentifier(a)
        Task.detached(priority: .userInitiated) { [weak self] in
            try? AVAudioSession.sharedInstance().setActive(true)
            await self?.prepareRestored(id)
        }
    }

    private func prepareRestored(_ id: ObjectIdentifier) {
        guard let a = audio, ObjectIdentifier(a) == id, !a.isPlaying else { return }
        a.prepareToPlay()
    }

    // MARK: Lock screen / Control Center

    // MARK: Now Playing (iOS 27 framework, classic fallback)

    private func useModernNowPlaying() {
        #if canImport(NowPlaying)
        // Its commands don't say who sent them, which "Block AirPods Press" needs.
        if #available(iOS 27.0, *), !UserDefaults.standard.bool(forKey: "blockHeadphonePlay") {
            nowPlayingBridge = NowPlayingBridge(player: self)
            return
        }
        #endif
        setupRemote()
    }

    /// Called when Pulse returns to the foreground while already playing (e.g. resumed from AirPods in the background).
    func ensureNowPlayingClaimed() {
        if isPlaying { claimNowPlaying() }
    }

    /// Asks iOS to show Pulse on the Lock Screen (only works while Pulse is in front, so it's asked again on every play).
    private func claimNowPlaying() {
        #if canImport(NowPlaying)
        if #available(iOS 27.0, *), let b = nowPlayingBridge as? NowPlayingBridge {
            Task {
                // Refused with Pulse in front: the classic controls take over for good, so the Lock Screen never goes empty.
                if await !b.claim() { self.fallBackToClassicNowPlaying() }
            }
        }
        #endif
    }

    private func fallBackToClassicNowPlaying() {
        guard nowPlayingBridge != nil else { return }
        nowPlayingBridge = nil
        setupRemote()
        updateNowPlaying()
    }

    /// The Lock Screen's star (iOS 27): favorites the playing song.
    func setFavoriteFromSystem(_ on: Bool) {
        guard let t = current, isFavorite(t) != on else { return }
        toggleFavorite(t)
        Haptic.success()
    }

    /// "Hide When Closed" (its key is still the switch's old name, so it stays on).
    private static var hidesWhenClosed: Bool { UserDefaults.standard.bool(forKey: "hideWhenPaused") }

    /// Closed, and only woken by iOS: no song is shown and nothing outside the app starts one until Pulse is opened.
    var staysClosed: Bool { !opened && Self.hidesWhenClosed }

    /// A pause keeps the song, cover and time here, with the rate at 0: without them the Lock Screen player goes blank.
    private func updateNowPlaying() {
        // The iOS 27 framework updates the Lock Screen by itself.
        guard nowPlayingBridge == nil, !staysClosed, let t = current, let a = audio else { return }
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
        guard nowPlayingBridge == nil else { return }
        let c = MPRemoteCommandCenter.shared()
        // A media-services reset can leave the old handlers behind: start clean, then add today's.
        c.playCommand.removeTarget(nil)
        c.pauseCommand.removeTarget(nil)
        c.togglePlayPauseCommand.removeTarget(nil)
        c.nextTrackCommand.removeTarget(nil)
        c.previousTrackCommand.removeTarget(nil)
        c.changePlaybackPositionCommand.removeTarget(nil)
        let playPause: [(MPRemoteCommand, Bool?)] = [(c.playCommand, true), (c.pauseCommand, false), (c.togglePlayPauseCommand, nil)]
        for (command, on) in playPause {
            command.addTarget { [weak self] e in
                if Player.isBlockedPress(e) {
                    // Failed, not success: iOS would flip its play / pause button although nothing changed.
                    Task { @MainActor in self?.updateNowPlaying() }
                    return .commandFailed
                }
                Task { @MainActor in self?.remoteResume(on) }
                return .success
            }
        }
        c.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.remoteSkip(forward: true) }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.remoteSkip(forward: false) }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let pos = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(pos) }
            return .success
        }
    }

    private func observeSession() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.opened else { return }
                self.opened = true
                self.updateNowPlaying()
            }
        }
        // Swiped away while running: the last chance to clear the song.
        nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Self.hidesWhenClosed else { return }
                self.saveState()
                self.audio?.stop()
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
                self.releaseSession()
            }
        }
        // Calls, alarms, Siri: show paused, and pick back up if iOS says we should.
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let began = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            let opts = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = opts & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0
            let onSpeaker = Player.onSpeaker
            Task { @MainActor in
                guard let self else { return }
                if began {
                    // A second one (an alarm during a call) finds the music already paused: it still resumes after both.
                    if self.isPlaying {
                        self.resumeAfterInterruption = true
                        self.interruptedOnHeadphones = !onSpeaker
                    }
                    // iOS has usually paused it already; making sure means the call's time never counts as listening.
                    self.audio?.pause()
                    self.isPlaying = false
                    self.gaplessTask?.cancel()
                    self.positionTask?.cancel()
                    self.discardPreload()
                    self.endFade()
                    self.logListening()
                    // The call can outlast the app (jetsam): remember where we are before iOS takes it.
                    self.saveState()
                    self.updateNowPlaying()
                } else if shouldResume, self.resumeAfterInterruption {
                    self.resumeInterrupted()
                } else {
                    self.resumeAfterInterruption = false
                }
            }
        }
        // Headphones unplugged or Bluetooth disconnected: pause instead of blasting the speaker.
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            // Another output (Bluetooth, AirPlay, the phone's speaker) has another delay.
            let latency = AVAudioSession.sharedInstance().outputLatency
            Task { @MainActor in self?.outputLatency = latency }
            let reason = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in if self?.isPlaying == true { self?.resume(false) } }
        }
        // The system's audio service restarted (rare): every player object is dead. Set up again, reload the song paused.
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.recoverFromReset() }
        }
    }

    /// True when sound comes out of the iPhone itself.
    nonisolated private static var onSpeaker: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs
            .allSatisfy { [AVAudioSession.Port.builtInSpeaker, .builtInReceiver].contains($0.portType) }
    }

    /// Carries on after a call or alarm. If another one still holds the audio, the next "ended" tries again.
    private func resumeInterrupted() {
        guard (try? AVAudioSession.sharedInstance().setActive(true)) != nil else { return }
        // The headphones went away meanwhile: stay paused instead of playing out loud.
        if interruptedOnHeadphones, Self.onSpeaker {
            resumeAfterInterruption = false
            releaseSession()
            return
        }
        resume(true)
    }

    private func recoverFromReset() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        // Apple's guidance: after the audio service resets, the remote-command targets (or iOS 27 session) must be set up again.
        #if canImport(NowPlaying)
        if #available(iOS 27.0, *), nowPlayingBridge != nil {
            nowPlayingBridge = NowPlayingBridge(player: self)
        }
        #endif
        setupRemote()
        gaplessTask?.cancel()
        preload = nil
        fadingOut = nil
        guard let t = current else { return }
        let at = audio?.currentTime ?? 0
        audio = nil
        start(t, autoplay: false, at: at)
    }
}

/// Playing Next, the list being played (favorites, search, your dragged order) and the shuffle order, by file name,
/// so a relaunch carries on exactly where it was instead of only on the same song.
fileprivate struct SavedQueue: Codable {
    var upNext: [String]
    var context: [String]?
    var followsLibrary: Bool
    var shuffled: [String]
    /// Only in files from before 4.0.8 (now its own small setting).
    var anchor: String?
}

/// The queue as it is when saved; turned into file names and JSON on the save queue.
fileprivate struct QueueSnapshot: Equatable, Sendable {
    let upNext: [Track]
    let context: [Track]?
    let followsLibrary: Bool
    let shuffled: [Track]

    func write(to file: URL) {
        let name = { (t: Track) -> String in t.url.lastPathComponent }
        let q = SavedQueue(upNext: upNext.map(name), context: context?.map(name), followsLibrary: followsLibrary,
                           shuffled: shuffled.map(name))
        try? JSONEncoder().encode(q).write(to: file, options: .atomic)
    }
}

/// Latest-wins background writer: while a save waits its turn, newer values replace it, so a burst of changes is
/// encoded and written once. Writes run in order on the given serial queue; `flush` returns once the newest is on disk.
final class LatestWriter<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Value?
    private let queue: DispatchQueue
    private let write: @Sendable (Value) -> Void

    init(queue: DispatchQueue, write: @escaping @Sendable (Value) -> Void) {
        self.queue = queue
        self.write = write
    }

    func submit(_ value: Value, flush: Bool = false) {
        // A drain is already queued whenever something is pending: only the first value of a burst queues one.
        let idle = lock.withLock { () -> Bool in
            let was = pending == nil
            pending = value
            return was
        }
        if idle { queue.async { self.drain() } }
        if flush { queue.sync { self.drain() } }
    }

    private func drain() {
        let v = lock.withLock { () -> Value? in
            defer { pending = nil }
            return pending
        }
        if let v { write(v) }
    }
}

/// Splits a short slice of the song into 7 frequency bands (bass → treble) with an FFT, for the playing wave.
/// Like the lock screen's: every band is measured against the loudest one lately, so a band with little in it (no bass
/// in an intro) shrinks to a dot and grows when the beat comes in, instead of every bar always jumping to the top.
/// Reads its own copy of the file at the play position, so playback itself is untouched.
/// Only runs while the wave is on screen (~12 times a second, well under a millisecond each).
/// Used only on Player's spectrum queue, never on the main thread.
final class Spectrum: @unchecked Sendable {
    static let bands = 7
    private static let n = 2048
    private static let log2n = vDSP_Length(11)
    /// Band edges in Hz, about an octave each.
    private static let edges: [Double] = [40, 90, 180, 360, 720, 1500, 3500, 10000]
    private var url: URL?
    private var file: AVAudioFile?
    private var buffer: AVAudioPCMBuffer?
    /// Takes the bit of song between two slices, so the file is read straight on.
    private var skipped: AVAudioPCMBuffer?
    private static let maxSkip: AVAudioFramePosition = 8192
    private var failed = false
    private let setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))
    private var window = [Float](repeating: 0, count: 2048)
    /// The loudest band lately, falling slowly: the top of every bar.
    private var peak: Float?
    private var db = [Float](repeating: -120, count: 7)
    private var shown = [Float](repeating: 0, count: 7)
    // Made once and reused: no new memory 12 times a second.
    private var mono = [Float](repeating: 0, count: 2048)
    private var re = [Float](repeating: 0, count: 1024)
    private var im = [Float](repeating: 0, count: 1024)
    private var mags = [Float](repeating: 0, count: 1024)

    init() { vDSP_hann_window(&window, vDSP_Length(Self.n), Int32(vDSP_HANN_NORM)) }

    deinit { if let setup { vDSP_destroy_fftsetup(setup) } }

    /// Releases the open audio file and PCM buffer when the badge isn't visible.
    func reset() {
        url = nil
        file = nil
        buffer = nil
        skipped = nil
        failed = false
        peak = nil
    }

    /// Band energies in dB at that spot, without the bars' smoothing.
    func rawDB(url u: URL, at time: TimeInterval) -> [Float]? { analyze(u, time) == .ok ? db : nil }

    func levels(url u: URL, at time: TimeInterval) -> [Float]? {
        switch analyze(u, time) {
        case .failed: return nil
        case .eof: return shown
        case .ok: break
        }
        let loudest = db.max() ?? -120
        let top = max(loudest, (peak ?? loudest) - 0.1)
        peak = top
        for b in 0..<Self.bands {
            // 30 dB below the loudest band = a dot.
            let v = max(0, min(1, (db[b] - (top - 30)) / 30))
            // Rises quickly on a hit, settles a little slower: smooth like Apple's, still on the beat.
            shown[b] = v > shown[b] ? shown[b] * 0.3 + v * 0.7 : shown[b] * 0.65 + v * 0.35
        }
        return shown
    }

    private enum AnalyzeResult { case ok, eof, failed }

    /// Reads the slice at `time` and fills `db` (one value per band).
    private func analyze(_ u: URL, _ time: TimeInterval) -> AnalyzeResult {
        if u != url {
            url = u
            file = try? AVAudioFile(forReading: u)
            buffer = file.flatMap { AVAudioPCMBuffer(pcmFormat: $0.processingFormat, frameCapacity: AVAudioFrameCount(Self.n)) }
            skipped = file.flatMap { AVAudioPCMBuffer(pcmFormat: $0.processingFormat, frameCapacity: AVAudioFrameCount(Self.maxSkip)) }
            failed = file == nil || buffer == nil
            peak = nil
        }
        guard !failed, let file, let buffer, let setup, file.length > Int64(Self.n) else { return .failed }
        let rate = file.processingFormat.sampleRate
        guard rate > 0, time.isFinite else { return .failed }
        // Jumping in an MP3 or AAC file makes the decoder start over, 12 times a second. While the song just plays on, reading
        // up to the new spot is far cheaper; only a real jump (seek, new song) moves the position.
        let want = max(0, min(AVAudioFramePosition(time * rate), file.length - AVAudioFramePosition(Self.n)))
        let gap = want - file.framePosition
        if gap > 0, gap <= Self.maxSkip, let skipped {
            try? file.read(into: skipped, frameCount: AVAudioFrameCount(gap))
        } else if gap > 0 || gap < -AVAudioFramePosition(Self.n / 2) {
            file.framePosition = want
        }
        guard (try? file.read(into: buffer, frameCount: AVAudioFrameCount(Self.n))) != nil,
              let ch = buffer.floatChannelData else { return .eof }
        let readCount = Int(buffer.frameLength)
        // VBR files can overestimate `file.length` slightly: a short read near EOF isn't a fatal format error.
        guard readCount > 0 else { return .eof }

        // Mono mix (zero-padded if VBR EOF returned fewer than N frames), then Hann window.
        let chans = Int(buffer.format.channelCount), len = vDSP_Length(Self.n), half = vDSP_Length(Self.n / 2)
        let readLen = vDSP_Length(min(readCount, Self.n))
        mono.withUnsafeMutableBufferPointer { m in
            let p = m.baseAddress!
            vDSP_vclr(p, 1, len)
            for c in 0..<chans { vDSP_vadd(p, 1, ch[c], 1, p, 1, readLen) }
            vDSP_vmul(p, 1, window, 1, p, 1, len)
        }

        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                // Rebind the Float buffer properly: treating memory bound to Float as DSPComplex used to be undefined.
                mono.withUnsafeMutableBufferPointer { m in
                    m.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.n / 2) { c in
                        vDSP_ctoz(c, 2, &split, 1, half)
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                mags.withUnsafeMutableBufferPointer { mp in vDSP_zvmags(&split, 1, mp.baseAddress!, 1, half) }
            }
        }

        let binHz = rate / Double(Self.n)
        for b in 0..<Self.bands {
            // Clamped so every band keeps at least one bin: in files at 8 kHz or below the top bands lie past the
            // highest frequency, and a negative bin count crashed the app here.
            let lo = min(max(1, Int(Self.edges[b] / binHz)), Self.n / 2 - 2)
            let hi = min(Self.n / 2 - 1, max(lo + 1, Int(Self.edges[b + 1] / binHz)))
            var sum: Float = 0
            mags.withUnsafeBufferPointer { mp in vDSP_sve(mp.baseAddress! + lo, 1, &sum, vDSP_Length(hi - lo)) }
            // The band's whole energy (not per bin): octave bands then come out about even for normal music.
            db[b] = 10 * log10(sum + 1e-12)
        }
        return .ok
    }
}
