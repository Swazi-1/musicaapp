import SwiftUI

// MARK: - Listening stats

private struct TopSong { let track: Track; let seconds: Double; let plays: Int }

/// Settings → Your Listening. Same look as Settings: a big gradient card on top, then tiles and rounded cards.
struct StatsView: View {
    @Environment(Player.self) private var player
    @State private var confirmReset = false
    @State private var songInfo: Track?

    var body: some View {
        let s = player.stats
        Group {
            if s.seconds < 1 {
                ContentUnavailableView("No Listening Yet", systemImage: "chart.bar.fill",
                                       description: Text("Play some music and your stats show up here."))
            } else {
                ScrollView { content(s) }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Listening Stats")
        .sheet(item: $songInfo) { SongStatsView(track: $0) }
        // Count the song that's playing right now too.
        .onAppear { player.logListening() }
    }

    private func content(_ s: ListenStats) -> some View {
        var byName: [String: Track] = [:]
        for t in player.tracks { byName[t.url.lastPathComponent] = t }
        let artists: [(key: String, value: Double)] = Array(s.artists.sorted { $0.value > $1.value }.prefix(5))
        var all: [TopSong] = []
        for (k, v) in s.songs {
            if let t = byName[k] { all.append(TopSong(track: t, seconds: v, plays: s.songPlays[k] ?? 0)) }
        }
        // Rank by plays like Apple Music Replay, so a short song played a lot isn't beaten by one long song.
        all.sort { (a: TopSong, b: TopSong) -> Bool in a.plays != b.plays ? a.plays > b.plays : a.seconds > b.seconds }
        let songs: [TopSong] = Array(all.prefix(5))

        let cal = Calendar.current
        func day(_ ago: Int) -> Double { s.days[ListenStats.dayKey(cal.date(byAdding: .day, value: -ago, to: .now) ?? .now)] ?? 0 }
        let week: [Double] = (0..<7).map { day(6 - $0) }
        let weekTotal = week.reduce(0, +)
        let lastWeek = (7..<14).reduce(0) { $0 + day($1) }
        // Average over the days actually tracked this week (stats younger than 7 days, or just reset).
        let tracked = (cal.dateComponents([.day], from: cal.startOfDay(for: s.since), to: cal.startOfDay(for: .now)).day ?? 6) + 1
        let avgDays = Double(min(7, max(1, tracked)))
        let streak = Self.streak(s)
        let longest = max(streak, Self.longestStreak(s))
        let best = s.days.max { $0.value < $1.value }
        // Best-loved song of an artist, for their picture.
        func cover(_ artist: String) -> URL? {
            player.tracks.filter { ($0.artist.isEmpty ? "Unknown Artist" : $0.artist) == artist }
                .max { (s.songs[$0.url.lastPathComponent] ?? 0) < (s.songs[$1.url.lastPathComponent] ?? 0) }?.url
        }

        return VStack(alignment: .leading, spacing: 28) {
            StatsHero(seconds: s.seconds, since: s.since, week: week, average: weekTotal / avgDays,
                      change: lastWeek >= 60 ? (weekTotal - lastWeek) / lastWeek : nil)

            HStack(spacing: 12) {
                LibraryStat(icon: "play.fill", value: "\(s.plays)", label: s.plays == 1 ? "Play" : "Plays")
                LibraryStat(icon: "music.note", value: "\(s.songs.count)", label: s.songs.count == 1 ? "Song" : "Songs")
                LibraryStat(icon: "music.mic", value: "\(s.artists.count)", label: s.artists.count == 1 ? "Artist" : "Artists")
            }

            SettingsGroup("Highlights") {
                SettingsCard {
                    StatRow(icon: "flame.fill", colors: [.orange, .red], title: "Day Streak",
                            subtitle: "Best: \(Self.days(longest))", value: Self.days(streak))
                    if let best {
                        CardDivider()
                        StatRow(icon: "trophy.fill", colors: [.yellow, .orange], title: "Best Day",
                                subtitle: Self.date(fromKey: best.key)?.formatted(date: .abbreviated, time: .omitted) ?? "",
                                value: Self.time(best.value))
                    }
                    CardDivider()
                    StatRow(icon: "calendar", colors: [.teal, .blue], title: "Days With Music",
                            subtitle: "Since \(s.since.formatted(date: .abbreviated, time: .omitted))", value: "\(s.days.count)")
                    CardDivider()
                    StatRow(icon: "star.fill", colors: [.pink, .purple], title: "Favorites",
                            subtitle: "Songs you starred", value: "\(player.favorites.count)")
                }
            }

            if s.hours.values.reduce(0, +) >= 60 {
                SettingsGroup("When You Listen", footer: "Counted from this update on.") {
                    SettingsCard { TimeOfDayCard(hours: s.hours) }
                }
            }

            if let top = artists.first {
                SettingsGroup("Top Artists") {
                    SettingsCard {
                        // #1 gets the big spot.
                        HStack(spacing: 14) {
                            ArtworkView(url: cover(top.key), size: 64, radius: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Most Listened").font(.caption.weight(.semibold)).foregroundStyle(Color.pulse)
                                Text(top.key).font(.title3.bold()).lineLimit(1)
                                Text(Self.time(top.value)).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 14)
                        .accessibilityElement(children: .combine)
                        ForEach(1..<artists.count, id: \.self) { i in
                            let a = artists[i]
                            Divider().padding(.leading, 82)
                            HStack(spacing: 12) {
                                RankNumber(i + 1)
                                ArtworkView(url: cover(a.key), size: 40, radius: 20)
                                Text(a.key).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(Self.time(a.value)).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 10)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }

            if !songs.isEmpty {
                SettingsGroup("Top Songs", footer: "Ranked by plays. A play counts after 30 seconds of the song.") {
                    SettingsCard {
                        ForEach(songs.indices, id: \.self) { i in
                            let e = songs[i]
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
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 30)
    }

    /// "12.4 hr" for the big number, minutes below an hour.
    static func big(_ sec: Double) -> String {
        let h = sec / 3600
        if h < 1 { return time(sec) }
        return "\(h.formatted(.number.precision(.fractionLength(h < 100 ? 1 : 0)))) hr"
    }

    /// "3 hr, 12 min"
    static func time(_ sec: Double) -> String {
        // Same rounding everywhere, and no confusing "0 min" for a few seconds.
        if sec < 60 { return "<1 min" }
        return Duration.seconds(sec).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
    }

    static func days(_ n: Int) -> String { n == 1 ? "1 day" : "\(n) days" }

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

    /// The longest run of days in a row with music, ever.
    static func longestStreak(_ s: ListenStats) -> Int {
        let cal = Calendar.current
        let all = Set(s.days.keys.compactMap { date(fromKey: $0) })
        var best = 0
        // Only start counting at the first day of each run.
        for d in all where !all.contains(cal.date(byAdding: .day, value: -1, to: d) ?? d) {
            var n = 1
            var x = d
            while let next = cal.date(byAdding: .day, value: 1, to: x), all.contains(next) {
                n += 1
                x = next
            }
            best = max(best, n)
        }
        return best
    }
}

// MARK: - Pieces

/// Lifetime total and this week's bars on the same pink-to-purple card as Settings' Your Listening.
private struct StatsHero: View {
    let seconds: Double
    let since: Date
    let week: [Double]
    let average: Double
    /// This week compared to last week (0.35 = 35% more), nil until there's a last week to compare to.
    let change: Double?

    var body: some View {
        let cal = Calendar.current
        // Never below 10 min, so a few minutes don't look like a full bar.
        let top = max(week.max() ?? 0, 600)
        VStack(alignment: .leading, spacing: 4) {
            Label("Lifetime Listening", systemImage: "waveform")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
            Text(StatsView.big(seconds))
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("Since \(since.formatted(date: .abbreviated, time: .omitted))")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))

            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    let d = cal.date(byAdding: .day, value: i - 6, to: .now) ?? .now
                    VStack(spacing: 6) {
                        Capsule()
                            .fill(.white.opacity(i == 6 ? 1 : 0.45))
                            .frame(width: 16, height: CGFloat(max(6, 90 * week[i] / top)))
                        Text(d.formatted(.dateTime.weekday(.narrow)))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(i == 6 ? 1 : 0.7))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 112, alignment: .bottom)
            .padding(.top, 14)
            .accessibilityHidden(true)

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Daily Average").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                    Text(StatsView.time(average)).font(.headline).foregroundStyle(.white)
                }
                Spacer(minLength: 8)
                if let change {
                    Label("\(abs(change).formatted(.percent.precision(.fractionLength(0)))) vs last week",
                          systemImage: change >= 0 ? "arrow.up.right" : "arrow.down.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.2), in: .capsule)
                }
            }
            .padding(.top, 12)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(LinearGradient(colors: [.iconPink, .iconPurple], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(alignment: .topTrailing) {
                    Circle().fill(.white.opacity(0.12)).frame(width: 180, height: 180).offset(x: 60, y: -80)
                }
                .clipShape(.rect(cornerRadius: 26, style: .continuous))
        }
        .accessibilityElement(children: .combine)
    }
}

/// Icon, title and small print on the left, the number on the right.
private struct StatRow: View {
    let icon: String
    let colors: [Color]
    let title: String
    let subtitle: String
    let value: String

    var body: some View {
        HStack(spacing: 14) {
            IconTile(systemImage: icon, colors: colors)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !subtitle.isEmpty { Text(subtitle).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            Text(value).font(.body.weight(.semibold).monospacedDigit())
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

private struct RankNumber: View {
    let n: Int
    init(_ n: Int) { self.n = n }

    var body: some View {
        Text("\(n)")
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 18)
    }
}

/// Morning, afternoon, evening and night, from the hour each stretch of listening started.
private struct DayPart {
    let name: String
    let phrase: String
    let nickname: String
    let icon: String
    let colors: [Color]
    let hours: [Int]

    static let all: [DayPart] = [
        DayPart(name: "Morning", phrase: "in the morning", nickname: "an Early Bird",
                icon: "sunrise.fill", colors: [.yellow, .orange], hours: Array(5...11)),
        DayPart(name: "Afternoon", phrase: "in the afternoon", nickname: "a Daytime Listener",
                icon: "sun.max.fill", colors: [.orange, .pink], hours: Array(12...16)),
        DayPart(name: "Evening", phrase: "in the evening", nickname: "an Evening Listener",
                icon: "sunset.fill", colors: [.pink, .purple], hours: Array(17...21)),
        DayPart(name: "Night", phrase: "at night", nickname: "a Night Owl",
                icon: "moon.stars.fill", colors: [.indigo, .blue], hours: [22, 23, 0, 1, 2, 3, 4]),
    ]
}

private struct TimeOfDayCard: View {
    let hours: [String: Double]

    var body: some View {
        let parts = DayPart.all
        let totals = parts.map { p in p.hours.reduce(0) { $0 + (hours[String($1)] ?? 0) } }
        let sum = max(totals.reduce(0, +), 1)
        let best = totals.indices.max { totals[$0] < totals[$1] } ?? 0
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("You're \(parts[best].nickname)").font(.headline)
                Text("Most of your music plays \(parts[best].phrase).").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 14)
            ForEach(parts.indices, id: \.self) { i in
                CardDivider()
                HStack(spacing: 14) {
                    IconTile(systemImage: parts[i].icon, colors: parts[i].colors)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(parts[i].name).fontWeight(i == best ? .semibold : .regular)
                            Spacer(minLength: 8)
                            Text((totals[i] / sum).formatted(.percent.precision(.fractionLength(0))))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 6)
                            .overlay(alignment: .leading) {
                                GeometryReader { g in
                                    Capsule()
                                        .fill(i == best ? AnyShapeStyle(Color.pulse.gradient) : AnyShapeStyle(Color.pulse.opacity(0.45)))
                                        .frame(width: totals[i] > 0 ? max(6, g.size.width * totals[i] / sum) : 0)
                                }
                            }
                    }
                }
                .padding(.vertical, 12)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
