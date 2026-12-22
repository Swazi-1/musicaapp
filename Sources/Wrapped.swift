import SwiftUI

// MARK: - What a recap covers

enum WrapPeriod: Hashable, Identifiable {
    case allTime, year(Int), month(Int, Int)

    var id: String {
        switch self {
        case .allTime: "all"
        case .year(let y): "\(y)"
        case .month(let y, let m): "\(y)-\(m)"
        }
    }

    var title: String {
        switch self {
        case .allTime: return "All Time"
        case .year(let y): return String(y)
        case .month(let y, let m):
            let d = Calendar.current.date(from: DateComponents(year: y, month: m)) ?? .now
            return d.formatted(.dateTime.month(.wide).year())
        }
    }

    /// Every period there's something to show for: all time, then each year and month with data, newest first.
    static func available(_ s: ListenStats) -> [WrapPeriod] {
        let months = s.months.filter { $0.value.seconds >= 60 }.keys.compactMap { k -> (Int, Int)? in
            let p = k.split(separator: "-").compactMap { Int($0) }
            return p.count == 2 ? (p[0], p[1]) : nil
        }.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 > $1.1 }
        let years = Array(Set(months.map(\.0))).sorted(by: >)
        return [.allTime] + years.map { .year($0) } + months.map { .month($0.0, $0.1) }
    }
}

// MARK: - The numbers

struct WrapData {
    struct Song { let track: Track; let plays: Int; let seconds: Double }
    struct Artist { let name: String; let seconds: Double; let cover: URL? }

    let period: WrapPeriod
    let seconds: Double
    let plays: Int
    let songs: [Song]
    let artists: [Artist]
    let songCount: Int
    let artistCount: Int
    let daysWithMusic: Int
    let longestStreak: Int
    let bestDay: (date: Date, seconds: Double)?
    /// Hour of the day with the most listening (all time only: hours aren't kept per month).
    let peakHour: Int?

    var minutes: Int { Int(seconds / 60) }

    init(_ s: ListenStats, tracks: [Track], period: WrapPeriod) {
        self.period = period
        var byName: [String: Track] = [:]
        for t in tracks { byName[t.url.lastPathComponent] = t }

        // The period's totals: lifetime fields for all time, the summed months otherwise.
        var p = ListenStats.Period()
        let dayFilter: (Int, Int) -> Bool
        switch period {
        case .allTime:
            p = ListenStats.Period(seconds: s.seconds, plays: s.plays, songs: s.songs, songPlays: s.songPlays, artists: s.artists)
            dayFilter = { _, _ in true }
        case .year(let y):
            for (k, v) in s.months where k.hasPrefix("\(y)-") { p.merge(v) }
            dayFilter = { yy, _ in yy == y }
        case .month(let y, let m):
            p = s.months["\(y)-\(m)"] ?? p
            dayFilter = { yy, mm in yy == y && mm == m }
        }
        seconds = p.seconds
        plays = p.plays

        // Single pass over the library for each artist's most-listened song cover (instead of scanning tracks 5 times).
        var artistCover: [String: (url: URL, seconds: Double)] = [:]
        for t in tracks {
            let a = t.artist.isEmpty ? "Unknown Artist" : t.artist
            let sec = p.songs[t.url.lastPathComponent] ?? 0
            if artistCover[a].map({ sec > $0.seconds }) ?? true { artistCover[a] = (t.url, sec) }
        }

        var top: [Song] = p.songs.compactMap { k, v in
            byName[k].map { Song(track: $0, plays: p.songPlays[k] ?? 0, seconds: v) }
        }
        top.sort { $0.plays != $1.plays ? $0.plays > $1.plays : $0.seconds > $1.seconds }
        songs = Array(top.prefix(5))
        songCount = p.songs.count
        artistCount = p.artists.count
        artists = p.artists.sorted { $0.value > $1.value }.prefix(5).map { name, sec in
            Artist(name: name, seconds: sec, cover: artistCover[name]?.url)
        }

        // Days are kept for all time, but a month or year only counts days since month tracking began: older days
        // aren't in its minutes and top lists, and mixing them in gave a "biggest day" longer than the whole year.
        let cal = Calendar.current
        let earliestMonth = s.months.keys.compactMap { k -> Date? in
            let p = k.split(separator: "-").compactMap { Int($0) }
            return p.count == 2 ? cal.date(from: DateComponents(year: p[0], month: p[1])) : nil
        }.min()
        let tracked = period == .allTime ? nil : (s.monthsSince ?? earliestMonth).map { cal.startOfDay(for: $0) }
        let days: [(Date, Double)] = s.days.compactMap { k, v in
            let c = k.split(separator: "-").compactMap { Int($0) }
            guard c.count == 3, dayFilter(c[0], c[1]), let d = StatsView.date(fromKey: k) else { return nil }
            let start = cal.startOfDay(for: d)
            if let tracked, start < tracked { return nil }
            return (start, v)
        }
        daysWithMusic = days.count
        bestDay = days.max { $0.1 < $1.1 }.map { (date: $0.0, seconds: $0.1) }
        var run = 0, best = 0, prev: Date?
        for d in days.map(\.0).sorted() {
            let next = prev.flatMap { cal.date(byAdding: .day, value: 1, to: $0).map { cal.startOfDay(for: $0) } }
            run = next == d ? run + 1 : 1
            best = max(best, run)
            prev = d
        }
        longestStreak = best
        peakHour = period == .allTime ? s.hours.max { $0.value < $1.value }.flatMap { Int($0.key) } : nil
    }

    /// A listening type from the busiest hour.
    var persona: (title: String, line: String, icon: String)? {
        guard let h = peakHour else { return nil }
        switch h {
        case 5..<11: return ("Early Bird", "Your music starts before the day does.", "sunrise.fill")
        case 11..<17: return ("Daytime Drifter", "Afternoons are for your headphones.", "sun.max.fill")
        case 17..<22: return ("Evening Vibes", "The sun goes down, the volume goes up.", "sunset.fill")
        default: return ("Night Owl", "Your best songs come out after dark.", "moon.stars.fill")
        }
    }
}

// MARK: - The story

/// A full-screen recap told in pages, like stories: tap right for next, left for back, or let it play.
/// Keeps the last recap, so page taps and the progress bar don't redo it. Redone when the period or the stats change.
final class WrapCache {
    private var key: (WrapPeriod, Double, Int, Int)?
    private var last: WrapData?

    func data(_ s: ListenStats, tracks: [Track], period: WrapPeriod) -> WrapData {
        if let k = key, let last, k.0 == period, k.1 == s.seconds, k.2 == s.plays, k.3 == tracks.count { return last }
        let d = WrapData(s, tracks: tracks, period: period)
        key = (period, s.seconds, s.plays, tracks.count)
        last = d
        return d
    }
}

struct WrappedView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var period: WrapPeriod
    @State private var page = 0
    /// When the current page started showing: the bar fills from this clock, so it can't lag behind fast taps.
    @State private var pageStart = Date.now
    @State private var shareImage: UIImage?
    @State private var cache = WrapCache()

    private static let pageTime = 7.0

    /// `initial`: the period it opens on (the monthly recap opens on last month).
    init(initial: WrapPeriod = .allTime) {
        _period = State(initialValue: initial)
    }

    var body: some View {
        let data = cache.data(player.stats, tracks: player.tracks, period: period)
        let pages = Self.pages(for: data)
        let current = pages[min(page, pages.count - 1)]

        ZStack {
            WrapBackground(colors: current.colors)
                .ignoresSafeArea()

            pageView(current, data)
                // Only a page change swaps the page; a new period just fades its numbers over (no flicker).
                .id(page)
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.94)),
                                        removal: .opacity))
                .padding(.horizontal, 28)
                .padding(.top, 70)
                .padding(.bottom, 40)
                .allowsHitTesting(false)

            // Tap zones: left third back, the rest forward.
            HStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { i in
                    Color.clear.contentShape(.rect).frame(maxWidth: .infinity)
                        .onTapGesture { tap(i == 0 ? -1 : 1, pages.count) }
                }
            }
            .ignoresSafeArea()

            controls(pages.count, data)
        }
        .foregroundStyle(.white)
        .statusBarHidden()
        .task(id: "\(period.id)-\(page)") {
            pageStart = .now
            // The intro waits for a tap ("Tap to continue"): it holds the period menu, which an automatic page
            // turn used to yank away while it was open.
            guard page > 0 else { return }
            try? await Task.sleep(for: .seconds(Self.pageTime))
            guard !Task.isCancelled, page < pages.count - 1 else { return }
            go(1, pages.count)
        }
        .task(id: period) { shareImage = nil }
    }

    /// Nothing comes before the intro, so there every tap goes on (its "Tap to continue" is in the left third).
    private func tap(_ step: Int, _ count: Int) {
        // The tap that closes the period menu must not turn the page.
        if !MenuGuard.swallowTap() { go(page == 0 ? 1 : step, count) }
    }

    private func go(_ step: Int, _ count: Int) {
        let next = page + step
        guard next >= 0 else { return }
        guard next < count else { dismiss(); return }
        Haptic.select()
        pageStart = .now
        withAnimation(.smooth(duration: 0.45)) { page = next }
    }

    // MARK: Controls on top

    private func controls(_ count: Int, _ data: WrapData) -> some View {
        VStack {
            // Only the page you're on fills; earlier ones are full, later ones empty. Never animated, so fast taps
            // can't leave several bars sliding at once.
            // The intro waits for a tap: no bar is filling there, so no timer either.
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: page == 0)) { ctx in
                let now = min(max(ctx.date.timeIntervalSince(pageStart) / Self.pageTime, 0), 1)
                HStack(spacing: 4) {
                    ForEach(0..<count, id: \.self) { i in
                        GeometryReader { g in
                            Capsule().fill(.white.opacity(0.3))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(.white)
                                        .frame(width: g.size.width * (i < page ? 1 : i == page && page > 0 ? now : 0))
                                }
                        }
                        .frame(height: 3)
                    }
                }
            }
            .transaction { $0.animation = nil }
            .padding(.top, 10)

            HStack {
                if page == 0 {
                    Menu {
                        Picker("Period", selection: Binding(get: { period }, set: { p in
                            withAnimation(.smooth) { period = p; page = 0 }
                        })) {
                            ForEach(WrapPeriod.available(player.stats)) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Label(period.title, systemImage: "chevron.down")
                            .labelStyle(TrailingIconLabel())
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.white.opacity(0.18), in: .capsule)
                    }
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 36, height: 36)
                        .background(.white.opacity(0.18), in: .circle)
                }
                .accessibilityLabel("Close")
            }
            .padding(.top, 8)

            Spacer()

            if page == count - 1, count > 1 {
                shareButton(data)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 24)
    }

    @ViewBuilder private func shareButton(_ data: WrapData) -> some View {
        Group {
            if let img = shareImage {
                ShareLink(item: Image(uiImage: img),
                          preview: SharePreview("My \(data.period.title) Wrapped", image: Image(uiImage: img))) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            } else {
                Label("Share", systemImage: "square.and.arrow.up").opacity(0.5)
            }
        }
        .font(.headline)
        .foregroundStyle(.black)
        .padding(.horizontal, 28).padding(.vertical, 14)
        .background(.white, in: .capsule)
        .task(id: data.period) {
            let r = ImageRenderer(content: WrapSummaryCard(data: data).frame(width: 360, height: 640))
            r.scale = 3
            shareImage = r.uiImage
        }
    }

    // MARK: Pages

    private enum Kind { case intro, minutes, artist, songs, habits, persona, summary }
    private struct Page { let kind: Kind; let colors: [Color] }

    private static func pages(for d: WrapData) -> [Page] {
        func c(_ hex: UInt32) -> Color {
            Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
        }
        var out = [Page(kind: .intro, colors: [c(0x1B1340), c(0x6A1B9A), c(0xFF2D78)])]
        guard d.seconds >= 60 else { return out }
        out.append(Page(kind: .minutes, colors: [c(0x0B3D2E), c(0x0FA37F), c(0xC6F432)]))
        if !d.artists.isEmpty { out.append(Page(kind: .artist, colors: [c(0x3A0B0B), c(0xE0245E), c(0xFFB020)])) }
        if !d.songs.isEmpty { out.append(Page(kind: .songs, colors: [c(0x061A40), c(0x0A60DF), c(0x40E0FF)])) }
        out.append(Page(kind: .habits, colors: [c(0x2B0A3D), c(0xC46EFF), c(0xFF8AD8)]))
        if d.persona != nil { out.append(Page(kind: .persona, colors: [c(0x101010), c(0xFF6A00), c(0xFFD60A)])) }
        out.append(Page(kind: .summary, colors: [c(0x0E0E10), c(0x3A3A3F), c(0x6A1B9A)]))
        return out
    }

    @ViewBuilder private func pageView(_ p: Page, _ d: WrapData) -> some View {
        switch p.kind {
        case .intro: intro(d)
        case .minutes: minutes(d)
        case .artist: artist(d)
        case .songs: songs(d)
        case .habits: habits(d)
        case .persona: persona(d)
        case .summary: WrapSummaryCard(data: d).clipShape(.rect(cornerRadius: 28, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 30, y: 10).padding(.bottom, 60)
        }
    }

    private func intro(_ d: WrapData) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer()
            Text("Your").font(.system(size: 34, weight: .semibold)).opacity(0.8)
            Text("Wrapped").font(.system(size: 64, weight: .black)).minimumScaleFactor(0.6)
            Text(d.seconds >= 60 ? "Let's look back at \(d.period == .allTime ? "everything you've played" : d.period.title)."
                                 : "Not much to show for \(d.period.title) yet. Play some music and come back.")
                .font(.title3.weight(.medium)).opacity(0.85)
                .contentTransition(.opacity)
            Spacer()
            Text("Tap to continue").font(.footnote.weight(.semibold)).opacity(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func minutes(_ d: WrapData) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            Text("You listened for").font(.title2.weight(.semibold)).opacity(0.85)
            Text(d.minutes.formatted()).font(.system(size: 88, weight: .black)).minimumScaleFactor(0.4).lineLimit(1)
            Text(d.minutes == 1 ? "minute" : "minutes").font(.system(size: 34, weight: .bold))
            Text(minutesLine(d)).font(.title3.weight(.medium)).opacity(0.85).padding(.top, 10)
            Spacer()
            HStack(spacing: 28) {
                bigStat("\(d.plays.formatted())", d.plays == 1 ? "play" : "plays")
                bigStat("\(d.songCount)", d.songCount == 1 ? "song" : "songs")
                bigStat("\(d.artistCount)", d.artistCount == 1 ? "artist" : "artists")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func minutesLine(_ d: WrapData) -> String {
        let hours = d.seconds / 3600
        if hours >= 48 { return "That's \(Int(hours / 24)) full days of nonstop music." }
        if hours >= 2 { return "That's \(Int(hours)) hours with your headphones on." }
        return "Every minute counts."
    }

    private func bigStat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 30, weight: .heavy))
            Text(label).font(.subheadline.weight(.semibold)).opacity(0.75)
        }
    }

    private func artist(_ d: WrapData) -> some View {
        let top = d.artists[0]
        return VStack(spacing: 18) {
            Text("Your #1 artist").font(.title3.weight(.semibold)).opacity(0.85)
            ArtworkView(url: top.cover, size: 220, radius: 110)
                .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
            Text(top.name).font(.system(size: 40, weight: .black)).multilineTextAlignment(.center)
                .minimumScaleFactor(0.5).lineLimit(2)
            Text(StatsView.time(top.seconds) + " together").font(.headline).opacity(0.85)
            VStack(spacing: 10) {
                ForEach(Array(d.artists.dropFirst().enumerated()), id: \.offset) { i, a in
                    HStack(spacing: 12) {
                        Text("\(i + 2)").font(.headline.monospacedDigit()).opacity(0.6).frame(width: 20)
                        ArtworkView(url: a.cover, size: 36, radius: 18)
                        Text(a.name).font(.headline).lineLimit(1)
                        Spacer()
                        Text(StatsView.time(a.seconds)).font(.subheadline).opacity(0.75)
                    }
                }
            }
            .padding(.top, 8)
            Spacer(minLength: 0)
        }
    }

    private func songs(_ d: WrapData) -> some View {
        let top = d.songs[0]
        return VStack(alignment: .leading, spacing: 16) {
            Text("Your top songs").font(.title3.weight(.semibold)).opacity(0.85)
            HStack(alignment: .bottom, spacing: 16) {
                ArtworkView(url: top.track.url, size: 150, radius: 16)
                    .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
                VStack(alignment: .leading, spacing: 4) {
                    Text("#1").font(.system(size: 44, weight: .black))
                    Text(top.track.title).font(.title2.weight(.bold)).lineLimit(2).minimumScaleFactor(0.6)
                    Text(top.track.artist).font(.subheadline).opacity(0.8).lineLimit(1)
                    Text(top.plays == 1 ? "1 play" : "\(top.plays) plays").font(.subheadline.weight(.semibold)).opacity(0.9)
                }
            }
            VStack(spacing: 12) {
                ForEach(Array(d.songs.dropFirst().enumerated()), id: \.offset) { i, s in
                    HStack(spacing: 12) {
                        Text("\(i + 2)").font(.headline.monospacedDigit()).opacity(0.6).frame(width: 20)
                        ArtworkView(url: s.track.url, size: 48, radius: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.track.title).font(.headline).lineLimit(1)
                            Text(s.track.artist).font(.subheadline).opacity(0.75).lineLimit(1)
                        }
                        Spacer()
                        Text("\(s.plays)").font(.headline.monospacedDigit()).opacity(0.85)
                    }
                }
            }
            .padding(.top, 10)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func habits(_ d: WrapData) -> some View {
        VStack(alignment: .leading, spacing: 26) {
            Spacer()
            VStack(alignment: .leading, spacing: 6) {
                Text("Your highlights").font(.title3.weight(.semibold)).opacity(0.85)
                Text("You kept showing up").font(.system(size: 36, weight: .black))
            }
            habit("calendar", "\(d.daysWithMusic)", d.daysWithMusic == 1 ? "day with music" : "days with music")
            habit("flame.fill", "\(d.longestStreak)", d.longestStreak == 1 ? "day streak, your longest" : "days in a row, your longest streak")
            if let b = d.bestDay {
                habit("trophy.fill", StatsView.time(b.seconds),
                      "on \(b.date.formatted(Calendar.current.isDate(b.date, equalTo: .now, toGranularity: .year) ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.day().month(.wide).year())), your biggest day")
            }
            if !player.favorites.isEmpty {
                habit("star.fill", "\(player.favorites.count)", player.favorites.count == 1 ? "favorite song so far" : "favorite songs so far")
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func habit(_ icon: String, _ value: String, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.system(size: 40, weight: .heavy))
                Text(label).font(.headline).opacity(0.85)
            }
        }
    }

    private func persona(_ d: WrapData) -> some View {
        let p = d.persona!
        return VStack(spacing: 20) {
            Spacer()
            Text("Your listening type").font(.title3.weight(.semibold)).opacity(0.85)
            Image(systemName: p.icon).font(.system(size: 96)).symbolRenderingMode(.hierarchical)
            Text(p.title).font(.system(size: 50, weight: .black)).multilineTextAlignment(.center)
            Text(p.line).font(.title3.weight(.medium)).multilineTextAlignment(.center).opacity(0.85)
            if let h = d.peakHour {
                let start = Calendar.current.date(from: DateComponents(hour: h)) ?? .now
                Text("Most played around \(start.formatted(date: .omitted, time: .shortened))")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.white.opacity(0.18), in: .capsule)
            }
            Spacer()
        }
    }
}

/// "All Time ⌄": the arrow after the text.
private struct TrailingIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.title; configuration.icon.font(.caption.weight(.bold)) }
    }
}

// MARK: - Background

/// A slow mesh of the page's three colors, the same kind of drift as the player's Living Background.
private struct WrapBackground: View {
    @Environment(\.scenePhase) private var phase
    let colors: [Color]

    var body: some View {
        let (a, b, c) = (colors[0], colors[1], colors[2])
        // A slow drift: 20 fps looks the same as 30 and costs a third less.
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: phase != .active)) { ctx in
            MeshGradient(width: 3, height: 3, points: Self.points(ctx.date.timeIntervalSinceReferenceDate),
                         colors: [a, b, a, b, c, b, a, b, c], smoothsColors: true)
        }
        .animation(.smooth(duration: 0.8), value: colors)
        .overlay(Color.black.opacity(0.15))
    }

    private static func points(_ t: TimeInterval) -> [SIMD2<Float>] {
        func w(_ s: Double, _ p: Double, _ amp: Double = 0.16) -> Float { Float(sin(t * s + p) * amp) }
        return [
            [0, 0], [0.5 + w(0.5, 0), 0], [1, 0],
            [0, 0.5 + w(0.4, 1)], [0.5 + w(0.33, 2, 0.22), 0.5 + w(0.45, 3, 0.22)], [1, 0.5 + w(0.55, 4)],
            [0, 1], [0.5 + w(0.38, 5), 1], [1, 1],
        ]
    }
}

// MARK: - Shareable card

/// The last page, and the picture that Share sends: everything on one card.
struct WrapSummaryCard: View {
    let data: WrapData

    private var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Music"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(data.period.title.uppercased()).font(.caption.weight(.heavy)).tracking(1.5).opacity(0.8)
                Spacer()
                Text(appName).font(.caption.weight(.heavy)).opacity(0.8)
            }
            Text("Wrapped").font(.system(size: 44, weight: .black))
            HStack(alignment: .top, spacing: 20) {
                col("Top Artists", data.artists.prefix(5).map(\.name))
                col("Top Songs", data.songs.prefix(5).map(\.track.title))
            }
            Spacer(minLength: 0)
            HStack(spacing: 24) {
                stat("Minutes", data.minutes.formatted())
                stat("Plays", data.plays.formatted())
                stat("Best Streak", "\(data.longestStreak)d")
            }
        }
        .foregroundStyle(.white)
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.42, green: 0.11, blue: 0.6), Color(red: 1, green: 0.18, blue: 0.47)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let url = data.songs.first?.track.url, let img = Artwork.anySmall(url) {
                    Image(uiImage: img).resizable().scaledToFill().blur(radius: 40).opacity(0.45)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
            }
        }
        .clipped()
    }

    private func col(_ title: String, _ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.heavy)).opacity(0.75)
            ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(i + 1)").font(.footnote.weight(.bold).monospacedDigit()).opacity(0.6)
                    Text(n).font(.subheadline.weight(.bold)).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption.weight(.heavy)).opacity(0.75)
            Text(value).font(.title2.weight(.black))
        }
    }
}
