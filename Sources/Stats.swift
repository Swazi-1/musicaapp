import SwiftUI
import UniformTypeIdentifiers

// MARK: - Listening stats

private struct TopSong { let track: Track; let seconds: Double; let plays: Int }

/// Cached derived view of `ListenStats` so opening sheets/dialogs or toggling favorites doesn't re-sort or recount days.
private final class StatsCache {
    struct Summary {
        let artists: [(key: String, value: Double)]
        let artistCover: [String: URL]
        let songs: [TopSong]
        let playedCount: Int
        let week: [Double]
        let average: Double
        let change: Double?
    }

    private var key: (Double, Int, Int, Date)?
    private var lastTracks: [Track] = []
    private var last: Summary?

    func summary(for s: ListenStats, tracks: [Track]) -> Summary {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        if let k = key, let last, k.0 == s.seconds, k.1 == s.plays, k.2 == s.songs.count, k.3 == today, tracks == lastTracks { return last }

        var byName: [String: Track] = [:]
        var artistCoverSec: [String: (url: URL, seconds: Double)] = [:]
        for t in tracks {
            byName[t.url.lastPathComponent] = t
            let a = t.artist.isEmpty ? "Unknown Artist" : t.artist
            let sec = s.songs[t.url.lastPathComponent] ?? 0
            if artistCoverSec[a].map({ sec > $0.seconds }) ?? true { artistCoverSec[a] = (t.url, sec) }
        }
        let artists = Array(s.artists.sorted { $0.value > $1.value }.prefix(5))
        var all: [TopSong] = []
        var playedCount = 0
        for (k, v) in s.songs {
            if let t = byName[k] {
                playedCount += 1
                all.append(TopSong(track: t, seconds: v, plays: s.songPlays[k] ?? 0))
            }
        }
        // Rank by plays like Apple Music Replay, so a short song played a lot isn't beaten by one long song.
        all.sort { $0.plays != $1.plays ? $0.plays > $1.plays : $0.seconds > $1.seconds }

        func day(_ ago: Int) -> Double { s.days[ListenStats.dayKey(cal.date(byAdding: .day, value: -ago, to: .now) ?? .now)] ?? 0 }
        let week: [Double] = (0..<7).map { day(6 - $0) }
        let weekTotal = week.reduce(0, +)
        let lastWeek = (7..<14).reduce(0) { $0 + day($1) }
        let tracked = (cal.dateComponents([.day], from: cal.startOfDay(for: s.since), to: today).day ?? 6) + 1
        let avgDays = Double(min(7, max(1, tracked)))
        let result = Summary(
            artists: artists,
            artistCover: artistCoverSec.mapValues(\.url),
            songs: Array(all.prefix(5)),
            playedCount: playedCount,
            week: week,
            average: weekTotal / avgDays,
            change: tracked >= 14 && lastWeek >= 60 ? (weekTotal - lastWeek) / lastWeek : nil
        )
        key = (s.seconds, s.plays, s.songs.count, today)
        lastTracks = tracks
        last = result
        return result
    }
}

/// Settings → Your Listening. Same look as Settings: a big gradient card on top, then rounded cards.
struct StatsView: View {
    @Environment(Player.self) private var player
    @State private var confirmReset = false
    @State private var songInfo: Track?
    @State private var cache = StatsCache()

    var body: some View {
        let s = player.stats
        let empty = s.seconds < 1
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if empty {
                    ContentUnavailableView("No Listening Yet", systemImage: "chart.bar.fill",
                                           description: Text("Play some music and your stats show up here."))
                        .padding(.vertical, 60)
                } else {
                    content(s)
                }
                // Also without any listening yet: a new iPhone is when a backup is needed. Outside the if, so a file
                // waiting to be imported stays when the first song starts counting.
                StatsBackup(empty: empty)
                if !empty { resetButton }
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 30)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Listening Stats")
        .sheet(item: $songInfo) { SongStatsView(track: $0) }
        // Count the song that's playing right now too.
        .onAppear { player.logListening() }
    }

    private func content(_ s: ListenStats) -> some View {
        let m = cache.summary(for: s, tracks: player.tracks)

        return VStack(alignment: .leading, spacing: 28) {
            StatsHero(seconds: s.seconds, since: s.since, plays: s.plays, songs: m.playedCount, artists: s.artists.count)

            SettingsGroup("Last 7 Days") { WeekCard(week: m.week, average: m.average, change: m.change) }

            if !m.artists.isEmpty {
                SettingsGroup("Top Artists") {
                    // Runs to the screen's edges when it scrolls, but starts in line with the cards.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(m.artists.indices, id: \.self) { i in
                                let a = m.artists[i]
                                ArtistCircle(rank: i + 1, name: a.key, seconds: a.value, cover: m.artistCover[a.key])
                            }
                        }
                    }
                    .contentMargins(.horizontal, 18, for: .scrollContent)
                    .padding(.horizontal, -18)
                }
            }

            if !m.songs.isEmpty {
                SettingsGroup("Top Songs", footer: "Ranked by plays. A play counts after 30 seconds, or near the end of a shorter song.") {
                    SettingsCard {
                        ForEach(m.songs.indices, id: \.self) { i in
                            let e = m.songs[i]
                            if i > 0 { Divider().padding(.leading, 86) }
                            Button { songInfo = e.track } label: {
                                HStack(spacing: 12) {
                                    RankNumber(i + 1)
                                    ArtworkView(url: e.track.url, size: 44, radius: 8)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(e.track.title).foregroundStyle(Color.primary)
                                        if !e.track.artist.isEmpty {
                                            Text(e.track.artist).font(.subheadline).foregroundStyle(.secondary)
                                        }
                                    }
                                    .lineLimit(1)
                                    Spacer(minLength: 8)
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text(e.plays == 1 ? "1 play" : "\(e.plays) plays")
                                            .font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                                        Text(Self.time(e.seconds)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 10)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Shows Song Stats")
                        }
                    }
                }
            }

            SettingsGroup("Achievements", footer: Self.trophyFooter(s)) {
                SettingsCard {
                    TrophiesCard(stats: s)
                }
            }
        }
    }

    private var resetButton: some View {
        Button { confirmReset = true } label: {
            Text("Reset Listening Stats")
                .font(.body.weight(.medium))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22, style: .continuous))
                .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(CardPressStyle())
        // Pops up from the button itself, not the middle of the screen.
        .confirmationDialog("Reset Listening Stats?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset Stats", role: .destructive) { player.resetStats(); Haptic.warning() }
        } message: {
            Text("Your listening time, plays and top lists start over from zero.")
        }
    }

    /// "3h 15m" for the big number: rounded like time(), so it matches Daily Average and Best Day
    /// ("3,2 hr" next to "3 hrs, 15 min" looked wrong).
    static func big(_ sec: Double) -> String {
        if sec < 60 { return "<1 min" }
        return Duration.seconds(sec).formatted(.units(allowed: [.hours, .minutes], width: .narrow, maximumUnitCount: 2))
    }

    /// "3 hr, 12 min"
    static func time(_ sec: Double) -> String {
        // Same rounding everywhere, and no confusing "0 min" for a few seconds.
        if sec < 60 { return "<1 min" }
        return Duration.seconds(sec).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
    }

    /// The line under the trophy case: the next one to chase.
    static func trophyFooter(_ s: ListenStats) -> String {
        guard let next = Trophy.all.first(where: { !$0.unlocked(in: s) }) else {
            return "Every trophy unlocked. Legend status."
        }
        return "Next trophy: \(next.title) — \(next.leftText(in: s))."
    }

    /// "2026-12-4" back to a date.
    static func date(fromKey k: String) -> Date? {
        let p = k.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    /// Days in a row with music, up to today (today not counted yet doesn't break it).
    static func streak(_ s: ListenStats) -> Int {
        let cal = Calendar.current
        var d = Date.now
        if s.days[ListenStats.dayKey(d)] == nil { d = cal.date(byAdding: .day, value: -1, to: d) ?? d }
        var n = 0
        while s.days[ListenStats.dayKey(d)] != nil {
            n += 1
            d = cal.date(byAdding: .day, value: -1, to: d) ?? d
        }
        return n
    }
}

// MARK: - Backup

/// The exported stats file.
struct StatsDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// Bottom of Listening Stats, right above Reset: saves the stats as a file and brings them back.
private struct StatsBackup: View {
    @Environment(Player.self) private var player
    /// Nothing listened to yet: there's nothing to export, only to bring back.
    let empty: Bool
    @State private var exporting = false
    @State private var exportDoc: StatsDocument?
    @State private var importing = false
    @State private var reading = false
    @State private var pending: ListenStats?
    @State private var problem: String?

    var body: some View {
        SettingsGroup("Backup", footer: "Export saves your stats as a file. Import brings them back, on this iPhone or a new one.") {
            HStack(spacing: 12) {
                if !empty {
                    Button(action: export) {
                        ActionTile(icon: "square.and.arrow.up", title: "Export Stats", subtitle: "Save a backup file")
                    }
                    .buttonStyle(CardPressStyle())
                    .fileExporter(isPresented: $exporting, document: exportDoc, contentType: .json,
                                  defaultFilename: "Pulse Listening Stats \(Date.now.formatted(.iso8601.year().month().day()))") { r in
                        exportDoc = nil
                        switch r {
                        case .success: Haptic.success()
                        case .failure: problem = "The backup couldn't be saved. Try another folder."
                        }
                    }
                }
                Button { problem = nil; importing = true } label: {
                    ActionTile(icon: "square.and.arrow.down", title: "Import Stats",
                               subtitle: empty ? "From a backup file" : "Add to or replace yours")
                }
                .buttonStyle(CardPressStyle())
                .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText]) { r in
                    if case .success(let url) = r { read(url) }
                }
            }
            // The review stays right under the buttons, so it can't get lost while the file picker closes.
            if reading {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Reading file…").font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            } else if let pending {
                ImportReview(stats: pending, empty: empty,
                             add: { finish(pending, merge: true) },
                             replace: { finish(pending, merge: false) },
                             cancel: { self.pending = nil })
            } else if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 4)
            }
        }
        .animation(.smooth, value: pending == nil)
    }

    private func export() {
        problem = nil
        // The song that's playing right now counts too.
        player.logListening()
        guard let data = player.stats.exported() else {
            problem = "The backup couldn't be made."
            return
        }
        exportDoc = StatsDocument(data: data)
        exporting = true
    }

    private func read(_ url: URL) {
        pending = nil
        reading = true
        Task {
            // The file can be in iCloud: read and parse it off the main thread.
            let parsed = await Task.detached(priority: .userInitiated) { () -> ListenStats? in
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { return nil }
                return ListenStats.imported(from: data)
            }.value
            reading = false
            pending = parsed
            if parsed == nil { problem = "That file isn't a Listening Stats backup." }
        }
    }

    private func finish(_ s: ListenStats, merge: Bool) {
        player.importStats(s, merge: merge)
        pending = nil
        Haptic.success()
    }
}

struct ActionTile: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.pulse)
                .frame(width: 40, height: 40)
                .background(Color.pulse.opacity(0.15), in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20, style: .continuous))
        .contentShape(.rect(cornerRadius: 20))
    }
}

/// What's in the picked file, before anything changes.
private struct ImportReview: View {
    @Environment(Player.self) private var player
    let stats: ListenStats
    let empty: Bool
    let add: () -> Void
    let replace: () -> Void
    let cancel: () -> Void
    @State private var confirmReplace = false

    /// A backup of these same stats (same start date): Add would count everything twice.
    private var sameStats: Bool { !empty && abs(stats.since.timeIntervalSince(player.stats.since)) < 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                IconTile(systemImage: "arrow.down.doc.fill", colors: [.green, .teal])
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ready to Import")
                    Text("\(StatsView.time(stats.seconds)) of listening · \(stats.plays == 1 ? "1 play" : "\(stats.plays) plays")")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if sameStats {
                        Text("A backup of your current stats: adding it would count everything twice.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Button("Cancel", action: cancel)
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                Spacer(minLength: 0)
                if empty {
                    Button("Import", action: replace)
                        .buttonStyle(.borderedProminent)
                        .tint(.pulse)
                } else {
                    Button("Replace") { confirmReplace = true }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .confirmationDialog("Replace your listening stats?", isPresented: $confirmReplace, titleVisibility: .visible) {
                            Button("Replace", role: .destructive, action: replace)
                        } message: {
                            Text("Your current stats are swapped for this file's. This can't be undone.")
                        }
                    Button("Add", action: add)
                        .disabled(sameStats)
                        .buttonStyle(.borderedProminent)
                        .tint(.pulse)
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22, style: .continuous))
    }
}

// MARK: - Pieces

/// Lifetime total on the same gradient card as Settings' Your Listening, with the counts along the bottom.
private struct StatsHero: View {
    let seconds: Double
    let since: Date
    let plays: Int
    /// Only songs still in the library (deleted songs keep their minutes in the total, but aren't counted here).
    let songs: Int
    let artists: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Lifetime Listening", systemImage: "waveform")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.95))
            Text(StatsView.big(seconds))
                .font(.system(size: 50, weight: .bold, design: .rounded))
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("Since \(since.formatted(date: .abbreviated, time: .omitted))")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.9))
            Rectangle().fill(.white.opacity(0.25)).frame(height: 1).padding(.vertical, 14)
            HStack(spacing: 0) {
                count(plays, plays == 1 ? "Play" : "Plays")
                count(songs, songs == 1 ? "Song" : "Songs")
                count(artists, artists == 1 ? "Artist" : "Artists")
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.iconTop, .iconBottom], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 26, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func count(_ n: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(n.formatted()).font(.system(.title3, design: .rounded).bold()).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.9))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The last 7 days as bars, today on the right. Shows the daily average; tap a day for that day's time, again to go back.
private struct WeekCard: View {
    let week: [Double]
    let average: Double
    /// This week compared to last week (0.35 = 35% more), nil until there's a last week to compare to.
    let change: Double?
    @State private var picked: Int?

    private static let height = 110.0

    var body: some View {
        VStack(spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(picked.map { name($0) } ?? "Daily Average")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Text(amount(picked.map { week[$0] } ?? average))
                        .font(.system(.title, design: .rounded).bold())
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 8)
                if let change { changePill(change) }
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                ForEach(0..<7, id: \.self) { i in day(i) }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22, style: .continuous))
    }

    private func day(_ i: Int) -> some View {
        // Never below 10 min, so a few minutes don't look like a full bar.
        let top = max(week.max() ?? 0, 600)
        let on = i == (picked ?? 6)
        return Button {
            Haptic.select()
            withAnimation(.snappy(duration: 0.25)) { picked = picked == i ? nil : i }
        } label: {
            VStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(week[i] < 1 ? Color.primary.opacity(0.08) : Color.pulse.opacity(on ? 1 : 0.4))
                    .frame(height: max(8, Self.height * week[i] / top))
                    .frame(height: Self.height, alignment: .bottom)
                Text(date(i).formatted(.dateTime.weekday(.narrow)))
                    .font(.caption.weight(on ? .bold : .medium))
                    .foregroundStyle(on ? Color.primary : Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name(i)), \(amount(week[i]))")
    }

    private func changePill(_ change: Double) -> some View {
        Label("\(abs(change).formatted(.percent.precision(.fractionLength(0)))) vs last week",
              systemImage: change >= 0 ? "arrow.up.right" : "arrow.down.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.07), in: .capsule)
    }

    private func date(_ i: Int) -> Date { Calendar.current.date(byAdding: .day, value: i - 6, to: .now) ?? .now }
    private func name(_ i: Int) -> String { i == 6 ? "Today" : i == 5 ? "Yesterday" : date(i).formatted(.dateTime.weekday(.wide)) }
    private func amount(_ sec: Double) -> String { sec < 1 ? "0 min" : StatsView.time(sec) }
}

/// One of the top artists: a round cover with its rank, the name and the time.
private struct ArtistCircle: View {
    let rank: Int
    let name: String
    let seconds: Double
    let cover: URL?

    var body: some View {
        VStack(spacing: 2) {
            ArtworkView(url: cover, size: 92, radius: 46)
                .overlay(alignment: .bottomTrailing) {
                    Text("\(rank)")
                        .font(.system(.footnote, design: .rounded).bold())
                        .frame(width: 28, height: 28)
                        .background(Color(.secondarySystemGroupedBackground), in: .circle)
                        .overlay(Circle().strokeBorder(Color(.systemGroupedBackground), lineWidth: 3))
                }
                .padding(.bottom, 6)
            Text(name).font(.subheadline.weight(.semibold)).minimumScaleFactor(0.8)
            Text(StatsView.time(seconds)).font(.caption).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(width: 104)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Number \(rank), \(name), \(StatsView.time(seconds))")
    }
}

struct RankNumber: View {
    let n: Int
    init(_ n: Int) { self.n = n }

    var body: some View {
        Text("\(n)")
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 18)
    }
}

// MARK: - Achievements

/// A listening-time trophy. Hours only go up, so every trophy is a one-way milestone.
private struct Trophy: Identifiable {
    let hours: Int
    let title: String
    let note: String
    let icon: String
    let colors: [Color]

    var id: Int { hours }
    var seconds: Double { Double(hours) * 3600 }

    func unlocked(in s: ListenStats) -> Bool { s.seconds >= seconds }

    /// "14 hr, 20 min to go", or "Unlocked".
    func leftText(in s: ListenStats) -> String {
        let left = seconds - s.seconds
        if left <= 0 { return "Unlocked" }
        if left < 3600 { return "\(max(1, Int(left / 60))) min to go" }
        return StatsView.time(left) + " to go"
    }

    static let all: [Trophy] = [
        Trophy(hours: 10, title: "First Spin",
               note: "Ten hours in. Your headphones are officially warmed up.",
               icon: "headphones", colors: [.teal, .blue]),
        Trophy(hours: 25, title: "Warming Up",
               note: "A full day of music, and you're just getting started.",
               icon: "flame.fill", colors: [.orange, .red]),
        Trophy(hours: 50, title: "Daily Dose",
               note: "Fifty hours. Music is part of the routine now.",
               icon: "music.note", colors: [.pink, .purple]),
        Trophy(hours: 100, title: "Century Club",
               note: "One hundred hours. That's a proper habit.",
               icon: "rosette", colors: [.yellow, .orange]),
        Trophy(hours: 200, title: "Music Lover",
               note: "Two hundred hours. You don't just listen, you live in it.",
               icon: "heart.fill", colors: [.pink, .red]),
        Trophy(hours: 500, title: "Sound Collector",
               note: "Five hundred hours. Every mood has a soundtrack.",
               icon: "music.note.house.fill", colors: [.green, .teal]),
        Trophy(hours: 1_000, title: "Ultimate Listener",
               note: "A thousand hours. You know every lyric by heart.",
               icon: "trophy.fill", colors: [.yellow, .orange]),
        Trophy(hours: 2_000, title: "Pulse Addict",
               note: "Two thousand hours. Silence never stood a chance.",
               icon: "bolt.fill", colors: [.purple, .indigo]),
        Trophy(hours: 10_000, title: "Living Legend",
               note: "Ten thousand hours. Music is your second language.",
               icon: "crown.fill", colors: [.yellow, .orange]),
    ]
}

/// The trophy case: latest medal up top, progress toward the selected one, and every medal in a row.
private struct TrophiesCard: View {
    let stats: ListenStats
    @State private var picked: Int?

    private var latest: Trophy? { Trophy.all.last { $0.unlocked(in: stats) } }
    private var unlockedCount: Int { Trophy.all.filter { $0.unlocked(in: stats) }.count }

    /// What the card shows: the medal you tapped, else the newest one you earned, else the first.
    private var shown: Trophy {
        if let picked, let t = Trophy.all.first(where: { $0.hours == picked }) { return t }
        return latest ?? Trophy.all[0]
    }

    private var previousHours: Int {
        guard let i = Trophy.all.firstIndex(where: { $0.hours == shown.hours }), i > 0 else { return 0 }
        return Trophy.all[i - 1].hours
    }

    /// How far you are from the previous trophy to this one, so the bar always moves.
    private var fraction: Double {
        let lo = Double(previousHours), hi = Double(shown.hours)
        guard hi > lo else { return 1 }
        return min(max((stats.seconds / 3600 - lo) / (hi - lo), 0), 1)
    }

    var body: some View {
        let unlocked = shown.unlocked(in: stats)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                TrophyMedal(trophy: shown, size: 54, unlocked: unlocked)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(unlocked ? "Unlocked Trophy" : "Locked Trophy")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(unlocked ? Color.pulseText : Color.secondary)
                        Spacer(minLength: 0)
                        Text("\(unlockedCount) of \(Trophy.all.count)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(shown.title).font(.title3.bold())
                    Text(shown.note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(spacing: 6) {
                TrophyBar(fraction: fraction)
                HStack(spacing: 8) {
                    Text(Self.hours(previousHours)).font(.caption2).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(shown.leftText(in: stats))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(unlocked ? Color.green : Color.secondary)
                    Spacer(minLength: 0)
                    Text(Self.hours(shown.hours)).font(.caption2).foregroundStyle(.secondary)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Trophy.all) { t in
                        let on = t.unlocked(in: stats)
                        Button {
                            Haptic.select()
                            withAnimation(.snappy(duration: 0.25)) { picked = t.hours }
                        } label: {
                            VStack(spacing: 6) {
                                TrophyMedal(trophy: t, size: 50, unlocked: on, selected: t.hours == shown.hours)
                                Text(Self.hours(t.hours))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(on ? Color.primary : Color.secondary)
                            }
                            .frame(width: 62)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(t.title), \(Self.hours(t.hours)), \(on ? "unlocked" : "locked")")
                    }
                }
                .padding(.vertical, 6)
            }
            .padding(.horizontal, -16)
            .contentMargins(.horizontal, 16, for: .scrollContent)
        }
        .padding(.vertical, 16)
    }

    private static func hours(_ h: Int) -> String { h == 1 ? "1 hr" : "\(h.formatted()) hrs" }
}

private struct TrophyMedal: View {
    let trophy: Trophy
    let size: CGFloat
    let unlocked: Bool
    var selected = false

    var body: some View {
        ZStack {
            if unlocked {
                Circle().fill(LinearGradient(colors: trophy.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            } else {
                Circle().fill(Color.primary.opacity(0.07))
            }
            Image(systemName: trophy.icon)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(unlocked ? Color.white : Color.secondary.opacity(0.55))
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if !unlocked {
                Image(systemName: "lock.fill")
                    .font(.system(size: size * 0.16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: size * 0.32, height: size * 0.32)
                    .background(Color.secondary.opacity(0.85), in: .circle)
                    .overlay(Circle().strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 1.5))
            }
        }
        .overlay {
            if selected {
                Circle().strokeBorder(Color.pulse, lineWidth: 2.5).padding(-4)
            }
        }
        .shadow(color: unlocked ? (trophy.colors.last ?? .clear).opacity(0.35) : .clear, radius: 5, y: 2)
        .accessibilityHidden(true)
    }
}

private struct TrophyBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(LinearGradient(colors: [.iconTop, .iconBottom], startPoint: .leading, endPoint: .trailing))
                    .frame(width: g.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 8)
        .animation(.easeOut(duration: 0.45), value: fraction)
        .accessibilityHidden(true)
    }
}
