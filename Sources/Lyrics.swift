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
    /// Word-by-word timing (karaoke), when the lyrics have it; nil = light the whole line at once.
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
                // Only pauses long enough to notice get dots, and never two in a row.
                let next = parsed[(n + 1)...].first?.time ?? .infinity
                guard next - p.time >= 4, lines.last.map({ !$0.text.isEmpty }) ?? false else { continue }
            }
            lines.append(LyricLine(id: lines.count, time: p.time, text: p.text, words: p.words, wordsEnd: p.end))
        }
        // "w": a karaoke version replacing line-timed lyrics resets the view like a new song.
        self.key = key + (online ? "|s" : "|e") + (lines.contains { $0.words != nil } ? "w" : "")
        self.lines = lines
        text = nil
        self.online = online
    }

    init?(plain: String, key: String, online: Bool) {
        let t = plain.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        self.key = key + "|p"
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
    /// Word stamps ("<01:02.61>word", enhanced LRC) become the line's karaoke timing.
    private static func parse(_ lrc: String) -> [Parsed] {
        var out: [Parsed] = []
        for raw in lrc.split(whereSeparator: \.isNewline) {
            var rest = raw[...]
            var times: [TimeInterval] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                guard let t = stamp(rest[rest.index(after: rest.startIndex)..<close]) else { break }
                times.append(t)
                rest = rest[rest.index(after: close)...]
            }
            guard !times.isEmpty else { continue }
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
        return out.sorted { $0.time < $1.time }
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
            // "h:mm:ss.xx" (long podcasts and live recordings use it; these lines used to be dropped).
            guard let h = Double(p[0]), let m = Double(p[1]), h >= 0, m >= 0, m < 60 else { return nil }
            return h * 3600 + m * 60 + sec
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
        var synced: String?
        var plain: String?
        var instrumental = false
        var checked = Date.now
        /// 1 = asked since word timing (karaoke) is read from LRCLIB. Older saves (nil) are asked once more.
        var v: Int? = 1
    }

    private struct Record: Decodable {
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

    /// nil = couldn't ask (offline, cancelled): try again next time. A Saved with nothing in it = LRCLIB has none.
    static func fetch(title: String, artist: String, duration: TimeInterval) async -> Saved? {
        let clean = title
            .replacingOccurrences(of: "\\s*[\\(\\[][^\\)\\]]*[\\)\\]]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+-\\s+.*$", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        var queries: [[URLQueryItem]] = []
        if !artist.isEmpty {
            queries.append([URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)])
            if !clean.isEmpty, clean != title {
                queries.append([URLQueryItem(name: "track_name", value: clean), URLQueryItem(name: "artist_name", value: artist)])
            }
        }
        queries.append([URLQueryItem(name: "q", value: "\(clean.isEmpty ? title : clean) \(artist)".trimmingCharacters(in: .whitespaces))])
        var asked = false
        for q in queries {
            if Task.isCancelled { return nil }
            guard let found = await search(q) else { continue }
            asked = true
            if let r = best(found, duration) {
                // Word timing when there is some (turned into LRC with word stamps), else the usual line timing.
                let words = r.lyricsfile.flatMap(wordLRC)
                return Saved(synced: words ?? r.syncedLyrics.flatMap { $0.isEmpty ? nil : $0 },
                             plain: r.plainLyrics.flatMap { $0.isEmpty ? nil : $0 },
                             instrumental: r.instrumental ?? false)
            }
        }
        return asked && !Task.isCancelled ? Saved() : nil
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
        req.setValue("Aura/3.0 (iOS music player)", forHTTPHeaderField: "User-Agent")
        guard let r = try? await URLSession.shared.data(for: req),
              (r.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode([Record].self, from: r.0)
    }

    /// Same song = length within 5 s (another version is timed differently). Timed lyrics first, closest length first.
    private static func best(_ found: [Record], _ duration: TimeInterval) -> Record? {
        // A record without a length isn't an exact match (that used to let a wrong version win over the right one).
        func off(_ r: Record) -> Double {
            guard duration > 0, let d = r.duration else { return duration > 0 ? 6 : 0 }
            return abs(d - duration)
        }
        // Close lengths only; if nothing is close, still try what LRCLIB has (better than showing nothing).
        let near = found.filter { off($0) <= 5 }
        let pool = near.isEmpty ? found : near
        let usable = pool.filter {
            $0.syncedLyrics?.isEmpty == false || $0.plainLyrics?.isEmpty == false || $0.instrumental == true
        }
        // Timed lyrics are worth a little length inaccuracy; a much closer plain-only match can still win.
        // Word-synced versions win over line-synced ones of about the same length.
        func score(_ r: Record) -> Double {
            // Only a near-exact length earns the bonus: a version seconds longer (another intro) drifts out of time.
            off(r) + (r.syncedLyrics?.isEmpty == false ? 0 : 2) - (r.hasWordSync == true && off(r) <= 1.5 ? 1 : 0)
        }
        return usable.min { score($0) < score($1) }
    }
}

// MARK: - Lyrics view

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
                        guard !Task.isCancelled else { return }
                        follow(proxy)
                    }
                }
            }
            .task(id: SyncKey(seek: player.seekCount, playing: player.isPlaying, visible: phase == .active)) {
                await track(l, proxy)
            }
        }
    }

    private func row(_ line: LyricLine, _ end: TimeInterval, _ proxy: ScrollViewProxy) -> some View {
        let on = line.id == active || line.id == held
        let away = CGFloat(min(abs(line.id - active), 3))
        return Group {
            if line.text.isEmpty {
                PauseDots(start: line.time, end: end, size: size, on: on)
                    .accessibilityHidden(true)
            } else if let words = line.words {
                // Always laid out word by word (sung or not), so the line wraps the same before and while it's sung.
                KaraokeLine(words: words, end: line.wordsEnd ?? end, size: size, active: line.id == active)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(line.text)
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
        .id(line.id)
        .onTapGesture {
            resume?.cancel()
            following = true
            player.seek(line.time)
            // Like Apple Music: tapping a line while paused plays from it.
            if !player.isPlaying { player.resume(true) }
        }
        .accessibilityAddTraits(.isButton)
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

/// A karaoke line, Apple Music style: each word lights up with a soft left-to-right wipe exactly while it's sung and
/// rises a touch; words not sung yet stay dim. No glow. Only the line being sung animates (every frame, none while
/// paused); the others are plain words in the same layout.
private struct KaraokeLine: View {
    @Environment(Player.self) private var player
    let words: [LyricLine.Word]
    let end: TimeInterval
    let size: CGFloat
    let active: Bool

    var body: some View {
        if active {
            TimelineView(.animation(paused: !player.isPlaying)) { _ in
                flow(now: player.lyricsTime)
            }
            // A jump while paused doesn't tick the paused timeline: redraw once so the words match the new spot.
            .id(player.seekCount)
        } else {
            flow(now: nil)
        }
    }

    private func flow(now: TimeInterval?) -> some View {
        WordFlow(space: size * 0.26, lineSpacing: size * 0.12, gaps: words.map { $0.text.last == " " }) {
            ForEach(words.indices, id: \.self) { i in
                let text = words[i].text.trimmingCharacters(in: .whitespaces)
                if let now {
                    KaraokeWord(text: text, size: size, progress: progress(i, now))
                } else {
                    Text(text).font(.system(size: size, weight: .bold))
                }
            }
        }
    }

    /// 0 before the word starts, 1 once it's done. A word lasts until the next one starts (the last one until the
    /// line ends), capped so a word before a long pause doesn't crawl.
    private func progress(_ i: Int, _ now: TimeInterval) -> Double {
        let start = words[i].time
        let next = i + 1 < words.count ? words[i + 1].time : end
        let length = min(max(next - start, 0.12), 1.6)
        return min(max((now - start) / length, 0), 1)
    }
}

/// One word: dim, with the bright copy wiped in over it from the left as it's sung.
private struct KaraokeWord: View {
    let text: String
    let size: CGFloat
    let progress: Double

    var body: some View {
        let soft = 0.35
        let lead = progress * (1 + soft)
        let rise = progress * progress * (3 - 2 * progress)
        Text(text)
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(.white.opacity(0.35))
            .overlay {
                Text(text)
                    .font(.system(size: size, weight: .bold))
                    .foregroundStyle(.white)
                    .mask {
                        LinearGradient(stops: [.init(color: .black, location: 0),
                                               .init(color: .black, location: min(max(lead - soft, 0), 1)),
                                               .init(color: .clear, location: min(max(lead, 0), 1)),
                                               .init(color: .clear, location: 1)],
                                       startPoint: .leading, endPoint: .trailing)
                    }
            }
            .offset(y: -size * 0.05 * rise)
    }
}

/// Lays words out like a paragraph: left to right, wrapping to a new line when the next word doesn't fit.
private struct WordFlow: Layout {
    let space: CGFloat
    let lineSpacing: CGFloat
    /// Whether a space follows word i (parts of one word, like "Ba" "by", sit together).
    let gaps: [Bool]

    // Measured and placed at the same width: the full width offered. Reporting only the widest row made the line
    // get placed narrower than it was measured, so words wrapped onto an extra row that spilled over the line above.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let size = arrange(width, subviews).size
        return CGSize(width: width.isFinite ? width : size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let spots = arrange(proposal.width ?? bounds.width, subviews).spots
        for (i, p) in spots.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (spots: [CGPoint], size: CGSize) {
        var spots: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            let glued = i > 0 && !(gaps[safe: i - 1] ?? true)
            if x > 0, x + s.width > width, !glued {
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            spots.append(CGPoint(x: x, y: y))
            x += s.width
            widest = max(widest, x)
            if gaps[safe: i] ?? true { x += space }
            rowHeight = max(rowHeight, s.height)
        }
        return (spots, CGSize(width: widest, height: y + rowHeight))
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Apple Music style music-only dots: they light up one after another over the pause, each growing a little and
/// starting to glow as it fills, then all three ease out together just before the singing comes back. No bounce.
private struct PauseDots: View {
    @Environment(Player.self) private var player
    let start: TimeInterval, end: TimeInterval, size: CGFloat, on: Bool

    private static func ease(_ x: Double) -> Double { let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !(on && player.isPlaying))) { ctx in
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
