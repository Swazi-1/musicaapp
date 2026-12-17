import SwiftUI
import UniformTypeIdentifiers

// MARK: - Settings

private enum LibrarySheet: String, Identifiable {
    case songs, favorites, storage
    var id: String { rawValue }
}

/// The gear button. Cards instead of a plain list: your listening on top, then each group of options as one
/// rounded card, with small live previews (crossfade, player color) so every setting shows what it does.
struct SettingsView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @AppStorage("alwaysShuffle") private var alwaysShuffle = false
    @AppStorage("crossfade") private var crossfade = 0.0
    @AppStorage("haptics") private var haptics = true
    @AppStorage("musicHaptics") private var musicHaptics = false
    @AppStorage("coverColor") private var coverColor = true
    @AppStorage("livingBackground") private var living = true
    @State private var storage: Int64?
    @State private var librarySheet: LibrarySheet?

    /// Shown in the "From Cover" preview when nothing is playing.
    private static let samplePurple = Color(hue: 0.74, saturation: 0.55, brightness: 0.4)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    NavigationLink { StatsView() } label: { ListeningCard(stats: player.stats) }
                        .buttonStyle(CardPressStyle())
                        .accessibilityHint("Opens Listening Stats")

                    SettingsGroup("Playback") {
                        SettingsCard {
                            SettingsToggle(icon: "shuffle", colors: [.orange, .pink], title: "Always Shuffle",
                                           subtitle: "Every song you tap plays shuffled", isOn: $alwaysShuffle)
                            if MusicHaptics.supported {
                                CardDivider()
                                SettingsToggle(icon: "iphone.radiowaves.left.and.right", colors: [.pink, .red], title: "Music Haptics",
                                               subtitle: "Feel the beat, also with the screen off", isOn: $musicHaptics)
                            }
                            CardDivider()
                            CrossfadeControl(seconds: $crossfade)
                        }
                    }

                    SettingsGroup("Look and Feel") {
                        SettingsCard {
                            AccentPicker()
                            CardDivider()
                            PlayerLookPicker(coverColor: $coverColor,
                                             sample: player.current == nil ? Self.samplePurple : player.background)
                            // Only From Cover has cover colors to move, so the switch only shows then.
                            if coverColor {
                                CardDivider()
                                SettingsToggle(icon: "sparkles", colors: [.purple, .pink], title: "Living Background",
                                               subtitle: "The cover's colors slowly move behind the player", isOn: $living)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                            CardDivider()
                            SettingsToggle(icon: "hand.tap.fill", colors: [.teal, .blue], title: "Haptics",
                                           subtitle: "Little taps on buttons and swipes", isOn: $haptics)
                        }
                    }

                    SettingsGroup("Backup") {
                        NavigationLink { BackupView() } label: {
                            HStack(spacing: 14) {
                                IconTile(systemImage: "archivebox.fill", colors: [.orange, .yellow])
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Listening Stats Backup").foregroundStyle(.primary)
                                    Text("Export or import your stats").font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22, style: .continuous))
                            .contentShape(.rect)
                        }
                        .buttonStyle(CardPressStyle())
                    }

                    SettingsGroup("Library") {
                        HStack(spacing: 12) {
                            Button { librarySheet = .songs } label: {
                                LibraryStat(icon: "music.note", value: "\(player.tracks.count)",
                                            label: player.tracks.count == 1 ? "Song" : "Songs", chevron: true)
                            }
                            .buttonStyle(CardPressStyle())
                            .accessibilityHint("Shows your top 3 played songs")

                            Button { librarySheet = .favorites } label: {
                                LibraryStat(icon: "star.fill", value: "\(player.favorites.count)",
                                            label: player.favorites.count == 1 ? "Favorite" : "Favorites", chevron: true)
                            }
                            .buttonStyle(CardPressStyle())
                            .accessibilityHint("Shows your favorite songs")

                            Button { librarySheet = .storage } label: {
                                LibraryStat(icon: "internaldrive.fill",
                                            value: storage.map { $0.formatted(.byteCount(style: .file)) } ?? "–",
                                            label: "Storage", chevron: true)
                            }
                            .buttonStyle(CardPressStyle())
                            .accessibilityHint("Shows what is using storage")
                        }
                    }

                    AboutFooter()
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 30)
                .animation(.smooth, value: coverColor)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .sheet(item: $librarySheet) { sheet in
                switch sheet {
                case .songs: TopSongsSheet()
                case .favorites: FavoritesSheet()
                case .storage: StorageSheet()
                }
            }
        }
        .tint(.pulse)
        .onAppear { player.logListening() }
        .task(id: player.tracks) { storage = await player.storageUsed() }
        .onChange(of: alwaysShuffle) { _, on in
            Haptic.select()
            if on, !player.shuffle { player.toggleShuffle() }
        }
        .onChange(of: haptics) { Haptic.select() }
        // A new crossfade length counts for the song that's playing too, not only from the next one.
        .onChange(of: crossfade) { Haptic.select(); player.refreshPlan() }
        .onChange(of: coverColor) { Haptic.select() }
    }
}

// MARK: - Backup

/// Settings → Backup: its own page for saving and bringing back listening stats.
private struct BackupView: View {
    @Environment(Player.self) private var player
    @State private var exporting = false
    @State private var exportDoc: StatsDocument?
    @State private var importing = false
    @State private var readingImport = false
    @State private var pendingImport: ListenStats?
    @State private var importFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                SettingsGroup("Listening Stats", footer: "Export saves your listening stats as a file (Files, iCloud Drive, AirDrop). Import brings them back, on this iPhone or a new one.") {
                HStack(spacing: 12) {
                    Button {
                        player.logListening()
                        exportDoc = StatsDocument(data: player.stats.exported())
                        exporting = true
                    } label: {
                        ActionTile(icon: "square.and.arrow.up", title: "Export Stats", subtitle: "Save a backup file")
                    }
                    .buttonStyle(CardPressStyle())
                    .fileExporter(isPresented: $exporting, document: exportDoc, contentType: .json,
                                  defaultFilename: "Aura Listening Stats \(Date.now.formatted(.iso8601.year().month().day())).json") { r in
                        if case .success = r { Haptic.success() }
                    }

                    Button { importing = true } label: {
                        ActionTile(icon: "square.and.arrow.down", title: "Import Stats", subtitle: "Add to or replace yours")
                    }
                    .buttonStyle(CardPressStyle())
                    .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText]) { r in
                        guard case .success(let url) = r else { return }
                        Task { @MainActor in
                            pendingImport = nil
                            importFailed = false
                            readingImport = true
                            // The file can be in iCloud: read and parse it off the main thread.
                            let parsed = await Task.detached(priority: .userInitiated) { () async -> ListenStats? in
                                let ok = url.startAccessingSecurityScopedResource()
                                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                                guard let data = try? Data(contentsOf: url) else { return nil }
                                return ListenStats.imported(from: data)
                            }.value
                            readingImport = false
                            if let parsed { pendingImport = parsed } else { importFailed = true }
                        }
                    }
                }

                // The review stays right under the two buttons, so it can't be lost while the file picker closes.
                if readingImport {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Reading file…").font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 6)
                } else if let pending = pendingImport {
                    ImportReview(stats: pending) {
                        player.importStats(pending, merge: true)
                        pendingImport = nil
                        Haptic.success()
                    } replace: {
                        player.importStats(pending, merge: false)
                        pendingImport = nil
                        Haptic.success()
                    } cancel: {
                        pendingImport = nil
                    }
                } else if importFailed {
                    Label("That file isn't a listening stats export.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 4)
                }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 30)
            .animation(.smooth, value: pendingImport == nil)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Backup")
        .onAppear { player.logListening() }
    }
}

// MARK: - Building blocks

/// A bold heading over a card or a row of tiles, with optional small print under it.
struct SettingsGroup<Content: View>: View {
    let title: String
    let footer: String?
    let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title3.bold())
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            content
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.horizontal, 16)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22, style: .continuous))
    }
}

/// Lines up with the text, not the icon, like the system's own dividers.
struct CardDivider: View {
    var body: some View { Divider().padding(.leading, 46) }
}

/// A small colored square with a white symbol.
struct IconTile: View {
    let systemImage: String
    let colors: [Color]

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: .rect(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct SettingsToggle: View {
    let icon: String
    let colors: [Color]
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 14) {
                IconTile(systemImage: icon, colors: colors)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        // Apple's green switch: a white switch on a white accent (Dark Mode) would hide its knob.
        .tint(.green)
        .padding(.vertical, 12)
    }
}

/// Cards dip slightly when pressed.
struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

// MARK: - Listening card

/// Lifetime listening, the streak and this week as little bars (today on the right). Opens Listening Stats.
private struct ListeningCard: View {
    let stats: ListenStats

    var body: some View {
        let cal = Calendar.current
        let week: [Double] = (0..<7).map { i in
            let d = cal.date(byAdding: .day, value: i - 6, to: .now) ?? .now
            return stats.days[ListenStats.dayKey(d)] ?? 0
        }
        let top = max(week.max() ?? 0, 60)
        let streak = StatsView.streak(stats)
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Your Listening", systemImage: "waveform")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Text(stats.seconds < 1 ? "Nothing yet" : StatsView.big(stats.seconds))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Label(streak == 1 ? "1 day streak" : "\(streak) day streak", systemImage: "flame.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(0..<7, id: \.self) { i in
                    Capsule()
                        .fill(.white.opacity(i == 6 ? 1 : 0.5))
                        .frame(width: 8, height: CGFloat(max(6, 58 * week[i] / top)))
                }
            }
            .frame(height: 58, alignment: .bottom)
            .accessibilityHidden(true)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white.opacity(0.7))
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(LinearGradient(colors: [.iconTop, .iconBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(alignment: .topTrailing) {
                    Circle().fill(.white.opacity(0.12)).frame(width: 160, height: 160).offset(x: 50, y: -70)
                }
                .clipShape(.rect(cornerRadius: 26, style: .continuous))
        }
        .contentShape(.rect(cornerRadius: 26))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Crossfade

private struct CrossfadeControl: View {
    @Binding var seconds: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                IconTile(systemImage: "wave.3.right", colors: [.cyan, .blue])
                VStack(alignment: .leading, spacing: 2) {
                    Text("Crossfade")
                    Text(seconds < 1 ? "Off: songs play back to back, gapless" : "Each song blends into the next")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(seconds < 1 ? "Gapless" : "\(Int(seconds)) s")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.pulse)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.pulse.opacity(0.15), in: .capsule)
                    .contentTransition(.numericText())
            }
            CrossfadeDiagram(seconds: seconds)
            Slider(value: $seconds, in: 0...12, step: 1) { Text("Crossfade") }
                .tint(.pulse)
        }
        .padding(.vertical, 14)
        .animation(.snappy, value: seconds)
    }
}

/// Two songs on a timeline: the end of the first fades out over the start of the second by the crossfade length.
private struct CrossfadeDiagram: View {
    let seconds: Double
    /// Graphite's grays vanish on the dark card: then the bars use the text color (white in Dark Mode) instead.
    private var outgoing: Color { Theme.shared.accent == .mono ? Color.primary.opacity(0.5) : .iconBottom }
    private var incoming: Color { Theme.shared.accent == .mono ? Color.primary : .iconTop }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let overlap = w * 0.3 * CGFloat(min(max(seconds, 0), 12)) / 12
            let gap: CGFloat = seconds < 1 ? 6 : 0
            let bar = max((w + overlap - gap) / 2, 1)
            let fade = min(overlap / bar, 1)
            ZStack(alignment: .topLeading) {
                Capsule()
                    .fill(LinearGradient(stops: [.init(color: outgoing, location: 0),
                                                 .init(color: outgoing, location: 1 - fade),
                                                 .init(color: outgoing.opacity(0.12), location: 1)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: bar, height: 14)
                Capsule()
                    .fill(LinearGradient(stops: [.init(color: incoming.opacity(0.12), location: 0),
                                                 .init(color: incoming, location: fade),
                                                 .init(color: incoming, location: 1)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: bar, height: 14)
                    .offset(x: bar - overlap + gap, y: 20)
            }
        }
        .frame(height: 34)
        .accessibilityHidden(true)
    }
}

// MARK: - Player color

/// Two mini players side by side: pick the look by tapping it.
/// Settings → Look and Feel → Accent Color: a row of color dots, the picked one ringed.
private struct AccentPicker: View {
    var body: some View {
        let theme = Theme.shared
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                IconTile(systemImage: "swatchpalette.fill", colors: [.iconTop, .iconBottom])
                VStack(alignment: .leading, spacing: 2) {
                    Text("Accent Color")
                    Text(theme.accent.name).font(.footnote).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 0) {
                ForEach(Accent.allCases) { a in
                    let (top, bottom) = a.gradient
                    Button {
                        Haptic.select()
                        withAnimation(.snappy) { theme.accent = a }
                    } label: {
                        Circle()
                            .fill(LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 34, height: 34)
                            .padding(4)
                            .overlay { Circle().strokeBorder(Color.primary, lineWidth: theme.accent == a ? 2.5 : 0) }
                            .frame(maxWidth: .infinity)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(a.name)
                    .accessibilityAddTraits(theme.accent == a ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 12)
    }
}

private struct PlayerLookPicker: View {
    @Binding var coverColor: Bool
    let sample: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                IconTile(systemImage: "paintpalette.fill", colors: [.purple, .indigo])
                VStack(alignment: .leading, spacing: 2) {
                    Text("Player Color")
                    Text("The full player's background").font(.footnote).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 12) {
                option("From Cover", color: sample, selected: coverColor) { coverColor = true }
                option("Plain", color: Color(white: 0.32), selected: !coverColor) { coverColor = false }
            }
        }
        .padding(.vertical, 14)
    }

    private func option(_ title: String, color: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                PlayerPreview(color: color)
                    .frame(height: 104)
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.pulse, lineWidth: selected ? 3 : 0)
                    }
                HStack(spacing: 6) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.pulse : Color.secondary)
                    Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Color.primary)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .animation(.snappy(duration: 0.2), value: selected)
    }
}

/// A tiny drawing of the full player: cover, title, artist and progress bar on the background color.
private struct PlayerPreview: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(LinearGradient(colors: [color, color.mix(with: .black, by: 0.45)], startPoint: .top, endPoint: .bottom))
            .overlay {
                VStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(LinearGradient(colors: [.iconTop, .iconBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 38, height: 38)
                        .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                    Capsule().fill(.white.opacity(0.85)).frame(width: 44, height: 4).padding(.top, 3)
                    Capsule().fill(.white.opacity(0.45)).frame(width: 30, height: 3)
                    Capsule().fill(.white.opacity(0.3)).frame(width: 60, height: 2).padding(.top, 3)
                }
            }
            .animation(.easeInOut(duration: 0.4), value: color)
    }
}

// MARK: - Tiles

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

struct LibraryStat: View {
    let icon: String
    let value: String
    let label: String
    var chevron = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.pulse)
            Text(value)
                .font(.title3.bold().monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            HStack(spacing: 3) {
                Text(label)
                if chevron {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Songs and favorites details

private struct TopSongEntry {
    let track: Track
    let seconds: Double
    let plays: Int
}

/// Settings → Songs: the three songs played the most, ranked like Top Songs.
private struct TopSongsSheet: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss

    private var top: [TopSongEntry] {
        let byName = Dictionary(player.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
        let all = player.stats.songs.compactMap { pair -> TopSongEntry? in
            guard let track = byName[pair.key] else { return nil }
            return TopSongEntry(track: track, seconds: pair.value,
                                plays: player.stats.songPlays[pair.key] ?? 0)
        }
        return Array(all.sorted {
            $0.plays != $1.plays ? $0.plays > $1.plays : $0.seconds > $1.seconds
        }.prefix(3))
    }

    var body: some View {
        // Worked out once per redraw, not again for every row.
        let top = self.top
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if top.isEmpty {
                        ContentUnavailableView("No Plays Yet", systemImage: "chart.bar.fill",
                                               description: Text("Play a few songs and your top 3 show up here."))
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    } else {
                        SettingsGroup("Most Played") {
                            SettingsCard {
                                ForEach(top.indices, id: \.self) { i in
                                    if i > 0 { Divider().padding(.leading, 86) }
                                    let song = top[i]
                                    Button {
                                        Haptic.tap()
                                        player.play(song.track, in: top.map(\.track))
                                        dismiss()
                                    } label: {
                                        TopSongRow(rank: i + 1, song: song)
                                    }
                                    .buttonStyle(CardPressStyle())
                                    .accessibilityHint("Plays this song")
                                }
                            }
                        }
                        Text("A play counts after 30 seconds, or near the end of a shorter song.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 30)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Top Songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .tint(.pulse)
        .presentationDetents([.medium, .large])
        // Count the song that's playing right now before ranking.
        .onAppear { player.logListening() }
    }
}

private struct TopSongRow: View {
    let rank: Int
    let song: TopSongEntry

    var body: some View {
        HStack(spacing: 12) {
            RankNumber(rank)
            ArtworkView(url: song.track.url, size: 44, radius: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(song.track.title).foregroundStyle(Color.primary)
                if !song.track.artist.isEmpty {
                    Text(song.track.artist).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                if song.plays > 0 {
                    Text(song.plays == 1 ? "1 play" : "\(song.plays) plays")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                }
                Text(StatsView.time(song.seconds)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 10)
        .contentShape(.rect)
    }
}

/// Settings → Favorites: every starred song, in library order.
private struct FavoritesSheet: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss

    private var favorites: [Track] { player.tracks.filter { player.isFavorite($0) } }

    var body: some View {
        // Worked out once per redraw, not again for every row.
        let favorites = self.favorites
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if favorites.isEmpty {
                        ContentUnavailableView("No Favorites Yet", systemImage: "star",
                                               description: Text("Tap the star in the player or a song's ⋯ menu."))
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    } else {
                        SettingsGroup("Favorites") {
                            LazyVStack(spacing: 0) {
                                ForEach(favorites.indices, id: \.self) { i in
                                    if i > 0 { Divider().padding(.leading, 56) }
                                    let track = favorites[i]
                                    Button {
                                        Haptic.tap()
                                        player.play(track, in: favorites)
                                        dismiss()
                                    } label: {
                                        FavoriteSongRow(track: track)
                                    }
                                    .buttonStyle(CardPressStyle())
                                    .accessibilityHint("Plays this song")
                                }
                            }
                            .padding(.horizontal, 16)
                            .background(Color(.secondarySystemGroupedBackground),
                                        in: .rect(cornerRadius: 22, style: .continuous))
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 30)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Favorites")
            .navigationBarTitleDisplayMode(.inline)
            .navigationSubtitle(favorites.count == 1 ? "1 song" : "\(favorites.count) songs")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .tint(.pulse)
        .presentationDetents([.medium, .large])
    }
}

private struct FavoriteSongRow: View {
    let track: Track

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: track.url, size: 44, radius: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).foregroundStyle(Color.primary)
                if !track.artist.isEmpty {
                    Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            Image(systemName: "star.fill")
                .font(.subheadline)
                .foregroundStyle(Color.pulse)
        }
        .padding(.vertical, 10)
        .contentShape(.rect)
    }
}

private struct AboutFooter: View {
    var body: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "3.0.6"
        VStack(spacing: 8) {
            Image("AppLogo")
                .resizable()
                .frame(width: 56, height: 56)
                .clipShape(.rect(cornerRadius: 13, style: .continuous))
                .accessibilityHidden(true)
            Text("Aura").font(.headline)
            Text("Version \(version)").font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Storage

private struct StorageEntry: Identifiable {
    let title: String
    let subtitle: String
    let icon: String
    let colors: [Color]
    let barColor: Color
    let bytes: Int64

    var id: String { title }
}

/// Settings → Storage: what Pulse keeps on disk, split by songs, covers, lyrics and small app data.
private struct StorageSheet: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var breakdown: StorageBreakdown?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let b = breakdown {
                        let list = Self.entries(b)
                        StorageHero(total: b.total, summary: Self.summary(b), parts: list)
                        SettingsGroup("Breakdown") {
                            SettingsCard {
                                ForEach(list.indices, id: \.self) { i in
                                    if i > 0 { CardDivider() }
                                    StorageRow(entry: list[i])
                                }
                            }
                        }
                        Text("Covers and lyrics come back by themselves when a song plays. Deleting a song frees its file, cover and lyrics.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    } else {
                        ProgressView("Checking…")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 30)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Storage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .tint(.pulse)
        .task { breakdown = await player.storageBreakdown() }
    }

    private static func summary(_ b: StorageBreakdown) -> String {
        "\(b.songCount == 1 ? "1 song" : "\(b.songCount) songs") plus covers, lyrics and app data"
    }

    private static func entries(_ b: StorageBreakdown) -> [StorageEntry] {
        [
            StorageEntry(title: "Songs", subtitle: b.songCount == 1 ? "1 file" : "\(b.songCount) files",
                         icon: "music.note", colors: [.iconTop, .iconBottom], barColor: .iconTop, bytes: b.songs),
            StorageEntry(title: "Cover Art", subtitle: "Saved covers for the list",
                         icon: "photo.fill", colors: [.orange, .yellow], barColor: .orange, bytes: b.artwork),
            StorageEntry(title: "Lyrics", subtitle: "Timed and plain lyrics, kept offline",
                         icon: "text.quote", colors: [.teal, .blue], barColor: .teal, bytes: b.lyrics),
            StorageEntry(title: "App Data", subtitle: "Queue and song list",
                         icon: "doc.text.fill", colors: [.gray, .secondary], barColor: .gray, bytes: b.data),
        ]
    }
}

private struct StorageRow: View {
    let entry: StorageEntry

    var body: some View {
        HStack(spacing: 14) {
            IconTile(systemImage: entry.icon, colors: entry.colors)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                Text(entry.subtitle).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(entry.bytes.formatted(.byteCount(style: .file)))
                .font(.body.weight(.semibold).monospacedDigit())
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

/// The big total and the little colored bar that shows how the categories compare.
private struct StorageHero: View {
    let total: Int64
    let summary: String
    let parts: [StorageEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Used by Aura", systemImage: "internaldrive.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
            Text(total.formatted(.byteCount(style: .file)))
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            Text(summary)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))
            StorageBar(parts: parts, total: total)
                .padding(.top, 12)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(LinearGradient(colors: [.iconTop, .iconBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(alignment: .topTrailing) {
                    Circle().fill(.white.opacity(0.12)).frame(width: 160, height: 160).offset(x: 50, y: -70)
                }
                .clipShape(.rect(cornerRadius: 26, style: .continuous))
        }
        .accessibilityElement(children: .combine)
    }
}

private struct StorageBar: View {
    let parts: [StorageEntry]
    let total: Int64

    var body: some View {
        GeometryReader { g in
            let shown = parts.filter { $0.bytes > 0 }
            let gap: CGFloat = shown.count > 1 ? 3 : 0
            let free = max(g.size.width - gap * CGFloat(max(shown.count - 1, 0)), 0)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                HStack(spacing: gap) {
                    ForEach(shown) { p in
                        Capsule()
                            .fill(p.barColor)
                            .frame(width: max(3, free * CGFloat(p.bytes) / CGFloat(max(total, 1))))
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }
}

// MARK: - Import review

/// Shown right under the Import button once a stats file is read, so importing never depends on a dialog
/// surviving the file picker's dismissal.
private struct ImportReview: View {
    @Environment(Player.self) private var player
    let stats: ListenStats
    let add: () -> Void
    let replace: () -> Void
    let cancel: () -> Void
    @State private var confirmReplace = false

    /// A backup of these same stats (same start date): Add would count everything twice.
    private var sameStats: Bool { abs(stats.since.timeIntervalSince(player.stats.since)) < 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                IconTile(systemImage: "arrow.down.doc.fill", colors: [.green, .teal])
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ready to Import")
                    Text(sameStats ? "This is a backup of your current stats: adding it would count everything twice."
                                   : "\(StatsView.time(stats.seconds)) of listening · \(stats.plays) plays")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Button("Cancel", action: cancel)
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                Spacer(minLength: 0)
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
                    // Graphite is white in Dark Mode: the label then takes the background color so it stays readable.
                    .foregroundStyle(Theme.shared.accent == .mono ? Color(.systemBackground) : .white)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22, style: .continuous))
    }
}
