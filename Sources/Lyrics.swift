import SwiftUI

// MARK: - Lyrics model

struct LyricLine: Identifiable, Sendable {
    let id: Int
    let time: TimeInterval
    /// Empty = a pause in the singing, shown as "…".
    let text: String
}

/// Timed lines (LRCLIB) or plain text (the song file's own tags, or LRCLIB's plain lyrics).
struct Lyrics: Sendable {
    /// Song file name + kind: a new value resets the lyrics view (new song, or plain replaced by timed).
    let key: String
    let lines: [LyricLine]
    let text: String?
    let online: Bool
    var synced: Bool { text == nil }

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
            lines.append(LyricLine(id: lines.count, time: p.time, text: p.text))
        }
        self.key = key + (online ? "|s" : "|e")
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

    /// "[01:02.34]Text" lines. Several stamps on one line repeat it; tags like [ar:…] are skipped.
    /// Word stamps ("<01:02.61>word", enhanced LRC) are dropped: lines light up whole, one at a time.
    private static func parse(_ lrc: String) -> [(time: TimeInterval, text: String)] {
        var out: [(time: TimeInterval, text: String)] = []
        for raw in lrc.split(whereSeparator: \.isNewline) {
            var rest = raw[...]
            var times: [TimeInterval] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                guard let t = stamp(rest[rest.index(after: rest.startIndex)..<close]) else { break }
                times.append(t)
                rest = rest[rest.index(after: close)...]
            }
            guard !times.isEmpty else { continue }
            let text = String(rest).replacing(#/<\d+(?::\d+){1,2}(?:[.,]\d+)?>/#, with: "")
                .replacing(#/\s{2,}/#, with: " ").trimmingCharacters(in: .whitespaces)
            out += times.map { (time: $0, text: text) }
        }
        return out.sorted { $0.time < $1.time }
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
    }

    private struct Record: Decodable {
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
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
            if let (r, exact) = best(found, duration) {
                // Line timing only for a version of the same length: another version's timing runs out of sync, and saved
                // timed lyrics are never asked for again. Without a close match only the plain text is kept (asked again later).
                let synced = exact ? r.syncedLyrics.flatMap { $0.isEmpty ? nil : $0 } : nil
                return Saved(synced: synced,
                             plain: r.plainLyrics.flatMap { $0.isEmpty ? nil : $0 },
                             instrumental: r.instrumental ?? false)
            }
        }
        return asked && !Task.isCancelled ? Saved() : nil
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
    /// `exact`: the length matches, so its timing can be trusted.
    private static func best(_ found: [Record], _ duration: TimeInterval) -> (Record, exact: Bool)? {
        // A record without a length isn't an exact match (that used to let a wrong version win over the right one).
        func off(_ r: Record) -> Double {
            guard duration > 0, let d = r.duration else { return duration > 0 ? 6 : 0 }
            return abs(d - duration)
        }
        // Close lengths only; if nothing is close, still try what LRCLIB has (better than showing nothing).
        let near = found.filter { off($0) <= 5 }
        let exact = !near.isEmpty
        let pool = exact ? near : found
        // No close length: only plain text (or instrumental) is worth taking, timing from another version isn't.
        let usable = pool.filter {
            (exact && $0.syncedLyrics?.isEmpty == false) || $0.plainLyrics?.isEmpty == false || $0.instrumental == true
        }
        // Timed lyrics are worth a little length inaccuracy; a much closer plain-only match can still win.
        func score(_ r: Record) -> Double { off(r) + (r.syncedLyrics?.isEmpty == false ? 0 : 2) }
        return usable.min { score($0) < score($1) }.map { ($0, exact) }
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
