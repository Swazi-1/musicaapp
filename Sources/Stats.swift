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
        // Songs that could use a play: never played yet, or not for two weeks.
        let never = player.tracks.filter { s.songs[$0.url.lastPathComponent] == nil }
        let forgotten = player.tracks.filter { t in
            s.lastPlayed[t.url.lastPathComponent].map { $0.timeIntervalSinceNow < -14 * 86400 } ?? false
        }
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

            SettingsGroup("Achievements", footer: Self.trophyFooter(s)) {
                TrophiesCard(stats: s)
            }

            if let top = artists.first {
                SettingsGroup("Top Artist") {
                    SettingsCard {
                        TopArtistBall(artist: top.key, seconds: top.value, cover: cover(top.key),
                                      songs: player.tracks.filter {
                                          ($0.artist.isEmpty ? "Unknown Artist" : $0.artist) == top.key
                                      }.count)
                    }
                }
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

            SettingsGroup("Rediscover", footer: "▶ shuffles them. Good for songs you forgot you added.") {
                SettingsCard {
                    RediscoverRow(icon: "sparkles", colors: [.teal, .blue], title: "Never Played",
                                  empty: "You've played every song", songs: never)
                    CardDivider()
                    RediscoverRow(icon: "clock.arrow.circlepath", colors: [.orange, .pink], title: "Not Heard in 2 Weeks",
                                  empty: "Nothing waiting", songs: forgotten)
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

    static func days(_ n: Int) -> String { n == 1 ? "1 day" : "\(n) days" }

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

/// A kind of song that could use a play, with a button that shuffles them.
private struct RediscoverRow: View {
    @Environment(Player.self) private var player
    let icon: String
    let colors: [Color]
    let title: String
    let empty: String
    let songs: [Track]

    var body: some View {
        HStack(spacing: 14) {
            IconTile(systemImage: icon, colors: colors)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(songs.isEmpty ? empty : songs.count == 1 ? "1 song" : "\(songs.count) songs")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Shuffle \(title)", systemImage: "play.fill") {
                Haptic.tap(.medium)
                player.playAll(songs, shuffled: true)
            }
            .labelStyle(.iconOnly)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(Color.pulse, in: .circle)
            .buttonStyle(CardPressStyle())
            .disabled(songs.isEmpty)
            .opacity(songs.isEmpty ? 0.35 : 1)
        }
        .padding(.vertical, 12)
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
               icon: "crown.fill", colors: [.iconPink, .iconPurple]),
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
                            .foregroundStyle(unlocked ? Color.pulse : Color.secondary)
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
                    .fill(LinearGradient(colors: [.iconPink, .iconPurple], startPoint: .leading, endPoint: .trailing))
                    .frame(width: g.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 8)
        .animation(.easeOut(duration: 0.45), value: fraction)
        .accessibilityHidden(true)
    }
}

/// The #1 artist as a big circular cover, with a crown on the ring and the hours underneath.
private struct TopArtistBall: View {
    let artist: String
    let seconds: Double
    let cover: URL?
    let songs: Int

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [.iconPink.opacity(0.5), .iconPurple.opacity(0.5)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 186, height: 186)
                    .blur(radius: 30)
                Circle()
                    .fill(LinearGradient(colors: [.iconPink, .iconPurple],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 164, height: 164)
                ArtworkView(url: cover, size: 152, radius: 76)
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 6)
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: "crown.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(LinearGradient(colors: [.yellow, .orange],
                                               startPoint: .topLeading, endPoint: .bottomTrailing), in: .circle)
                    .overlay(Circle().strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 3))
                    .rotationEffect(.degrees(12))
                    .offset(x: -8, y: 10)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 3) {
                Text("Most Listened").font(.caption.weight(.semibold)).foregroundStyle(Color.pulse)
                Text(artist).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.7)
                Text("\(StatsView.time(seconds)) · \(songs == 1 ? "1 song" : "\(songs) songs")")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .accessibilityElement(children: .combine)
    }
}
