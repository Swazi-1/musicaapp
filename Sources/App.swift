import AVFoundation
import Charts
import Combine
import MediaPlayer
import SwiftUI
import UIKit.UIGestureRecognizerSubclass
import UniformTypeIdentifiers

@main
struct MusicPlayerApp: App {
    @State private var player = Player()
    var body: some Scene {
        WindowGroup { RootView().environment(player).tint(.pink) }
    }
}

/// Reads as little player state as possible, so playing/pausing doesn't redraw the whole app.
/// No tab bar: one songs screen, search under the title, and a floating glass mini player.
struct RootView: View {
    @Environment(Player.self) private var player
    @Environment(\.scenePhase) private var phase
    @State private var showNow = false

    var body: some View {
        let playing = player.current != nil
        NavigationStack {
            LibraryView()
                .environment(\.fullPlayerOpen, showNow)
                // A real bar (not an overlay), like Apple Music: songs blur out behind it under a thin line.
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    if playing {
                        MiniPlayer()
                            .frame(height: 52)
                            .contentShape(.capsule)
                            .onTapGesture { if !MenuGuard.swallowTap() { showNow = true } }
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .padding(.horizontal, 14)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .scrollEdgeEffectStyle(playing ? .hard : .soft, for: .bottom)
        }
        .animation(.snappy, value: playing)
            .background(MenuTouchWatcherInstaller())
            .sheet(isPresented: $showNow) { NowPlayingView() }
            .modifier(DeleteConfirm(active: !showNow))
            // "Open with" from Files, AirDrop or the share sheet.
            .onOpenURL { url in Task { await player.importFiles([url]) } }
            .onChange(of: phase) { _, p in
                // Pick up songs dropped into the app's folder from Files or a computer.
                if p == .active { Task { await player.reload() } }
                if p == .background { player.saveState() }
            }
    }
}

/// iOS lets a tap that closes a menu "fall through" to whatever is under it.
/// A watcher on the window sees every touch as it starts (without blocking it) and notes whether
/// a menu was on screen right then. If so, that touch is the one closing the menu and rows ignore it.
@MainActor enum MenuGuard {
    fileprivate static var touchClosesMenu = false

    /// True if the current tap is the one that closed a menu (so it should do nothing).
    static func swallowTap() -> Bool {
        // One tap only: a VoiceOver or keyboard press afterwards (no new touch) must still work.
        defer { touchClosesMenu = false }
        return touchClosesMenu
    }

    /// Menus (⋯, long press, toolbar) show inside a "ContextMenu" container view near the top of the window.
    fileprivate static func menuOnScreen(in w: UIWindow) -> Bool {
        func isMenu(_ v: UIView) -> Bool { NSStringFromClass(type(of: v)).contains("ContextMenu") }
        for a in w.subviews {
            if isMenu(a) { return true }
            for b in a.subviews {
                if isMenu(b) { return true }
                for c in b.subviews where isMenu(c) { return true }
            }
        }
        return false
    }
}

/// Never recognizes anything and never delays or cancels touches: it only looks at where each one starts.
private final class MenuTouchWatcher: UIGestureRecognizer, UIGestureRecognizerDelegate {
    static func make() -> MenuTouchWatcher {
        let g = MenuTouchWatcher(target: nil, action: nil)
        g.cancelsTouchesInView = false
        g.delaysTouchesBegan = false
        g.delaysTouchesEnded = false
        g.delegate = g
        return g
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let w = view as? UIWindow { MenuGuard.touchClosesMenu = MenuGuard.menuOnScreen(in: w) }
        state = .failed
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Puts the watcher on the app's window once.
private struct MenuTouchWatcherInstaller: UIViewRepresentable {
    final class Hook: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let w = window, !(w.gestureRecognizers ?? []).contains(where: { $0 is MenuTouchWatcher }) else { return }
            w.addGestureRecognizer(MenuTouchWatcher.make())
        }
    }
    func makeUIView(context: Context) -> Hook {
        let h = Hook()
        h.isUserInteractionEnabled = false
        return h
    }
    func updateUIView(_ v: Hook, context: Context) {}
}

// MARK: - Library

struct LibraryView: View {
    @Environment(Player.self) private var player
    @AppStorage("sort") private var sort = SortMode.title
    @AppStorage("favoritesOnly") private var favoritesOnly = false
    @State private var importing = false
    @State private var showStats = false
    @State private var query = ""

    @State private var sortCache = SortCache()

    private var songs: [Track] {
        // Sorted once per library/sort change; filtering afterwards keeps the order, so typing in search stays fast.
        var list = sortCache.sorted(player.tracks, by: sort)
        if favoritesOnly { list = list.filter { player.isFavorite($0) } }
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            // localizedStandardContains ignores case and accents, like the system search.
            list = list.filter { $0.title.localizedStandardContains(q) || $0.artist.localizedStandardContains(q) }
        }
        return list
    }

    private var emptyKind: EmptyKind {
        if player.tracks.isEmpty { return .library }
        return query.trimmingCharacters(in: .whitespaces).isEmpty ? .favorites : .search
    }

    var body: some View {
        let list = songs
        SongList(tracks: list, empty: emptyKind)
            .navigationTitle("Songs")
            .navigationSubtitle(list.isEmpty ? "" : list.count == 1 ? "1 song" : "\(list.count) songs")
            // Pull down to show it, like Mail and Settings.
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Songs, artists")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Listening Stats", systemImage: "info") { showStats = true }
                }
                ToolbarItem {
                    Menu {
                        Group {
                            Picker("Sort By", selection: $sort) {
                                ForEach(SortMode.allCases) { Text($0.rawValue).tag($0) }
                            }
                            Toggle("Favorites Only", systemImage: "star", isOn: $favoritesOnly)
                        }
                        .tint(.primary) // white star, like the other menus
                    } label: {
                        Label("Sort and Filter", systemImage: favoritesOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                    }
                    .menuOrder(.fixed)
                }
                ToolbarSpacer(.fixed)
                ToolbarItem {
                    Button("Add Songs", systemImage: "plus") { importing = true }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: Player.exts.compactMap { UTType(filenameExtension: $0) }, allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { Task { await player.importFiles(urls) } }
            }
            .sheet(isPresented: $showStats) { StatsView() }
    }
}

// MARK: - Listening stats

struct DayBar: Identifiable { let id: Date; let minutes: Double }
private struct TopSong { let track: Track; let seconds: Double; let plays: Int }

/// Last 7 days, like Screen Time. The scale never goes below 10 min (or 2 hr), so the axis always shows clean round numbers.
struct WeekChart: View {
    let week: [DayBar]

    var body: some View {
        let most = week.map(\.minutes).max() ?? 0
        let hours = most >= 120
        let top = hours ? max(2, most / 60) : max(10, most)
        Chart(week) { d in
            BarMark(x: .value("Day", d.id, unit: .day), y: .value("Time", hours ? d.minutes / 60 : d.minutes))
                .foregroundStyle(Color.pink.gradient)
                .cornerRadius(4)
        }
        .chartYScale(domain: 0...top)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine()
                AxisValueLabel { Text(Self.label(v.as(Double.self) ?? 0, hours: hours)) }
            }
        }
    }

    static func label(_ v: Double, hours: Bool) -> String {
        v.formatted(.number.precision(.fractionLength(0...1))) + (hours ? "h" : "m")
    }
}

struct StatsView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false

    var body: some View {
        let s = player.stats
        NavigationStack {
            Group {
                if s.seconds < 1 {
                    ContentUnavailableView("No Listening Yet", systemImage: "chart.bar.fill",
                                           description: Text("Play some music and your stats show up here."))
                } else {
                    content(s)
                }
            }
            .navigationTitle("Listening Stats")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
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
        all.sort { (a: TopSong, b: TopSong) -> Bool in a.seconds > b.seconds }
        let songs: [TopSong] = Array(all.prefix(5))
        var week: [DayBar] = []
        for i in stride(from: 6, through: 0, by: -1) {
            let d = Calendar.current.date(byAdding: .day, value: -i, to: .now) ?? .now
            week.append(DayBar(id: Calendar.current.startOfDay(for: d), minutes: (s.days[ListenStats.dayKey(d)] ?? 0) / 60))
        }
        let weekSeconds: Double = week.reduce(0) { $0 + $1.minutes } * 60
        // Average over the days actually tracked this week (stats younger than 7 days, or just reset).
        let cal = Calendar.current
        let tracked = (cal.dateComponents([.day], from: cal.startOfDay(for: s.since), to: cal.startOfDay(for: .now)).day ?? 6) + 1
        let avgDays = Double(min(7, max(1, tracked)))
        // Best-loved song of an artist, for their picture.
        func cover(_ artist: String) -> URL? {
            player.tracks.filter { ($0.artist.isEmpty ? "Unknown Artist" : $0.artist) == artist }
                .max { (s.songs[$0.url.lastPathComponent] ?? 0) < (s.songs[$1.url.lastPathComponent] ?? 0) }?.url
        }

        return List {
            // Lifetime total + this week, like Screen Time.
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lifetime Listening").font(.subheadline).foregroundStyle(.secondary)
                    Text(Self.big(s.seconds))
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    Text("Since \(s.since.formatted(date: .abbreviated, time: .omitted))")
                        .font(.footnote).foregroundStyle(.secondary)
                    WeekChart(week: week)
                        .frame(height: 150)
                        .padding(.top, 14)
                }
                .padding(.vertical, 6)
            } footer: {
                Text("Daily average this week: \(Self.time(weekSeconds / avgDays))")
            }

            if let top = artists.first {
                Section("Top Artists") {
                    // #1 gets the big spot.
                    HStack(spacing: 14) {
                        ArtworkView(url: cover(top.key), size: 64, radius: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Most Listened").font(.caption.weight(.semibold)).foregroundStyle(.pink)
                            Text(top.key).font(.title3.bold()).lineLimit(1)
                            Text(Self.time(top.value)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    ForEach(1..<artists.count, id: \.self) { i in
                        let a = artists[i]
                        HStack(spacing: 12) {
                            Text("\(i + 1)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 18)
                            ArtworkView(url: cover(a.key), size: 40, radius: 20)
                            Text(a.key).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(Self.time(a.value)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if !songs.isEmpty {
                Section("Top Songs") {
                    ForEach(songs.indices, id: \.self) { i in
                        let e = songs[i]
                        HStack(spacing: 12) {
                            Text("\(i + 1)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 18)
                            ArtworkView(url: e.track.url, size: 44, radius: 6)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(e.track.title)
                                if !e.track.artist.isEmpty { Text(e.track.artist).font(.subheadline).foregroundStyle(.secondary) }
                            }
                            .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(Self.time(e.seconds)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("More") {
                LabeledContent("Plays", value: "\(s.plays)")
                LabeledContent("Different Songs", value: "\(s.songs.count)")
                LabeledContent("Artists", value: "\(s.artists.count)")
                LabeledContent("Day Streak", value: Self.streak(s) == 1 ? "1 day" : "\(Self.streak(s)) days")
                if let best = s.days.values.max() { LabeledContent("Most in One Day", value: Self.time(best)) }
                LabeledContent("Favorites", value: "\(player.favorites.count)")
            }

            Section {
                Button("Reset Listening Stats", role: .destructive) { confirmReset = true }
                    // Pops up from the button itself, not the middle of the screen.
                    .confirmationDialog("Reset Listening Stats?", isPresented: $confirmReset, titleVisibility: .visible) {
                        Button("Reset Stats", role: .destructive) { player.resetStats() }
                    } message: {
                        Text("Your listening time, plays and top lists start over from zero.")
                    }
            }
        }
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

enum EmptyKind { case library, favorites, search }

/// Remembers the last sort so it isn't redone on every redraw (each key typed in search, each sheet opening).
final class SortCache {
    private var source: [Track] = []
    private var mode: SortMode?
    private var result: [Track] = []

    func sorted(_ tracks: [Track], by m: SortMode) -> [Track] {
        if m == mode, tracks == source { return result } // same array storage: instant check
        source = tracks
        mode = m
        switch m {
        case .title:
            result = tracks // the library is already sorted by title
        case .artist:
            result = tracks.sorted {
                let c = $0.artist.localizedStandardCompare($1.artist)
                return c == .orderedSame ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : c == .orderedAscending
            }
        case .recent:
            result = tracks.sorted { $0.added > $1.added }
        }
        return result
    }
}

struct SongList: View {
    @Environment(Player.self) private var player
    let tracks: [Track]
    let empty: EmptyKind
    @State private var queued = 0

    var body: some View {
        List {
            ForEach(tracks) { t in
                TrackRow(track: t)
                    .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 8))
                    .listRowSeparator(t.id == tracks.first?.id ? .hidden : .automatic, edges: .top)
                    .contextMenu { TrackActions(track: t) }
                    .tint(.primary) // white menu icons, like Apple Music
                    // Swipe right = Play Next, like Apple Music. A full swipe triggers it straight away.
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                            player.playNext(t)
                            queued += 1
                        }
                        .tint(Color(red: 0.42, green: 0.47, blue: 0.96))
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash") { player.pendingDelete = t }
                            .tint(.red)
                    }
            }
            // Inside the list (not an overlay) so it moves with pull-to-search and pull-to-refresh.
            if tracks.isEmpty {
                emptyView
                    .frame(maxWidth: .infinity)
                    .padding(.top, 100)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .sensoryFeedback(.success, trigger: queued)
        .refreshable {
            // A refresh that ends instantly makes the title and list jump while your finger is still pulling.
            // Keep the spinner up for a moment, like Apple's apps do.
            let start = ContinuousClock.now
            await player.reload()
            try? await Task.sleep(until: start + .seconds(1), clock: .continuous)
        }
    }

    @ViewBuilder private var emptyView: some View {
        switch empty {
        case .library:
            ContentUnavailableView("No music yet", systemImage: "music.note",
                                   description: Text("Tap + to add songs from Files, or AirDrop them and pick “Open with”."))
        case .favorites:
            ContentUnavailableView("No favorites yet", systemImage: "star",
                                   description: Text("Tap the star in the player, or a song's ⋯ menu, to add it here."))
        case .search:
            ContentUnavailableView.search
        }
    }
}

/// The same actions in the row's ⋯ menu, its long-press menu and the full player's ⋯ menu.
struct TrackActions: View {
    @Environment(Player.self) private var player
    let track: Track

    var body: some View {
        let fav = player.isFavorite(track)
        Section {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(track) }
            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(track) }
        }
        Section {
            Button(fav ? "Unfavorite" : "Favorite", systemImage: fav ? "star.slash" : "star") { player.toggleFavorite(track) }
            ShareLink(item: track.url) { Label("Share Song", systemImage: "square.and.arrow.up") }
        }
        Section { DeleteSongButton(track: track) }
    }
}

/// Menus paint every icon with the tint, so the trash comes pre-colored red to match its red text.
struct DeleteSongButton: View {
    @Environment(Player.self) private var player
    let track: Track
    private static let trash = UIImage(systemName: "trash")?.withTintColor(.systemRed, renderingMode: .alwaysOriginal) ?? UIImage()

    var body: some View {
        Button(role: .destructive) { player.pendingDelete = track } label: {
            Label { Text("Delete from Library") } icon: { Image(uiImage: Self.trash) }
        }
    }
}

/// Every Delete goes through here, because it removes the file for good.
struct DeleteConfirm: ViewModifier {
    @Environment(Player.self) private var player
    let active: Bool

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Delete from Library?",
            isPresented: Binding(get: { active && player.pendingDelete != nil },
                                 set: { if !$0 { player.pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: player.pendingDelete
        ) { t in
            Button("Delete Song", role: .destructive) { player.delete(t) }
        } message: { t in
            Text("“\(t.title)” will be removed from this iPhone.")
        }
    }
}

/// Reads its own player state: only the playing row redraws on play/pause.
struct TrackRow: View {
    @Environment(Player.self) private var player
    let track: Track

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "star.fill")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .opacity(player.isFavorite(track) ? 1 : 0)
                .frame(width: 12)
            Button { if !MenuGuard.swallowTap() { player.play(track) } } label: {
                HStack(spacing: 12) {
                    ArtworkView(url: track.url, size: 50, radius: 6)
                        .overlay { if player.current == track { PlayingBadge() } }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).foregroundStyle(.primary)
                        if !track.artist.isEmpty { Text(track.artist).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(RowPressStyle())
            .accessibilityValue(Text(player.current == track ? "Now Playing" : ""))
            Menu {
                TrackActions(track: track)
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(Color.primary)
                    .frame(width: 40, height: 44)
                    .contentShape(.rect)
            }
            .menuOrder(.fixed)
            .tint(.primary)
        }
    }
}

extension EnvironmentValues {
    /// True while the full player covers the list, so list animations can rest.
    @Entry var fullPlayerOpen = false
}

struct PlayingBadge: View {
    @Environment(Player.self) private var player
    @Environment(\.fullPlayerOpen) private var covered

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
            // Bars follow the song's actual loudness, ~12 times a second, only while playing and visible.
            TimelineView(.animation(minimumInterval: 1.0 / 12, paused: !player.isPlaying || covered)) { _ in
                let lv = player.meter()
                HStack(spacing: 2.5) {
                    ForEach(0..<4, id: \.self) { i in
                        Capsule().fill(.white).frame(width: 3, height: 4 + 18 * CGFloat(lv[i]))
                    }
                }
                .animation(.easeOut(duration: 0.12), value: lv)
            }
        }
        .clipShape(.rect(cornerRadius: 6))
    }
}

struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
    }
}

/// Small cover art that loads lazily and only at the pixel size it's shown at.
struct ArtworkView: View {
    let url: URL?
    let size: CGFloat
    let radius: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var img: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        let px = size * scale
        // Cached art draws on the very first frame (no flash when rows redraw or get reused).
        // .some(nil) = song has no art, nil = still loading.
        // No URL at all (e.g. an artist whose songs were all deleted) = placeholder, not an endless gray tile.
        let art: UIImage?? = url.map { (u: URL) -> UIImage?? in
            Artwork.cached(u, px: px) ?? (loadedURL == u ? .some(img) : nil)
        } ?? .some(nil)
        ZStack {
            switch art {
            case .some(.some(let i)): Image(uiImage: i).resizable().scaledToFill()
            case .some(.none): ArtPlaceholder(symbolSize: size * 0.4)
            case .none: Color.gray.opacity(0.2)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: radius))
        .task(id: url) {
            guard let url, Artwork.cached(url, px: px) == nil else { return }
            let loaded = await Artwork.load(url, px: px)
            guard !Task.isCancelled else { return }
            img = loaded
            loadedURL = url
        }
    }
}

struct ArtPlaceholder: View {
    var symbolSize: CGFloat
    var body: some View {
        ZStack {
            LinearGradient(colors: [.pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "music.note")
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

/// Apple Music's mini player: art, title over artist, play and skip.
struct MiniPlayer: View {
    @Environment(Player.self) private var player

    var body: some View {
        HStack(spacing: 10) {
            ArtworkView(url: player.current?.url, size: 32, radius: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(player.current?.title ?? "").font(.subheadline.weight(.semibold))
                if let a = player.current?.artist, !a.isEmpty {
                    Text(a).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                if !MenuGuard.swallowTap() { player.toggle() }
            }
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 38, height: 44)
            Button("Next", systemImage: "forward.fill") { if !MenuGuard.swallowTap() { player.next() } }
                .frame(width: 38, height: 44)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.title3)
        // Art sits as far from the left edge as the skip icon does from the right (the icons have ~6pt of air in their frames).
        .padding(.leading, 13)
        .padding(.trailing, 7)
    }
}

// MARK: - Full player

struct NowPlayingView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var showQueue = false
    @State private var showSleep = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            cover
            Spacer(minLength: 20)
            titleRow
            ScrubBar().padding(.top, 18)
            transport.padding(.vertical, 26)
            VolumeBar()
            bottomRow.padding(.top, 22).padding(.bottom, 8)
        }
        .padding(.horizontal, 30)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .presentationDragIndicator(.visible)
        .presentationBackground {
            LinearGradient(colors: [player.background, player.background.mix(with: .black, by: 0.45)],
                           startPoint: .top, endPoint: .bottom)
                .animation(.easeInOut(duration: 0.6), value: player.background)
        }
        .sheet(isPresented: $showQueue) { QueueView() }
        .modifier(DeleteConfirm(active: !showQueue))
        .onChange(of: player.current) { _, now in
            if now == nil { dismiss() }
        }
    }

    /// Square art that shrinks back when paused, like the system player.
    private var cover: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let art = player.art {
                    Image(uiImage: art).resizable().scaledToFill()
                } else {
                    ArtPlaceholder(symbolSize: 90)
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .shadow(color: .black.opacity(0.35), radius: player.isPlaying ? 28 : 10, y: player.isPlaying ? 16 : 6)
            .scaleEffect(player.isPlaying ? 1 : 0.78)
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: player.isPlaying)
    }

    private var titleRow: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "").font(.title3.bold())
                Text(player.current?.artist ?? "").font(.title3).foregroundStyle(.white.opacity(0.6))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if player.sleepActive {
                Button("Sleep Timer", systemImage: "moon.zzz.fill") { showSleep = true }
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 28, height: 32)
                    .transition(.scale.combined(with: .opacity))
            }
            if let t = player.current {
                let fav = player.isFavorite(t)
                Button(fav ? "Unfavorite" : "Favorite", systemImage: fav ? "star.fill" : "star") { player.toggleFavorite(t) }
                    .symbolEffect(.bounce, value: fav)
                    .frame(width: 32, height: 32)
                // Only what makes sense for the song that's already playing.
                Menu {
                    Section {
                        ShareLink(item: t.url) { Label("Share Song", systemImage: "square.and.arrow.up") }
                        Button { showSleep = true } label: {
                            Label("Sleep Timer", systemImage: "moon.zzz")
                            if let s = player.sleepStatus { Text(s) }
                        }
                    }
                    Section { DeleteSongButton(track: t) }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.14), in: .circle)
                }
                .menuOrder(.fixed)
                .tint(.primary)
                // Pops up from the ⋯ button, not from the middle of the cover.
                .confirmationDialog("Sleep Timer", isPresented: $showSleep, titleVisibility: .visible) {
                    ForEach([15, 30, 45, 60], id: \.self) { m in
                        Button(m == 60 ? "1 Hour" : "\(m) Minutes") { player.setSleepTimer(minutes: m) }
                    }
                    Button("End of Song") { player.sleepAtEndOfSong() }
                    if player.sleepActive {
                        Button("Turn Off Timer", role: .destructive) { player.setSleepTimer(minutes: nil) }
                    }
                } message: {
                    Text(player.sleepStatus ?? "The music fades out, then pauses.")
                }
            }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .buttonStyle(.plain)
        .animation(.snappy, value: player.sleepActive)
    }

    private var transport: some View {
        HStack(spacing: 0) {
            Button("Previous", systemImage: "backward.fill") { player.prev() }
                .font(.system(size: 34))
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.toggle() }
                .font(.system(size: 50))
                .contentTransition(.symbolEffect(.replace))
            Button("Next", systemImage: "forward.fill") { player.next() }
                .font(.system(size: 34))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(PressStyle())
    }

    private var bottomRow: some View {
        HStack(spacing: 0) {
            ToggleIcon(systemImage: "shuffle", on: player.shuffle) { player.toggleShuffle() }
                .accessibilityLabel("Shuffle")
                .frame(maxWidth: .infinity)
            ToggleIcon(systemImage: "list.bullet", on: false) { showQueue = true }
                .accessibilityLabel("Queue")
                .frame(maxWidth: .infinity)
            ToggleIcon(systemImage: player.repeatMode.icon, on: player.repeatMode != .off) { player.cycleRepeat() }
                .accessibilityLabel("Repeat")
                .accessibilityValue(player.repeatMode == .one ? "One" : player.repeatMode == .all ? "All" : "Off")
                .frame(maxWidth: .infinity)
        }
    }
}

/// Up Next: songs you queued, then the rest of the list in play order.
struct QueueView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let c = player.current {
                    Section("Now Playing") { QueueRow(track: c) }
                }
                if !player.upNext.isEmpty {
                    Section {
                        ForEach(Array(player.upNext.enumerated()), id: \.offset) { i, t in
                            Button { player.playFromQueue(at: i) } label: { QueueRow(track: t) }
                        }
                        .onDelete { player.removeFromQueue($0) }
                        .onMove { player.moveQueue($0, $1) }
                    } header: {
                        HStack {
                            Text("Playing Next")
                            Spacer()
                            Button("Clear") { player.clearQueue() }.font(.subheadline)
                        }
                    }
                }
                Section(player.shuffle ? "Up Next · Shuffled" : "Up Next") {
                    ForEach(player.upcoming) { t in
                        Button { player.jump(to: t) } label: { QueueRow(track: t) }
                    }
                }
            }
            .listStyle(.plain)
            .tint(.primary)
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Shuffle", systemImage: "shuffle") { player.toggleShuffle() }
                        .tint(player.shuffle ? .pink : .primary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct QueueRow: View {
    let track: Track
    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: track.url, size: 40, radius: 5)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).foregroundStyle(.primary)
                if !track.artist.isEmpty { Text(track.artist).font(.subheadline).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }
}

/// Thin bar that grows while you drag it. Absolute: jumps to where you touch.
/// Relative: moves from where it was by how far you drag, so you can grab it anywhere.
struct SliderBar: View {
    let value: Double
    var relative = false
    var label = ""
    let onChange: (Double) -> Void
    var onEnd: (Double) -> Void = { _ in }
    @State private var start: Double?
    @State private var live: Double?
    /// Goes false even when the drag is cancelled (sheet swipe, a call), which onEnded doesn't report.
    @GestureState private var touching = false

    var body: some View {
        GeometryReader { g in
            let w = max(g.size.width, 1)
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.22))
                Rectangle().fill(.white.opacity(live == nil ? 0.7 : 1)).frame(width: w * min(max(live ?? value, 0), 1))
            }
            .frame(height: live == nil ? 7 : 12)
            .clipShape(.capsule)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($touching) { _, s, _ in s = true }
                .onChanged { v in
                    let s = start ?? (relative ? value : v.startLocation.x / w)
                    start = s
                    let n = min(max(s + v.translation.width / w, 0), 1)
                    live = n
                    onChange(n)
                }
                .onEnded { _ in finish() })
        }
        .frame(height: 28)
        .onChange(of: touching) { _, now in if !now { finish() } }
        .animation(.spring(duration: 0.25), value: live == nil)
        // VoiceOver: swipe up/down to move it 5%.
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { dir in
            let n = min(max(value + (dir == .increment ? 0.05 : -0.05), 0), 1)
            onChange(n)
            onEnd(n)
        }
    }

    /// Safe to run twice (onEnded and the cancel check), so onEnd fires once.
    private func finish() {
        if let live { onEnd(live) }
        start = nil
        live = nil
    }
}

/// Song progress. Redraws twice a second at most, and not at all while paused or dragging.
struct ScrubBar: View {
    @Environment(Player.self) private var player
    @State private var scrub: Double?

    var body: some View {
        // Redraw after a seek even while paused (the timeline is stopped then).
        let _ = player.seekCount
        TimelineView(.animation(minimumInterval: 0.5, paused: !player.isPlaying || scrub != nil)) { _ in
            let dur = max(player.duration, 0.01)
            let frac = min(max(scrub ?? player.time / dur, 0), 1)
            VStack(spacing: 4) {
                SliderBar(value: frac, label: "Position", onChange: { scrub = $0 }, onEnd: { player.seek($0 * dur); scrub = nil })
                HStack {
                    Text(fmt(frac * dur))
                    Spacer()
                    Text("-" + fmt(dur - frac * dur))
                }
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    private func fmt(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.isFinite ? t : 0))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Our own bar drives the real system volume through a hidden MPVolumeView,
/// which also keeps the volume pop-up from covering the player.
struct VolumeBar: View {
    @State private var volume: Double?
    @State private var host = VolumeHost()

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
            SliderBar(value: volume ?? Double(AVAudioSession.sharedInstance().outputVolume), relative: true, label: "Volume") { v in
                volume = v
                host.set(Float(v))
            }
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption)
        .foregroundStyle(.white.opacity(0.55))
        .background {
            HiddenVolumeView(host: host)
                .frame(width: 1, height: 1)
                .clipped()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        // Volume changes may arrive on a background thread: hop to main explicitly (a main-only closure would trap).
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { @Sendable v in
            Task { @MainActor in volume = Double(v) }
        }
    }
}

final class VolumeHost {
    weak var view: MPVolumeView?
    func set(_ v: Float) {
        (view?.subviews.first { $0 is UISlider } as? UISlider)?.value = v
    }
}

struct HiddenVolumeView: UIViewRepresentable {
    let host: VolumeHost
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        v.alpha = 0.0001 // effectively invisible, but still counts as on screen
        v.clipsToBounds = true
        v.isUserInteractionEnabled = false
        host.view = v
        return v
    }
    func updateUIView(_ v: MPVolumeView, context: Context) {}
}

/// Round icon: dim when off, white with a soft full-size circle when on.
struct IconCircle: View {
    let systemImage: String
    let on: Bool
    var body: some View {
        Image(systemName: systemImage)
            .font(.title3.weight(.semibold))
            .foregroundStyle(.white.opacity(on ? 1 : 0.6))
            .frame(width: 44, height: 44)
            .background(.white.opacity(on ? 0.2 : 0), in: .circle)
            .contentShape(.circle)
            .animation(.snappy(duration: 0.2), value: on)
    }
}

struct ToggleIcon: View {
    let systemImage: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) { IconCircle(systemImage: systemImage, on: on) }
            .buttonStyle(ScaleStyle())
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct ScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

/// Big plain icon buttons that dip and get a soft circle when pressed.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 80, height: 80)
            .background(.white.opacity(configuration.isPressed ? 0.15 : 0), in: .circle)
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
            .frame(maxWidth: .infinity)
    }
}
