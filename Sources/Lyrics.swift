import AVFoundation
import SwiftUI

// MARK: - Lyrics model

struct LyricLine: Identifiable, Sendable {
    struct Word: Sendable {
        let time: TimeInterval
        /// With its trailing space, so the words join back into the line.
        let text: String
    }

    let id: Int
    let time: TimeInterval
    /// Empty = a pause in the singing, shown as "…".
    let text: String
    /// Word-by-word timing, when the lyrics have it (not shown: lines light up as a whole).
    var words: [Word]? = nil
    /// When the last word ends, if the lyrics say so.
    var wordsEnd: TimeInterval? = nil
}

/// Timed lines (LRCLIB) or plain text (the song file's own tags, or LRCLIB's plain lyrics).
struct Lyrics: Sendable {
    /// Song file name + kind: a new value resets the lyrics view (new song, or plain replaced by timed).
    let key: String
    let lines: [LyricLine]
    let text: String?
    let online: Bool
    var synced: Bool { text == nil }
    /// Has word-by-word timing somewhere.
    var karaoke: Bool { lines.contains { $0.words != nil } }

    /// `online` false = timed lyrics from inside the song file itself (no LRCLIB credit).
    init?(synced lrc: String, key: String, online: Bool = true) {
        let parsed = Self.parse(lrc)
        guard let first = parsed.first(where: { !$0.text.isEmpty }) else { return nil }
        var lines: [LyricLine] = []
        // A long intro gets the dots before the first line, like Apple Music.
        if first.time >= 4 { lines.append(LyricLine(id: 0, time: 0, text: "")) }
        for (n, p) in parsed.enumerated() {
            if p.text.isEmpty {
                // Only pauses long enough to notice get dots, never two in a row, and none after the last line
                // (nothing comes to fill them).
                guard let next = parsed[(n + 1)...].first(where: { !$0.text.isEmpty })?.time,
                      next - p.time >= 4, lines.last.map({ !$0.text.isEmpty }) ?? false else { continue }
            }
            lines.append(LyricLine(id: lines.count, time: p.time, text: p.text, words: p.words, wordsEnd: p.end))
        }
        // Unique per instance so picking a different version in Choose Lyrics always resets LyricsView's tracker.
        self.key = key + (online ? "|s|" : "|e|") + UUID().uuidString
        self.lines = lines
        text = nil
        self.online = online
    }

    init?(plain: String, key: String, online: Bool) {
        let t = plain.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        self.key = key + "|p|" + UUID().uuidString
        lines = []
        text = t
        self.online = online
    }

    /// The line being sung at `t` (-1 before the first one). Binary search: lines are in time order.
    func index(at t: TimeInterval) -> Int {
        var lo = 0, hi = lines.count
        while lo < hi {
            let m = (lo + hi) / 2
            if lines[m].time <= t { lo = m + 1 } else { hi = m }
        }
        return lo - 1
    }

    private typealias Parsed = (time: TimeInterval, text: String, words: [LyricLine.Word]?, end: TimeInterval?)

    /// "[01:02.34]Text" lines. Several stamps on one line repeat it; tags like [ar:…] are skipped.
    /// "[offset:500]" moves every line: in milliseconds, plus = the lyrics come earlier.
    /// Word stamps ("<01:02.61>word", enhanced LRC) become the line's karaoke timing.
    private static func parse(_ lrc: String) -> [Parsed] {
        var out: [Parsed] = []
        var offset: TimeInterval = 0
        for raw in lrc.split(whereSeparator: \.isNewline) {
            var rest = raw[...]
            var times: [TimeInterval] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                guard let t = stamp(rest[rest.index(after: rest.startIndex)..<close]) else { break }
                times.append(t)
                rest = rest[rest.index(after: close)...]
            }
            guard !times.isEmpty else {
                if let m = rest.firstMatch(of: #/^\s*\[offset:\s*([+-]?\d{1,7})\s*\]/#.ignoresCase()) {
                    offset = (Double(m.output.1) ?? 0) / 1000
                }
                continue
            }
            let (text, words, end) = rest.contains("<") ? wordTimed(String(rest), lineStart: times[0])
                                                        : (rest.trimmingCharacters(in: .whitespaces), nil, nil)
            for t in times {
                // A repeated line (several stamps) shifts its word times along with it.
                let shift = t - times[0]
                out.append((time: t, text: text,
                            words: words?.map { LyricLine.Word(time: $0.time + shift, text: $0.text) },
                            end: end.map { $0 + shift }))
            }
        }
        out.sort { $0.time < $1.time }
        guard offset != 0 else { return out }
        // Never below 0: the first line can't start before the song does.
        let moved = { (t: TimeInterval) -> TimeInterval in max(0, t - offset) }
        return out.map { p in
            (time: moved(p.time), text: p.text,
             words: p.words?.map { LyricLine.Word(time: moved($0.time), text: $0.text) }, end: p.end.map(moved))
        }
    }

    /// Splits "<00:12.00>I'm <00:12.40>on <00:12.70>my <00:13.10>way <00:13.80>" into timed words.
    /// Text before the first stamp starts with the line; a stamp with no word after it marks where the line ends.
    private static func wordTimed(_ s: String, lineStart: TimeInterval) -> (String, [LyricLine.Word]?, TimeInterval?) {
        var words: [LyricLine.Word] = []
        var end: TimeInterval?
        var t = lineStart
        var from = s.startIndex
        func take(_ chunk: Substring) {
            guard !chunk.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            words.append(LyricLine.Word(time: t, text: String(chunk)))
            end = nil
        }
        // Only real time stamps count; any other "<" stays part of the text.
        for m in s.matches(of: #/<(\d+(?::\d+){1,2}(?:[.,]\d+)?)>/#) {
            guard let st = stamp(m.output.1) else { continue }
            take(s[from..<m.range.lowerBound])
            t = st
            end = st
            from = m.range.upperBound
        }
        take(s[from...])
        // Tidy spacing: one space between words, none at the end.
        var tidy: [LyricLine.Word] = []
        for (i, w) in words.enumerated() {
            let core = w.text.trimmingCharacters(in: .whitespaces)
            let spaced = i + 1 < words.count && (w.text.last == " " || words[i + 1].text.first == " ") ? core + " " : core
            tidy.append(LyricLine.Word(time: w.time, text: spaced))
        }
        let text = tidy.map(\.text).joined().trimmingCharacters(in: .whitespaces)
        return (text, tidy.count > 1 ? tidy : nil, end)
    }

    private static func stamp(_ s: Substring) -> TimeInterval? {
        let p = s.split(separator: ":")
        guard let last = p.last else { return nil }
        let sec = Double(last.replacingOccurrences(of: ",", with: "."))
        // Negative stamps break the "lines are in time order" assumption the binary search relies on.
        guard let sec, sec >= 0 else { return nil }
        switch p.count {
        case 2:
            guard let m = Double(p[0]), m >= 0 else { return nil }
            return m * 60 + sec
        case 3:
            guard let a = Double(p[0]), let b = Double(p[1]), a >= 0, b >= 0, b < 60 else { return nil }
            // "h:mm:ss.xx" (long podcasts and live recordings). Without a decimal point it's "mm:ss:xx", as some files write it.
            if last.contains(".") || last.contains(",") { return a * 3600 + b * 60 + sec }
            return a * 60 + b + sec / pow(10, Double(last.count))
        default:
            return nil
        }
    }
}

// MARK: - LRCLIB + saved copies

/// Lyrics are asked from LRCLIB (free, no account) once per song and saved in the app,
/// so they show instantly and offline after that. Only the song's title, artist and length are sent.
enum LyricsStore {
    struct Saved: Codable, Sendable {
        /// 2 = line-timed lyrics are preferred (3.5.3). 3 = title and artist are checked too (4.0.7).
        static let version = 3
        var synced: String?
        var plain: String?
        var instrumental = false
        var checked = Date.now
        var v: Int? = Saved.version
        /// Picked by hand in Choose Lyrics: never swapped for LRCLIB's own pick again.
        var pinned: Bool? = nil

        /// Saved before 4.0.7, when a song without an artist could get another song's lyrics, and a failed request or an
        /// instrumental of another length counted as "none": asked once more.
        func stale(artist: String) -> Bool {
            pinned != true && (v ?? 0) < Self.version && (artist.isEmpty || instrumental || (synced == nil && plain == nil))
        }
    }

    private struct Record: Decodable {
        let id: Int?
        let trackName: String?
        let artistName: String?
        let albumName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
        /// LRCLIB's full lyrics file (YAML): the only place word timing lives. `syncedLyrics` is line timing only.
        let lyricsfile: String?
        let hasWordSync: Bool?
    }

    private static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        // A restore killed between its temp copy and the final replace leaves a hidden ".incoming-" file.
        for old in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: [])) ?? []
        where old.lastPathComponent.hasPrefix(".incoming-") {
            try? FileManager.default.removeItem(at: old)
        }
        return d
    }()

    /// Where saved lyrics live, for Settings → Storage.
    static var folder: URL { dir }

    private static func file(_ key: String) -> URL { dir.appendingPathComponent(key + ".json", isDirectory: false) }

    static func saved(_ key: String) -> Saved? {
        guard let d = try? Data(contentsOf: file(key)) else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: d)
    }

    static func save(_ s: Saved, _ key: String) async {
        try? JSONEncoder().encode(s).write(to: file(key), options: .atomic)
    }

    static func forget(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }

    nonisolated(unsafe) private static let parenRegex = try? NSRegularExpression(pattern: "\\s*[\\(\\[][^\\)\\]]*[\\)\\]]")
    nonisolated(unsafe) private static let dashRegex = try? NSRegularExpression(pattern: "\\s+-\\s+.*$")

    /// A track number at the start of a file name ("01 - ", "1. ", "01_").
    nonisolated(unsafe) private static let numberRegex =
        try? NSRegularExpression(pattern: "^(?:0\\d{1,2}\\s+(?![-–—])|\\d{1,3}(?:\\s*[.)]\\s+|\\s*_\\s*|\\s+[-–—]\\s+))")

    private static func removing(_ r: NSRegularExpression?, from s: String) -> String {
        r?.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "") ?? s
    }

    /// The song to look for. A file without tags is named like "01 - Artist - Title.mp3": the artist is read from that.
    struct Wanted {
        var title: String
        var artist: String
        /// Read from the file name, so title and artist may be the other way round.
        var guessed = false
        /// The title without "(feat. …)", "[HD]" and " - Remix" parts.
        let clean: String

        init(title t: String, artist a: String) {
            title = t
            artist = a
            if a.isEmpty {
                let bare = removing(numberRegex, from: t)
                title = bare.contains(" ") ? bare : bare.replacingOccurrences(of: "_", with: " ")
                if let dash = title.firstRange(of: #/\s+[-–—]\s+/#) {
                    artist = String(title[..<dash.lowerBound])
                    title = String(title[dash.upperBound...])
                    guessed = true
                }
            }
            clean = simplified(title)
        }
    }

    private static func simplified(_ title: String) -> String {
        let s = removing(dashRegex, from: removing(parenRegex, from: title)).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? title : s
    }

    /// Title + artist, the simplified title + artist, then a free-text search.
    private static func queries(_ w: Wanted) -> [[URLQueryItem]] {
        var out: [[URLQueryItem]] = []
        if !w.artist.isEmpty {
            for title in w.clean == w.title ? [w.title] : [w.title, w.clean] {
                out.append([URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: w.artist)])
            }
        }
        out.append([URLQueryItem(name: "q", value: "\(w.clean) \(w.artist)".trimmingCharacters(in: .whitespaces))])
        return out
    }

    /// The free-text search also returns other songs of about the same length: title and artist must match too.
    static func fits(title: String, artist: String, _ w: Wanted) -> Bool {
        func words(_ s: String) -> [String] { s.searchFolded.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        func sameTitle(_ a: String, _ b: String) -> Bool {
            let x = words(a), y = words(b)
            guard !x.isEmpty, !y.isEmpty else { return a == b }
            if x.joined() == y.joined() { return true }
            // One title has all of the other's words ("Halo", "Halo Live"): only trusted when the artist is known too.
            return !w.artist.isEmpty && (Set(x).isSubset(of: y) || Set(y).isSubset(of: x))
        }
        func sameArtist(_ a: String, _ b: String) -> Bool {
            let x = words(a), y = words(b)
            return x.joined() == y.joined() || !Set(x).intersection(y).subtracting(["the", "and", "feat", "ft", "x"]).isEmpty
        }
        if sameTitle(simplified(title), w.clean), w.artist.isEmpty || sameArtist(artist, w.artist) { return true }
        return w.guessed && sameTitle(simplified(title), w.artist) && sameArtist(artist, w.clean)
    }

    private static func fits(_ r: Record, _ w: Wanted) -> Bool { fits(title: r.trackName ?? "", artist: r.artistName ?? "", w) }

    /// One version of a song's lyrics on LRCLIB, for Choose Lyrics.
    struct Option: Identifiable, Sendable {
        let id: String
        let name: String
        let byLine: String
        let details: String
        /// A line from the middle: versions often differ there (another verse, another language), not at the start.
        let sample: String
        let synced: String?
        let plain: String?
        let instrumental: Bool
        let matches: Bool
    }

    /// Every version LRCLIB has for the song: matching title and artist first, then the same length, timed ones before
    /// plain ones. The same text only once. nil = couldn't ask.
    static func options(title: String, artist: String, duration: TimeInterval) async -> [Option]? {
        var seen = Set<String>()
        var out: [(Option, Double)] = []
        var asked = false
        let want = Wanted(title: title, artist: artist)
        for q in queries(want) {
            if Task.isCancelled { return nil }
            guard let found = await search(q) else { continue }
            asked = true
            for r in found {
                let synced = r.syncedLyrics.flatMap { $0.isEmpty ? nil : $0 } ?? r.lyricsfile.flatMap(wordLRC)
                let plain = r.plainLyrics.flatMap { $0.isEmpty ? nil : $0 }
                let instrumental = r.instrumental ?? false
                guard synced != nil || plain != nil || instrumental else { continue }
                let id = r.id.map(String.init) ?? "\(r.trackName ?? "")|\(r.artistName ?? "")|\(r.duration ?? 0)"
                guard seen.insert(id).inserted else { continue }
                let off = duration > 0 ? r.duration.map { abs($0 - duration) } : nil
                let matches = (off ?? 99) <= 5
                var d: [String] = []
                if let len = r.duration { d.append(Duration.seconds(len).formatted(.time(pattern: .minuteSecond))) }
                d.append(instrumental ? "Instrumental" : synced != nil ? "Timed" : "Not timed")
                if let off, !matches, let len = r.duration { d.append(len > duration ? "\(Int(off)) s longer" : "\(Int(off)) s shorter") }
                let lines = (plain ?? synced ?? "").split(whereSeparator: \.isNewline)
                    .map { raw -> String in
                        let s = String(raw)
                        let bare = s.contains(where: { $0 == "[" || $0 == "<" })
                            ? LyricsIndex.stamps?.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "") ?? s
                            : s
                        return bare.trimmingCharacters(in: .whitespaces)
                    }
                    .filter { !$0.isEmpty }
                let o = Option(id: id, name: r.trackName ?? title,
                               byLine: [r.artistName, r.albumName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                               details: d.joined(separator: " · "), sample: lines.isEmpty ? "" : lines[lines.count / 2],
                               synced: synced, plain: plain, instrumental: instrumental, matches: matches)
                out.append((o, (off ?? 6) + (synced != nil ? 0 : 2) + (fits(r, want) ? 0 : 1000)))
            }
        }
        guard asked, !Task.isCancelled else { return nil }
        var texts = Set<String>()
        return out.sorted { $0.1 < $1.1 }.map(\.0)
            .filter { texts.insert($0.synced ?? $0.plain ?? "").inserted }.prefix(20).map { $0 }
    }

    /// nil = couldn't ask (offline, cancelled): try again next time. A Saved with nothing in it = LRCLIB has none.
    static func fetch(title: String, artist: String, duration: TimeInterval) async -> Saved? {
        let want = Wanted(title: title, artist: artist)
        var failed = false
        var fallback: Saved?
        for q in queries(want) {
            if Task.isCancelled { return nil }
            guard let found = await search(q) else { failed = true; continue }
            // Without an artist only the title and length are left to go by: the length has to fit closely then.
            if let (r, exact) = best(found.filter { fits($0, want) }, duration, within: want.artist.isEmpty ? 2 : 5) {
                // Line-by-line lyrics first (Pulse lights whole lines); the word-timed version only if that's all there is.
                let synced = exact ? r.syncedLyrics.flatMap { $0.isEmpty ? nil : $0 } : nil
                let words = exact && synced == nil ? r.lyricsfile.flatMap(wordLRC) : nil
                let candidate = Saved(synced: synced ?? words,
                                      plain: r.plainLyrics.flatMap { $0.isEmpty ? nil : $0 },
                                      instrumental: r.instrumental ?? false)
                if exact { return candidate }
                // Keep a non-exact plain match as fallback, but still try cleaner queries for an exact timed match.
                if fallback == nil { fallback = candidate }
            }
        }
        if Task.isCancelled || (failed && fallback == nil) { return nil }
        var result = fallback ?? Saved()
        // The request that failed may have had the timed lyrics: ask again on the next play, not in a week.
        if failed { result.checked = .distantPast }
        return result
    }

    /// LRCLIB's Lyricsfile (YAML) → LRC with word stamps ("[00:12.00]<00:12.00>Hello <00:12.40>world<00:13.10>"),
    /// or nil when it has no word timing. A small reader for exactly this file's shape: `lines`, each with
    /// `text`/`start_ms`/`end_ms` and an optional `words` list of `text`/`start_ms`/`end_ms` (lists indented or not).
    static func wordLRC(_ yaml: String) -> String? {
        struct Word { var text = "", start: Int?, end: Int? }
        struct Line { var text = "", start: Int?, end: Int?, words: [Word] = [] }
        func scalar(_ v: Substring) -> String {
            let t = v.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("\""), let s = try? JSONDecoder().decode(String.self, from: Data(t.utf8)) { return s }
            if t.count >= 2, t.hasPrefix("'"), t.hasSuffix("'") {
                return String(t.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
            return t
        }
        var lines: [Line] = []
        var inLines = false, inWords = false
        var lineIndent = -1, wordsIndent = -1
        for raw in yaml.split(whereSeparator: \.isNewline) {
            let indent = raw.prefix { $0 == " " }.count
            var body = raw.dropFirst(indent)
            guard !body.isEmpty, body.first != "#" else { continue }
            if !inLines {
                if indent == 0, body.hasPrefix("lines:") { inLines = true }
                continue
            }
            var keyIndent = indent
            let item = body.hasPrefix("- ") || body == "-"
            if item {
                body = body.dropFirst(min(2, body.count))
                keyIndent = indent + 2
                if inWords, indent >= wordsIndent, indent != lineIndent, !lines.isEmpty {
                    lines[lines.count - 1].words.append(Word())
                } else if lineIndent < 0 || indent == lineIndent {
                    lineIndent = indent
                    lines.append(Line())
                    inWords = false
                    wordsIndent = -1
                }
            } else if indent == 0 {
                break // the next top-level key (plain:, metadata:): lines are done
            }
            guard !lines.isEmpty, !body.isEmpty else { continue }
            let key: Substring, value: Substring
            if let r = body.firstRange(of: ": ") { key = body[..<r.lowerBound]; value = body[r.upperBound...] }
            else if body.hasSuffix(":") { key = body.dropLast(); value = "" }
            else { continue }
            let n = lines.count - 1
            if inWords, keyIndent > wordsIndent, !lines[n].words.isEmpty {
                let w = lines[n].words.count - 1
                switch key {
                case "text": lines[n].words[w].text = scalar(value)
                case "start_ms": lines[n].words[w].start = Int(scalar(value))
                case "end_ms": lines[n].words[w].end = Int(scalar(value))
                default: break
                }
            } else {
                inWords = false
                switch key {
                case "words": inWords = true; wordsIndent = keyIndent
                case "text": lines[n].text = scalar(value)
                case "start_ms": lines[n].start = Int(scalar(value))
                case "end_ms": lines[n].end = Int(scalar(value))
                default: break
                }
            }
        }
        func stamp(_ ms: Int) -> String {
            let m = ms / 60000, s = Double(ms % 60000) / 1000
            return String(format: "%02d:%05.2f", m, s)
        }
        var out: [String] = []
        var timedWords = false
        for l in lines {
            guard let start = l.start ?? l.words.first?.start else { continue }
            var row = "[\(stamp(start))]"
            if l.words.contains(where: { $0.start != nil }) {
                timedWords = true
                for w in l.words {
                    if let ws = w.start { row += "<\(stamp(ws))>" }
                    row += w.text
                }
                if let e = l.words.last?.end ?? l.end { row += "<\(stamp(e))>" }
            } else {
                row += l.words.isEmpty ? l.text : l.words.map(\.text).joined()
            }
            out.append(row)
        }
        return timedWords ? out.joined(separator: "\n") : nil
    }

    private static func search(_ items: [URLQueryItem]) async -> [Record]? {
        guard var c = URLComponents(string: "https://lrclib.net/api/search") else { return nil }
        c.queryItems = items
        // "+" would be read as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("Pulse/3.0 (iOS music player)", forHTTPHeaderField: "User-Agent")
        guard let r = try? await URLSession.shared.data(for: req),
              (r.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode([Record].self, from: r.0)
    }

    /// Same version = length within `limit` seconds (another version is timed differently). Timed lyrics first, closest
    /// length first. `exact`: the length matches, so its timing can be trusted.
    private static func best(_ found: [Record], _ duration: TimeInterval, within limit: Double) -> (Record, exact: Bool)? {
        // A record without a length isn't an exact match (that used to let a wrong version win over the right one).
        func off(_ r: Record) -> Double {
            guard duration > 0, let d = r.duration else { return duration > 0 ? limit + 1 : 0 }
            return abs(d - duration)
        }
        // Close lengths only; if nothing is close, still try what LRCLIB has (better than showing nothing).
        let near = found.filter { off($0) <= limit }
        let exact = !near.isEmpty
        let pool = exact ? near : found
        // No close length: only plain text is worth taking, timing (or "instrumental") from another version isn't.
        let usable = pool.filter {
            (exact && ($0.syncedLyrics?.isEmpty == false || $0.lyricsfile?.isEmpty == false))
                || $0.plainLyrics?.isEmpty == false || (exact && $0.instrumental == true)
        }
        // Timed lyrics are worth a little length inaccuracy; a much closer plain-only match can still win.
        func score(_ r: Record) -> Double {
            let hasSynced = r.syncedLyrics?.isEmpty == false || r.lyricsfile?.isEmpty == false
            // An instrumental version only wins when no version has words.
            return off(r) + (hasSynced ? 0 : r.plainLyrics?.isEmpty == false ? 2 : 100)
        }
        return usable.min { score($0) < score($1) }.map { ($0, exact) }
    }
}

// MARK: - Lyrics view

/// The full player's ⋯ → Choose Lyrics: every version LRCLIB has, to swap wrong lyrics (another version, another
/// verse, another language) for the right ones. The pick is kept for good.
struct LyricsChooser: View {
    let track: Track
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var options: [LyricsStore.Option]?
    @State private var failed = false
    @State private var attempt = 0
    /// The version picked earlier, nil when Pulse chooses by itself.
    @State private var pick: LyricsStore.Saved?

    var body: some View {
        NavigationStack {
            Group {
                if let options {
                    List {
                        Section {
                            Button(action: useAutomatic) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Automatic").font(.body.weight(.semibold))
                                        Text("The song's own lyrics or the best match").font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    if pick == nil { checkmark }
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                        Section {
                            ForEach(options) { row($0) }
                        } footer: {
                            Text(options.isEmpty ? "LRCLIB has no lyrics for this song."
                                 : "Versions from LRCLIB, same length first. The line under each is from the middle of the song, where versions usually differ. Pulse keeps your pick.")
                        }
                    }
                } else if failed {
                    ContentUnavailableView {
                        Label("Couldn't Load Lyrics", systemImage: "wifi.slash")
                    } description: {
                        Text("Check your connection and try again.")
                    } actions: {
                        Button("Try Again") { failed = false; attempt += 1 }.buttonStyle(.glass)
                        if pick != nil { Button("Use Automatic Lyrics", action: useAutomatic) }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Choose Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .task(id: attempt) {
            pick = LyricsStore.saved(track.url.lastPathComponent).flatMap { $0.pinned == true ? $0 : nil }
            let d = (try? await AVURLAsset(url: track.url).load(.duration).seconds) ?? 0
            if let o = await LyricsStore.options(title: track.title, artist: track.artist, duration: d) {
                options = o
            } else if !Task.isCancelled {
                failed = true
            }
        }
    }

    private var checkmark: some View {
        Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
    }

    private func useAutomatic() {
        Haptic.success()
        player.useAutomaticLyrics(for: track)
        dismiss()
    }

    private func row(_ o: LyricsStore.Option) -> some View {
        Button {
            Haptic.success()
            player.useLyrics(o, for: track)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(o.name).font(.body.weight(.semibold)).lineLimit(1)
                    if !o.byLine.isEmpty {
                        Text(o.byLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text(o.details).font(.caption).foregroundStyle(o.matches ? Color.secondary : Color.orange)
                    if !o.sample.isEmpty {
                        Text("“\(o.sample)”").font(.caption).italic().foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if let pick, (pick.synced ?? pick.plain) == (o.synced ?? o.plain) { checkmark }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Apple Music style: big bold lines, the one being sung bright, the rest dim and softly blurred, scrolling along by
/// itself. Scroll to look around (the blur goes, it follows again a moment later), tap a line to jump there.
/// Wakes up once per line instead of every frame, and not at all while paused or in the background.
struct LyricsView: View {
    @Environment(Player.self) private var player
    @Environment(\.scenePhase) private var phase
    let lyrics: Lyrics?
    let loading: Bool
    @State private var active = -1
    /// A quick line that stays lit with the next one for a moment, so it doesn't just flash (-1 = none).
    @State private var held = -1
    @State private var following = true
    @State private var resume: Task<Void, Never>?
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = 30

    /// The sung line sits a little below the top, with the line before it still in view. x must stay 0.5 (centered):
    /// a leading anchor made the list scroll sideways by its side padding (text stuck to the left edge, then no follow).
    private static let anchor = UnitPoint(x: 0.5, y: 0.2)
    private static let minLit: TimeInterval = 1.2

    private struct SyncKey: Hashable {
        let seek: Int
        let playing: Bool
        let visible: Bool
    }

    var body: some View {
        Group {
            if let lyrics, let text = lyrics.text {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(text)
                            .font(.system(size: size * 0.8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .lineSpacing(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                }
                .scrollIndicators(.hidden)
                .mask(fade)
            } else if let lyrics {
                synced(lyrics)
            } else if loading {
                ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No Lyrics", systemImage: "quote.bubble",
                                       description: Text("No lyrics found for this song."))
            }
        }
        .onDisappear { resume?.cancel() }
    }

    private func synced(_ l: Lyrics) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(l.lines) { line in row(line, line.id + 1 < l.lines.count ? l.lines[line.id + 1].time : .infinity, proxy) }
                }
                .padding(.horizontal, 28)
                .padding(.top, 20)
                // Room for the last line to scroll up to its spot.
                .padding(.bottom, 360)
            }
            .scrollIndicators(.hidden)
            .mask(fade)
            .onScrollPhaseChange { old, now in
                if now == .interacting {
                    resume?.cancel()
                    withAnimation(.easeOut(duration: 0.25)) { following = false }
                } else if now == .idle, old == .interacting || old == .decelerating {
                    // Every time your own scrolling stops (not ours), follow again shortly after.
                    resume?.cancel()
                    resume = Task {
                        try? await Task.sleep(for: .seconds(2.5))
                        // Paused, you can read ahead for as long as you like.
                        guard !Task.isCancelled, player.isPlaying else { return }
                        follow(proxy)
                    }
                }
            }
            .onChange(of: player.isPlaying) { _, playing in if playing, !following { follow(proxy) } }
            .task(id: SyncKey(seek: player.seekCount, playing: player.isPlaying, visible: phase == .active)) {
                await track(l, proxy)
            }
        }
    }

    private func row(_ line: LyricLine, _ end: TimeInterval, _ proxy: ScrollViewProxy) -> some View {
        let on = line.id == active || line.id == held
        let away = CGFloat(min(abs(line.id - active), 3))
        // Like Apple Music: tap a line to play from it (also while paused). A soft highlight shows while pressed.
        return Button {
            if MenuGuard.swallowTap() { return }
            resume?.cancel()
            following = true
            Haptic.select()
            player.seek(line.time)
            if !player.isPlaying { player.resume(true) }
        } label: {
            Group {
                if line.text.isEmpty {
                    PauseDots(start: line.time, end: end, size: size, on: on)
                        .accessibilityHidden(true)
                } else {
                    Text(line.text).font(.system(size: size, weight: .bold))
                }
            }
            .foregroundStyle(.white.opacity(on ? 1 : 0.32))
            .blur(radius: following && !on ? away * 0.8 : 0)
            // The dots don't take part in the line's grow-in: that read as a bounce when a pause starts.
            .scaleEffect(on || line.text.isEmpty ? 1 : 0.97, anchor: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(LyricPress())
        .id(line.id)
        .accessibilityHint("Plays from this line")
    }

    private var fade: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                               .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }

    /// Lights the line being sung, then sleeps until the next one starts. A seek, play/pause or leaving the app
    /// restarts it (task id), so it never runs on its own clock.
    private func track(_ l: Lyrics, _ proxy: ScrollViewProxy) async {
        guard phase == .active else { return }
        var first = true
        while !Task.isCancelled {
            // A hair early, so the line lights up as it's sung rather than just after.
            let now = player.lyricsTime + 0.15
            let i = l.index(at: now)
            let keep = i > 0 && !l.lines[i - 1].text.isEmpty && now < l.lines[i - 1].time + Self.minLit ? i - 1 : -1
            if i != active || keep != held {
                if first, active < 0 {
                    // Opening the lyrics: jump straight to the spot, no long scroll from the top.
                    active = i
                    held = keep
                    if following, i >= 0 { proxy.scrollTo(i, anchor: Self.anchor) }
                } else {
                    withAnimation(.spring(duration: keep >= 0 || held >= 0 ? 0.35 : 0.6, bounce: 0.12)) {
                        if i != active, following { proxy.scrollTo(max(i, 0), anchor: Self.anchor) }
                        active = i
                        held = keep
                    }
                }
            }
            first = false
            guard player.isPlaying else { return }
            var wait = i + 1 < l.lines.count ? l.lines[i + 1].time - now : .infinity
            if keep >= 0 { wait = min(wait, l.lines[keep].time + Self.minLit - now) }
            guard wait.isFinite else { return }
            try? await Task.sleep(for: .seconds(max(0.05, wait)), tolerance: .milliseconds(15))
        }
    }

    private func follow(_ proxy: ScrollViewProxy) {
        withAnimation(.spring(duration: 0.6)) {
            following = true
            if active >= 0 { proxy.scrollTo(active, anchor: Self.anchor) }
        }
    }
}

/// Apple Music style music-only dots: they light up one after another over the pause, each growing a little and
/// starting to glow as it fills, then all three ease out together just before the singing comes back. No bounce.
private struct PauseDots: View {
    @Environment(Player.self) private var player
    let start: TimeInterval, end: TimeInterval, size: CGFloat, on: Bool

    private static func ease(_ x: Double) -> Double { let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !(on && player.isPlaying))) { ctx in
            let now = on ? player.lyricsTime : start
            // Lyrics light the next line 0.2 s early, so be gone by then.
            let stop = end - 0.2
            let out = 0.6
            let length = max(stop - start - out, 0.3)
            let fill = end.isFinite ? (now - start) / length : 0
            let leave = end.isFinite ? Self.ease((now - (stop - out)) / out) : 0
            // A slow, shallow breath while waiting, so a long intro doesn't look frozen.
            let breath = on ? 1 + 0.035 * sin(ctx.date.timeIntervalSinceReferenceDate * .pi / 1.6) : 1
            let d = size * 0.4
            HStack(spacing: size * 0.34) {
                ForEach(0..<3, id: \.self) { k in
                    let f = on ? Self.ease(fill * 3 - Double(k)) : 0
                    Circle()
                        .fill(.white)
                        .frame(width: d, height: d)
                        .scaleEffect(0.82 + 0.3 * f)
                        .opacity(0.25 + 0.75 * f)
                        .shadow(color: .white.opacity(0.75 * f), radius: 1 + 9 * f)
                }
            }
            .scaleEffect(breath * (1 - 0.35 * leave), anchor: .leading)
            // Once sung past, they stay gone instead of coming back dim.
            .opacity(on ? 1 - leave : (end.isFinite && player.lyricsTime >= stop ? 0 : 0.7))
            .frame(height: size * 1.2)
        }
        // A seek while paused doesn't tick the (paused) timeline: rebuild once so dots that were already sung disappear.
        .id(player.seekCount)
    }
}

/// Apple Music's lyric press: a soft rounded highlight behind the whole line while your finger is on it.
private struct LyricPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.white.opacity(configuration.isPressed ? 0.1 : 0))
                    .padding(.horizontal, -12)
            }
            .animation(.easeOut(duration: configuration.isPressed ? 0.08 : 0.3), value: configuration.isPressed)
    }
}

// MARK: - Search by lyrics

/// Lyrics search: every indexed song's lyric lines (timestamps removed), saved in one file so nothing has to be
/// rebuilt at launch. Indexing only runs when you start it in Settings → Lyrics Search (battery: no background work).
@MainActor @Observable
final class LyricsIndex {
    static let shared = LyricsIndex()

    /// Song file name → its lines. An empty list = indexed, but the song has no lyrics (instrumental, none found).
    private var lines: [String: [String]] = [:] { didSet { version &+= 1 } }
    /// Song file name → its lines folded (no case, no accents) and joined: one quick plain search per song per keystroke,
    /// instead of a slow locale-aware compare on every line of every song.
    @ObservationIgnored private var folded: [String: String] = [:]
    /// Bumped on every change, so the library's search can keep its last result until something changed.
    private(set) var version = 0
    private var loaded = false

    // The indexing run (Settings).
    private(set) var running = false
    private(set) var paused = false
    private(set) var finished = false
    private(set) var done = 0
    private(set) var total = 0
    private(set) var bytes: Int64 = 0
    var showSheet = false
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Int64, Never>?
    /// Changes that arrived before the index was loaded from disk, applied as soon as `load()` finishes.
    @ObservationIgnored private var pendingForgets = Set<String>()
    @ObservationIgnored private var pendingUpdates: [String: String?] = [:]

    static let file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LyricsSearch.json", isDirectory: false)

    /// Reads the saved index once (a small file, off the main thread). Concurrent callers await the full merge.
    func load() async {
        if loaded { return }
        if let t = loadTask {
            await t.value
            return
        }
        let u = Self.file
        let t = Task { @MainActor in
            // Folded for search in the same background pass, so the first keystroke doesn't do it on the main thread.
            let (saved, fold, size) = await Task.detached(priority: .utility) { () -> ([String: [String]], [String: String], Int64) in
                let d = try? Data(contentsOf: u)
                let s = (d.flatMap { try? JSONDecoder().decode([String: [String]].self, from: $0) }) ?? [:]
                return (s, s.mapValues(Self.fold), Int64(d?.count ?? 0))
            }.value
            self.loaded = true
            self.loadTask = nil
            // Songs indexed meanwhile keep their newer lines; deletes/updates that arrived before load are applied now.
            var merged = self.lines
            var dirty = false
            for (k, v) in saved {
                if self.pendingForgets.contains(k) {
                    dirty = true
                    continue
                }
                if merged[k] == nil {
                    merged[k] = v
                    self.folded[k] = fold[k]
                }
            }
            for (k, text) in self.pendingUpdates where merged[k] != nil {
                let cleaned = text.map(Self.clean) ?? []
                merged[k] = cleaned
                self.folded[k] = Self.fold(cleaned)
                dirty = true
            }
            self.pendingForgets.removeAll()
            self.pendingUpdates.removeAll()
            self.lines = merged
            self.bytes = size
            if dirty { await self.save() }
        }
        loadTask = t
        await t.value
    }

    private nonisolated static func fold(_ l: [String]) -> String { l.joined(separator: "\n").searchFolded }

    private func set(_ key: String, _ l: [String]) {
        lines[key] = l
        folded[key] = Self.fold(l)
    }

    /// Serialized off-main-thread writes so rapid updates can't land out of order; re-applies backup exclusion after atomic replace.
    private func save() async {
        let snapshot = lines, u = Self.file, previous = saveTask
        let t = Task.detached(priority: .utility) { () -> Int64 in
            _ = await previous?.value
            guard let d = try? JSONEncoder().encode(snapshot) else { return 0 }
            try? d.write(to: u, options: .atomic)
            var url = u
            var v = URLResourceValues()
            v.isExcludedFromBackup = true
            try? url.setResourceValues(v)
            return Int64(d.count)
        }
        saveTask = t
        bytes = await t.value
    }

    func indexedCount(_ tracks: [Track]) -> Int { tracks.reduce(0) { $0 + (lines[$1.url.lastPathComponent] != nil ? 1 : 0) } }
    func missing(_ tracks: [Track]) -> [Track] { tracks.filter { lines[$0.url.lastPathComponent] == nil } }

    /// The first line of that song's lyrics containing `q`, which must already be `searchFolded` (case and accents ignored).
    func line(_ key: String, folded q: String) -> String? {
        // One plain search over the pre-folded blob, then count newlines before the match to index directly into `lines`.
        guard let blob = folded[key], let range = blob.range(of: q, options: .literal),
              let arr = lines[key] else { return nil }
        let idx = blob[..<range.lowerBound].reduce(0) { $0 + ($1 == "\n" ? 1 : 0) }
        return arr.indices.contains(idx) ? arr[idx] : arr.first { $0.searchFolded.range(of: q, options: .literal) != nil }
    }

    /// A played song's lyrics were just saved: an indexed song gets them (no new songs are added here).
    func update(_ key: String, _ text: String?) {
        if !loaded {
            guard FileManager.default.fileExists(atPath: Self.file.path) else { return }
            pendingForgets.remove(key)
            pendingUpdates[key] = text
            Task { await load() }
            return
        }
        guard lines[key] != nil else { return }
        set(key, text.map(Self.clean) ?? [])
        Task { await save() }
    }

    /// A deleted or replaced song.
    func forget(_ key: String) {
        if !loaded {
            guard FileManager.default.fileExists(atPath: Self.file.path) else { return }
            pendingUpdates.removeValue(forKey: key)
            pendingForgets.insert(key)
            Task { await load() }
            return
        }
        guard lines.removeValue(forKey: key) != nil else { return }
        folded[key] = nil
        Task { await save() }
    }

    // MARK: Indexing (Settings → Lyrics Search → Index)

    /// One song at a time: saved lyrics, else lyrics inside the file, else LRCLIB (then saved for offline too).
    /// Saved to disk every 50 songs and at the end, so Stop or leaving the app loses nothing.
    func index(_ list: [Track]) {
        guard !list.isEmpty, !running else { return }
        running = true
        paused = false
        finished = false
        done = 0
        total = list.count
        showSheet = true
        work = Task {
            await load()
            for t in list {
                if Task.isCancelled { break }
                let key = t.url.lastPathComponent
                var text: String?
                var asked = false
                let artist = t.artist
                let saved = await Task.detached(priority: .utility) {
                    LyricsStore.saved(key).flatMap { $0.stale(artist: artist) ? nil : $0 }
                }.value
                if let s = saved, let found = s.synced ?? s.plain {
                    text = found
                } else if let e = await Player.embeddedLyrics(t.url) {
                    text = e
                } else if saved != nil {
                    // Already checked LRCLIB earlier with no match (or instrumental), and no embedded lyrics.
                    text = nil
                } else {
                    asked = true
                    let duration = (try? await AVURLAsset(url: t.url).load(.duration).seconds) ?? 0
                    if let s = await LyricsStore.fetch(title: t.title, artist: t.artist, duration: duration) {
                        await LyricsStore.save(s, key)
                        text = s.synced ?? s.plain
                    } else {
                        // Couldn't ask (offline): not indexed, so it's offered again next time.
                        done += 1
                        continue
                    }
                }
                set(key, text.map(Self.clean) ?? [])
                done += 1
                if done % 50 == 0 { await save() }
                // Gentle with LRCLIB (a free service): a short pause after each download.
                if asked { try? await Task.sleep(for: .milliseconds(300)) }
            }
            await save()
            running = false
            finished = !Task.isCancelled && !paused
        }
    }

    func stop() {
        paused = false
        showSheet = false
        work?.cancel()
    }

    func pause() {
        paused = true
        work?.cancel()
    }

    /// Called when returning from background if the final song finished right as pause ran.
    func completeFromPause() {
        paused = false
        finished = true
    }

    /// Compiled once and shared with `LyricsStore.options`.
    nonisolated(unsafe) static let stamps = try? NSRegularExpression(pattern: "\\[[^\\]]*\\]|<[^>]*>")

    private nonisolated static func clean(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { raw -> String? in
            let line = String(raw)
            // Most lines have no stamp to strip: skip the regex for those.
            let bare = line.contains(where: { $0 == "[" || $0 == "<" })
                ? stamps?.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "") ?? line
                : line
            let t = bare.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            return t.isEmpty ? nil : t
        }
    }
}

extension String {
    /// Lowercased, accent- and width-free, and without apostrophes (the keyboard types ’, most tags and lyrics have '): searched with a plain `.literal` match, which is many times faster than
    /// `localizedStandardContains` and matches the same way for typing in search.
    var searchFolded: String {
        String(String.UnicodeScalarView(folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter {
                switch $0 { case "'", "’", "‘", "ʼ", "`", "´": false; default: true }
            }))
    }
}

/// The lyric match under a found song: a small quote icon, then the line.
struct LyricMatchLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.caption2).imageScale(.small)
            configuration.title
        }
    }
}
