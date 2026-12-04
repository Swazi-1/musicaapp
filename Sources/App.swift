import AVFoundation
import AVKit
import Charts
import Combine
import MediaPlayer
import SwiftUI
import UIKit.UIGestureRecognizerSubclass
import UniformTypeIdentifiers

extension Color {
    /// The app icon's purple (#7C3AED), a touch lighter in dark mode so it reads well on black.
    static let pulse = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.58, green: 0.39, blue: 1, alpha: 1)
        : UIColor(red: 124 / 255, green: 58 / 255, blue: 237 / 255, alpha: 1) })
    /// The app icon's gradient, for songs without a cover.
    static let iconPink = Color(red: 1, green: 55 / 255, blue: 95 / 255)
    static let iconPurple = Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255)
}

@main
struct MusicPlayerApp: App {
    @State private var player = Player()
    var body: some Scene {
        WindowGroup { RootView().environment(player).tint(.pulse) }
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
                            // Like Apple Music: swipe left/right to skip, swipe up to open the player.
                            .gesture(DragGesture(minimumDistance: 20).onEnded { v in
                                let dx = v.translation.width, dy = v.translation.height
                                if dy < -40, abs(dy) > abs(dx) {
                                    Haptic.tap()
                                    showNow = true
                                } else if abs(dx) > 60, abs(dx) > abs(dy) {
                                    Haptic.tap()
                                    if dx < 0 { player.next() } else { player.prev(restart: false) }
                                }
                            })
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
            // Full screen like Apple Music: the cover color runs up under the notch.
            .fullScreenCover(isPresented: $showNow) { NowPlayingView(isPresented: $showNow) }
            .modifier(DeleteConfirm(active: !showNow))
            // "Open with" from Files, AirDrop or the share sheet.
            .onOpenURL { url in Task { await player.importFiles([url]) } }
            .onChange(of: phase) { _, p in
                // Pick up songs that arrived while away (an "Open with" that was still copying).
                if p == .active { Task { await player.reload() } }
                if p == .background { player.saveState() }
            }
    }
}

/// One place for all haptics, so the Settings switch turns every one of them off.
@MainActor enum Haptic {
    private static var on: Bool { UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true }
    static func tap(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        if on { UIImpactFeedbackGenerator(style: style).impactOccurred() }
    }
    static func select() { if on { UISelectionFeedbackGenerator().selectionChanged() } }
    static func success() { if on { UINotificationFeedbackGenerator().notificationOccurred(.success) } }
    static func warning() { if on { UINotificationFeedbackGenerator().notificationOccurred(.warning) } }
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
    @State private var showSettings = false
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
                    // White like Apple Music's bar icons; only + keeps the accent color.
                    Button("Settings", systemImage: "gearshape") { showSettings = true }
                        .tint(.primary)
                }
                ToolbarItem {
                    Menu {
                        Group {
                            Picker("Sort By", selection: $sort) {
                                ForEach(SortMode.allCases) { Text($0.rawValue).tag($0) }
                            }
                            // Filled star when on, not just the checkmark.
                            Toggle("Favorites Only", systemImage: favoritesOnly ? "star.fill" : "star", isOn: $favoritesOnly)
                        }
                        .tint(.primary) // white star, like the other menus
                    } label: {
                        Label("Sort and Filter", systemImage: favoritesOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                    }
                    .menuOrder(.fixed)
                    .tint(.primary)
                }
                ToolbarSpacer(.fixed)
                ToolbarItem {
                    Button("Add Songs", systemImage: "plus") { importing = true }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: Player.exts.compactMap { UTType(filenameExtension: $0) }, allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { Task { await player.importFiles(urls) } }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(item: Binding(get: { player.infoTrack }, set: { player.infoTrack = $0 })) { SongStatsView(track: $0) }
            .onChange(of: favoritesOnly) { Haptic.select() }
            .onChange(of: sort) { Haptic.select() }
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
                .foregroundStyle(Color.pulse.gradient)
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
    @State private var confirmReset = false

    var body: some View {
        let s = player.stats
        Group {
            if s.seconds < 1 {
                ContentUnavailableView("No Listening Yet", systemImage: "chart.bar.fill",
                                       description: Text("Play some music and your stats show up here."))
            } else {
                content(s)
            }
        }
        .navigationTitle("Listening Stats")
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
                            Text("Most Listened").font(.caption.weight(.semibold)).foregroundStyle(Color.pulse)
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
                        Button("Reset Stats", role: .destructive) { player.resetStats(); Haptic.warning() }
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

    var body: some View {
        List {
            // Apple Music's Play / Shuffle buttons. They play exactly the songs shown (favorites only, search, sort).
            if !tracks.isEmpty {
                HStack(spacing: 16) {
                    Button { Haptic.tap(.medium); player.playAll(tracks, shuffled: false) } label: { BigButtonLabel(title: "Play", icon: "play.fill") }
                    Button { Haptic.tap(.medium); player.playAll(tracks, shuffled: true) } label: { BigButtonLabel(title: "Shuffle", icon: "shuffle") }
                }
                .buttonStyle(RowPressStyle())
                // Same side margins as the covers below, and Apple Music's gap before the first song.
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 22, trailing: 20))
                .listRowSeparator(.hidden)
            }
            ForEach(tracks) { t in
                TrackRow(track: t, list: tracks)
                    // Apple Music's 56 pt rows: 48 pt cover 20 pt from the edge, ⋯ 34 pt from the other edge.
                    .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 14))
                    .listRowSeparator(t.id == tracks.first?.id ? .hidden : .automatic, edges: .top)
                    .contextMenu { TrackActions(track: t) }
                    .tint(.primary) // white menu icons, like Apple Music
                    // Swipe right = Play Next, like Apple Music. A full swipe triggers it straight away.
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                            player.playNext(t)
                            Haptic.success()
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
        .refreshable {
            // A refresh that ends instantly makes the title and list jump while your finger is still pulling.
            // Keep the spinner up for a moment, like Apple's apps do.
            let start = ContinuousClock.now
            await player.reload()
            try? await Task.sleep(until: start + .seconds(1), clock: .continuous)
        }
    }

    /// Apple Music's: a dark gray capsule with a white icon and title.
    struct BigButtonLabel: View {
        let title: String, icon: String
        var body: some View {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color(.secondarySystemBackground), in: .capsule)
                .contentShape(.capsule)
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
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(track); Haptic.success() }
            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(track); Haptic.success() }
        }
        Section {
            Button(fav ? "Unfavorite" : "Favorite", systemImage: fav ? "star.slash" : "star.fill") {
                player.toggleFavorite(track)
                if fav { Haptic.tap() } else { Haptic.success() }
            }
            Button("Song Stats", systemImage: "chart.bar.xaxis") { player.infoTrack = track }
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
            Button("Delete Song", role: .destructive) { player.delete(t); Haptic.warning() }
        } message: { t in
            Text("“\(t.title)” will be removed from this iPhone.")
        }
    }
}

/// Reads its own player state: only the playing row redraws on play/pause.
struct TrackRow: View {
    @Environment(Player.self) private var player
    let track: Track
    /// The list this row sits in: it's what plays after this song.
    var list: [Track]? = nil

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "star.fill")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .opacity(player.isFavorite(track) ? 1 : 0)
                .frame(width: 12)
            Button { if !MenuGuard.swallowTap() { player.play(track, in: list) } } label: {
                HStack(spacing: 12) {
                    ArtworkView(url: track.url, size: 48, radius: 5)
                        .overlay { if player.current == track { PlayingBadge() } }
                    // Title and artist sit close together, like Apple Music.
                    VStack(alignment: .leading, spacing: 0) {
                        Text(track.title).font(.body.leading(.tight)).foregroundStyle(.primary)
                        if !track.artist.isEmpty { Text(track.artist).font(.subheadline.leading(.tight)).foregroundStyle(.secondary) }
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
            Color.black.opacity(0.4)
            // Bars follow the song's actual loudness, ~12 times a second, only while playing and visible.
            TimelineView(.animation(minimumInterval: 1.0 / 12, paused: !player.isPlaying || covered)) { _ in
                let lv = player.meter()
                // Small and centered like the lock screen's wave: 5 thin bars, bass on the left, treble on the right.
                HStack(spacing: 2) {
                    ForEach(0..<5, id: \.self) { i in
                        Capsule().fill(.white.opacity(0.9)).frame(width: 2, height: 2 + 12 * CGFloat(lv[i]))
                    }
                }
                .frame(height: 14)
                .animation(.easeOut(duration: 0.12), value: lv)
            }
        }
        .clipShape(.rect(cornerRadius: 5))
        .onDisappear { player.stopMeter() }
        .onChange(of: covered) { _, now in if now { player.stopMeter() } }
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
            LinearGradient(colors: [.iconPink, .iconPurple], startPoint: .topLeading, endPoint: .bottomTrailing)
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

enum PlayerPane { case art, lyrics, queue }

/// Full screen like Apple Music: the color fills the whole screen (up under the notch), the grabber sits just below it,
/// and you drag it down from anywhere outside the queue/lyrics list. Lyrics and the queue open inside the player.
struct NowPlayingView: View {
    @Environment(Player.self) private var player
    @Binding var isPresented: Bool
    @AppStorage("coverColor") private var coverColor = true
    @State private var pane = PlayerPane.art
    @State private var showSleep = false
    @State private var drag: CGFloat = 0
    @State private var closing = false
    @GestureState private var dragging = false
    @Namespace private var ns

    private var bg: Color { coverColor ? player.background : Color(white: 0.32) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                Capsule()
                    .fill(.white.opacity(0.4))
                    .frame(width: 38, height: 5)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Close Player")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { close() }
                if pane == .art {
                    Spacer(minLength: 16)
                    cover.padding(.horizontal, 30)
                    Spacer(minLength: 16)
                    titleRow(small: false).padding(.horizontal, 30)
                } else {
                    titleRow(small: true).padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 6)
                }
            }
            .contentShape(.rect)
            .gesture(dismissDrag)

            if pane != .art {
                Group {
                    if pane == .lyrics { LyricsView(text: player.lyrics) } else { QueueList() }
                }
                .frame(maxHeight: .infinity)
                .transition(.opacity)
            }

            VStack(spacing: 0) {
                ScrubBar().padding(.top, pane == .art ? 18 : 6)
                transport.padding(.vertical, pane == .art ? 26 : 12)
                VolumeBar()
                bottomRow.padding(.top, 22).padding(.bottom, 8)
            }
            .padding(.horizontal, 30)
            .contentShape(.rect)
            .gesture(dismissDrag)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background {
            RoundedRectangle(cornerRadius: drag > 0 ? 40 : 0, style: .continuous)
                .fill(LinearGradient(colors: [bg, bg.mix(with: .black, by: 0.45)], startPoint: .top, endPoint: .bottom))
                .animation(.easeInOut(duration: 0.6), value: bg)
                .ignoresSafeArea()
        }
        .offset(y: drag)
        .onChange(of: dragging) { _, now in
            if !now, !closing { withAnimation(.spring(duration: 0.35)) { drag = 0 } }
        }
        .presentationBackground(.clear)
        .background(StatusBarOwner())
        .modifier(DeleteConfirm(active: true))
        .onAppear { drag = 0; closing = false }
        .onChange(of: player.current) { _, now in
            if now == nil { isPresented = false }
        }
    }

    /// Down only. Sliders, buttons and the lists inside keep their own touches.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .updating($dragging) { _, s, _ in s = true }
            .onChanged { v in
                guard !closing else { return }
                if drag > 0 || (v.translation.height > 0 && v.translation.height > abs(v.translation.width)) {
                    drag = max(0, v.translation.height)
                }
            }
            .onEnded { v in
                if drag > 140 || (drag > 20 && v.predictedEndTranslation.height > 450) { close() }
            }
    }

    private func close() {
        closing = true
        withAnimation(.easeOut(duration: 0.25)) { drag = 1100 } completion: {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { isPresented = false }
        }
    }

    private func setPane(_ p: PlayerPane) {
        Haptic.select()
        withAnimation(.spring(duration: 0.4, bounce: 0.15)) { pane = pane == p ? .art : p }
    }

    @ViewBuilder private var artImage: some View {
        if let art = player.art {
            Image(uiImage: art).resizable().scaledToFill()
        } else {
            ArtPlaceholder(symbolSize: pane == .art ? 90 : 22)
        }
    }

    /// Square art that shrinks back when paused, like the system player.
    private var cover: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { artImage }
            .clipShape(.rect(cornerRadius: 12))
            .matchedGeometryEffect(id: "art", in: ns)
            .shadow(color: .black.opacity(0.35), radius: player.isPlaying ? 28 : 10, y: player.isPlaying ? 16 : 6)
            .scaleEffect(player.isPlaying ? 1 : 0.78)
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: player.isPlaying)
    }

    private func titleRow(small: Bool) -> some View {
        HStack(spacing: small ? 12 : 14) {
            if small {
                Color.clear
                    .frame(width: 56, height: 56)
                    .overlay { artImage }
                    .clipShape(.rect(cornerRadius: 6))
                    .matchedGeometryEffect(id: "art", in: ns)
                    .onTapGesture { setPane(pane) }
            }
            VStack(alignment: .leading, spacing: small ? 0 : 2) {
                Text(player.current?.title ?? "").font(small ? .headline : .title3.bold())
                Text(player.current?.artist ?? "").font(small ? .subheadline : .title3).foregroundStyle(.white.opacity(0.6))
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
                Button(fav ? "Unfavorite" : "Favorite", systemImage: fav ? "star.fill" : "star") {
                    if fav { Haptic.tap() } else { Haptic.success() }
                    player.toggleFavorite(t)
                }
                .symbolEffect(.bounce, value: fav)
                // A very soft glow, only while it's a favorite.
                .shadow(color: .white.opacity(fav ? 0.55 : 0), radius: 3)
                .animation(.easeInOut(duration: 0.25), value: fav)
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
                        Button(m == 60 ? "1 Hour" : "\(m) Minutes") { player.setSleepTimer(minutes: m); Haptic.success() }
                    }
                    Button("End of Song") { player.sleepAtEndOfSong(); Haptic.success() }
                    if player.sleepActive {
                        Button("Turn Off Timer", role: .destructive) { player.setSleepTimer(minutes: nil); Haptic.tap() }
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

    /// Sized like Apple Music's (a bit smaller than before).
    private var transport: some View {
        HStack(spacing: 0) {
            Button("Previous", systemImage: "backward.fill") { Haptic.tap(); player.prev() }
                .font(.system(size: 30))
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                Haptic.tap(.medium)
                player.toggle()
            }
            .font(.system(size: 44))
            .contentTransition(.symbolEffect(.replace))
            Button("Next", systemImage: "forward.fill") { Haptic.tap(); player.next() }
                .font(.system(size: 30))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(PressStyle())
    }

    /// Apple Music's row: Lyrics · AirPlay (with the speaker's name) · Queue. Shuffle and repeat live in the queue.
    private var bottomRow: some View {
        HStack(spacing: 0) {
            ToggleIcon(systemImage: pane == .lyrics ? "quote.bubble.fill" : "quote.bubble", on: pane == .lyrics) { setPane(.lyrics) }
                .opacity(player.lyrics == nil && pane != .lyrics ? 0.35 : 1)
                .disabled(player.lyrics == nil && pane != .lyrics)
                .accessibilityLabel("Lyrics")
                .frame(maxWidth: .infinity)
            RouteButton()
                .frame(maxWidth: .infinity)
            ToggleIcon(systemImage: "list.bullet", on: pane == .queue) { setPane(.queue) }
                .accessibilityLabel("Queue")
                .frame(maxWidth: .infinity)
        }
    }
}

/// The full player owns the status bar while it's open. Otherwise closing the AirPlay / Bluetooth list
/// hands it to the song list behind for a moment, and the time, Wi-Fi and battery blink off.
struct StatusBarOwner: UIViewControllerRepresentable {
    final class Probe: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            var top: UIViewController = self
            while let p = top.parent { top = p }
            guard top.presentingViewController != nil, !top.modalPresentationCapturesStatusBarAppearance else { return }
            top.modalPresentationCapturesStatusBarAppearance = true
            top.setNeedsStatusBarAppearanceUpdate()
        }
    }
    func makeUIViewController(context: Context) -> Probe {
        let p = Probe()
        p.view.backgroundColor = .clear
        p.view.isUserInteractionEnabled = false
        return p
    }
    func updateUIViewController(_ vc: Probe, context: Context) {}
}

struct LyricsView: View {
    let text: String?
    var body: some View {
        if let text {
            ScrollView {
                Text(text)
                    .font(.title2.bold())
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 30)
                    .padding(.vertical, 24)
                    .textSelection(.enabled)
            }
            .scrollIndicators(.hidden)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                                         .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        } else {
            ContentUnavailableView("No Lyrics", systemImage: "quote.bubble",
                                   description: Text("This song has no lyrics saved in its file."))
        }
    }
}

/// Where the sound is going (iPhone, AirPods, a Bluetooth speaker…), shown like Apple Music's AirPlay button.
struct AudioRoute: Equatable {
    let icon: String
    let name: String?

    static func current() -> AudioRoute {
        guard let o = AVAudioSession.sharedInstance().currentRoute.outputs.first else { return AudioRoute(icon: "airplay.audio", name: nil) }
        let n = o.portName, l = n.lowercased()
        let icon: String
        switch o.portType {
        case .builtInSpeaker, .builtInReceiver: return AudioRoute(icon: sym("airplay.audio"), name: nil)
        case .headphones: icon = "headphones"
        case .airPlay: icon = "airplay.audio"
        case .carAudio: icon = "car.fill"
        case .HDMI: icon = "tv"
        default:
            icon = l.contains("airpods max") ? "airpods.max" : l.contains("airpods pro") ? "airpods.pro"
                : l.contains("airpods") ? "airpods" : l.contains("beats") ? "beats.headphones" : "hifispeaker.fill"
        }
        return AudioRoute(icon: sym(icon), name: n)
    }

    /// Falls back if a symbol name doesn't exist on this iOS version.
    private static func sym(_ name: String) -> String { UIImage(systemName: name) != nil ? name : "hifispeaker.fill" }
}

struct RouteButton: View {
    @State private var route = AudioRoute.current()
    var body: some View {
        IconCircle(systemImage: route.icon, on: false)
            // The real system picker sits on top, invisible, so a tap opens the AirPlay / Bluetooth list.
            .overlay { RoutePicker() }
            .overlay(alignment: .bottom) {
                if let n = route.name {
                    Text(n)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(maxWidth: 130)
                        .offset(y: 16)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(route.name.map { "Output: \($0)" } ?? "AirPlay")
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { _ in
                route = AudioRoute.current()
            }
    }
}

struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .clear
        v.activeTintColor = .clear
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}

/// The queue inside the player: shuffle and repeat on top, then Playing Next and Up Next.
/// Hold a song's ≡ handle and drag it up or down to play it earlier or later. Built by hand (not List's edit mode)
/// so the song you hold gets a soft see-through highlight and only moves up and down, like Apple Music.
struct QueueList: View {
    @Environment(Player.self) private var player
    @State private var drag: QueueDrag?
    @State private var target = 0
    @State private var geo = QueueScroll()
    @State private var scroll = ScrollPosition(edge: .top)
    @State private var autoScroll: Task<Void, Never>?
    /// Goes false even when the drag is cancelled (player closed, a call), which onEnded doesn't report.
    @GestureState private var holding = false
    static let rowHeight: CGFloat = 56

    var body: some View {
        let up = player.upcoming
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    QueuePill(systemImage: "shuffle", on: player.shuffle) { Haptic.select(); player.toggleShuffle() }
                        .accessibilityLabel("Shuffle")
                    QueuePill(systemImage: player.repeatMode.icon, on: player.repeatMode != .off) { Haptic.select(); player.cycleRepeat() }
                        .accessibilityLabel("Repeat")
                        .accessibilityValue(player.repeatMode == .one ? "One" : player.repeatMode == .all ? "All" : "Off")
                }
                .padding(.leading, 24).padding(.trailing, 14).padding(.vertical, 8)

                if !player.upNext.isEmpty {
                    HStack {
                        QueueHeader(text: "Playing Next")
                        Spacer()
                        Button("Clear") { Haptic.tap(); player.clearQueue() }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(.leading, 24).padding(.trailing, 20).padding(.top, 14).padding(.bottom, 6)
                    ForEach(Array(player.upNext.enumerated()), id: \.offset) { i, t in
                        row(t, index: i, part: .next, count: player.upNext.count) { player.playFromQueue(at: i) }
                    }
                }

                QueueHeader(text: player.shuffle ? "Up Next · Shuffled" : "Up Next")
                    .padding(.leading, 24).padding(.top, 14).padding(.bottom, 6)
                ForEach(Array(up.enumerated()), id: \.offset) { i, t in
                    row(t, index: i, part: .upcoming, count: up.count) { player.jump(to: t) }
                }
            }
            .padding(.bottom, 12)
        }
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: QueueScroll.self) {
            QueueScroll(y: $0.contentOffset.y, view: $0.containerSize.height, content: $0.contentSize.height)
        } action: { _, g in geo = g }
        .scrollDisabled(drag != nil)
        .coordinateSpace(.named("queue"))
        .buttonStyle(RowPressStyle())
        .tint(.white)
        .onChange(of: holding) { _, now in if !now { drop() } }
        // The song changed under your finger: the list moved on, so let go.
        .onChange(of: player.current) { autoScroll?.cancel(); drag = nil }
        .onDisappear { autoScroll?.cancel() }
    }

    private func row(_ t: Track, index i: Int, part: QueuePart, count: Int, play: @escaping () -> Void) -> some View {
        let held = drag?.part == part && drag?.from == i
        let y = offset(part, i)
        let song = Button { Haptic.tap(); play() } label: { QueueRow(track: t) }
            .accessibilityActions {
                if i > 0 { Button("Move Up") { commit(part, from: i, to: i - 1) } }
                if i < count - 1 { Button("Move Down") { commit(part, from: i, to: i + 1) } }
            }
        return HStack(spacing: 0) {
            if part == .next {
                song.contextMenu {
                    Button("Remove from Queue", systemImage: "minus.circle") {
                        Haptic.tap()
                        player.removeFromQueue(IndexSet(integer: i))
                    }
                }
            } else {
                song
            }
            Image(systemName: "line.3.horizontal")
                .font(.body)
                .foregroundStyle(.white.opacity(0.45))
                .frame(width: 44, height: Self.rowHeight)
                .contentShape(.rect)
                .gesture(handleDrag(part, i, count))
                .accessibilityHidden(true)
        }
        .padding(.leading, 24)
        .padding(.trailing, 14)
        .frame(height: Self.rowHeight)
        .background(.white.opacity(held ? 0.14 : 0))
        .shadow(color: .black.opacity(held ? 0.22 : 0), radius: 10, y: 4)
        .offset(y: y)
        // The held song sticks to your finger; the others slide out of its way.
        .animation(held && drag?.dropping != true ? nil : .snappy(duration: 0.22), value: y)
        .zIndex(held ? 1 : 0)
    }

    private func offset(_ part: QueuePart, _ i: Int) -> CGFloat {
        guard let d = drag, d.part == part else { return 0 }
        if i == d.from { return d.moved + geo.y - d.startY }
        if d.from < target, i > d.from, i <= target { return -Self.rowHeight }
        if target < d.from, i >= target, i < d.from { return Self.rowHeight }
        return 0
    }

    private func handleDrag(_ part: QueuePart, _ i: Int, _ count: Int) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("queue"))
            .updating($holding) { _, s, _ in s = true }
            .onChanged { v in
                if drag == nil {
                    drag = QueueDrag(part: part, from: i, startY: geo.y)
                    target = i
                    Haptic.tap()
                    startAutoScroll(count)
                }
                guard var d = drag, d.part == part, d.from == i, !d.dropping else { return }
                d.moved = v.translation.height
                d.finger = v.location.y
                drag = d
                updateTarget(count)
            }
            .onEnded { _ in drop() }
    }

    private func updateTarget(_ count: Int) {
        guard let d = drag, !d.dropping else { return }
        let shift = d.moved + geo.y - d.startY
        let t = min(max(d.from + Int((shift / Self.rowHeight).rounded()), 0), max(count - 1, 0))
        if t != target { target = t; Haptic.select() }
    }

    /// Holding a song near the top or bottom edge scrolls the list, faster the closer you get.
    private func startAutoScroll(_ count: Int) {
        autoScroll?.cancel()
        autoScroll = Task { @MainActor in
            while !Task.isCancelled, let d = drag, !d.dropping {
                let edge: CGFloat = 60
                var step: CGFloat = 0
                if d.finger < edge { step = -(edge - max(d.finger, 0)) / edge * 9 }
                else if d.finger > geo.view - edge { step = (min(d.finger, geo.view) - (geo.view - edge)) / edge * 9 }
                let y = min(max(geo.y + step, 0), max(0, geo.content - geo.view))
                if abs(y - geo.y) > 0.1 {
                    scroll.scrollTo(y: y)
                    geo.y = y
                    updateTarget(count)
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// Lands the song in its gap, then makes the move for real (no jump: everything is already in place).
    private func drop() {
        autoScroll?.cancel()
        guard var d = drag, !d.dropping else { return }
        let to = target
        d.dropping = true
        d.moved = CGFloat(to - d.from) * Self.rowHeight - (geo.y - d.startY)
        withAnimation(.snappy(duration: 0.22)) { drag = d }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(240))
            guard drag?.dropping == true else { return }
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                if to != d.from { commit(d.part, from: d.from, to: to) }
                drag = nil
            }
        }
    }

    private func commit(_ part: QueuePart, from: Int, to: Int) {
        let dest = to > from ? to + 1 : to
        if part == .next { player.moveQueue(IndexSet(integer: from), dest) } else { player.moveUpcoming(IndexSet(integer: from), dest) }
    }
}

enum QueuePart { case next, upcoming }

struct QueueDrag {
    let part: QueuePart
    let from: Int
    /// Scroll position when the drag began: the list can scroll under your finger while you hold.
    let startY: CGFloat
    var moved: CGFloat = 0
    /// Finger height inside the visible list, for scrolling at the edges.
    var finger: CGFloat = 0
    var dropping = false
}

struct QueueScroll: Equatable {
    var y: CGFloat = 0
    var view: CGFloat = 0
    var content: CGFloat = 0
}

struct QueueHeader: View {
    let text: String
    var body: some View {
        Text(text).font(.headline).foregroundStyle(.white.opacity(0.85))
    }
}

/// Apple Music's queue buttons: a capsule that lights up when on.
struct QueuePill: View {
    let systemImage: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(on ? Color.black.opacity(0.8) : .white)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(.white.opacity(on ? 0.85 : 0.14), in: .capsule)
                .contentShape(.capsule)
                .animation(.snappy(duration: 0.2), value: on)
        }
        .buttonStyle(ScaleStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct QueueRow: View {
    let track: Track
    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: track.url, size: 48, radius: 5)
            VStack(alignment: .leading, spacing: 0) {
                Text(track.title).font(.body.leading(.tight)).foregroundStyle(.primary)
                if !track.artist.isEmpty { Text(track.artist).font(.subheadline.leading(.tight)).foregroundStyle(.secondary) }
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
    /// Animate changes that don't come from your finger (volume buttons).
    var glide = false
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
                // Fill and track always get thinner together when you let go (the fill used to snap thin first).
                // Only the fill's length may glide, for volume button presses.
                Rectangle().fill(.white.opacity(live == nil ? 0.7 : 1))
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(width: w * min(max(live ?? value, 0), 1), height: 40)
                            .animation(glide && live == nil ? .easeOut(duration: 0.3) : nil, value: value)
                    }
            }
            // Thin like Apple Music's, fattens while you drag.
            .frame(height: live == nil ? 6 : 11)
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
                .font(.caption2.monospacedDigit().weight(.semibold))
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
/// Smooth like Apple Music: while you drag, the system's own (slightly late) volume reports are ignored so the
/// bar never jumps back under your finger, and button presses make the bar glide instead of snap.
struct VolumeBar: View {
    @State private var volume: Double?
    @State private var dragging = false
    @State private var host = VolumeHost()

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
            SliderBar(value: volume ?? Double(AVAudioSession.sharedInstance().outputVolume), relative: true, label: "Volume", glide: true) { v in
                // A tick when you hit silent or full, like the system slider.
                let old = volume ?? 0.5
                if (v <= 0 && old > 0) || (v >= 1 && old < 1) { Haptic.select() }
                dragging = true
                volume = v
                host.set(Float(v))
            } onEnd: { v in
                volume = v
                host.set(Float(v))
                // Late reports from the drag can still arrive for a moment: keep ignoring them briefly.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    dragging = false
                }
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
            Task { @MainActor in if !dragging { volume = Double(v) } }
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

// MARK: - Settings

/// The gear button. Listening Stats lives here now, plus playback options and stats backup.
struct SettingsView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @AppStorage("alwaysShuffle") private var alwaysShuffle = false
    @AppStorage("crossfade") private var crossfade = 0.0
    @AppStorage("haptics") private var haptics = true
    @AppStorage("coverColor") private var coverColor = true
    @State private var exporting = false
    @State private var exportDoc: StatsDocument?
    @State private var importing = false
    @State private var pendingImport: ListenStats?
    @State private var importFailed = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { StatsView() } label: {
                        Label("Listening Stats", systemImage: "chart.bar.fill")
                    }
                    Button {
                        player.logListening()
                        exportDoc = StatsDocument(data: player.stats.exported())
                        exporting = true
                    } label: { SettingsLabel(title: "Export Stats", icon: "square.and.arrow.up") }
                    .fileExporter(isPresented: $exporting, document: exportDoc, contentType: .json,
                                  defaultFilename: "Pulse Listening Stats \(Date.now.formatted(.iso8601.year().month().day()))") { r in
                        if case .success = r { Haptic.success() }
                    }
                    Button { importing = true } label: { SettingsLabel(title: "Import Stats", icon: "square.and.arrow.down") }
                        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { r in
                            guard case .success(let url) = r else { return }
                            let ok = url.startAccessingSecurityScopedResource()
                            defer { if ok { url.stopAccessingSecurityScopedResource() } }
                            if let data = try? Data(contentsOf: url), let s = ListenStats.imported(from: data) {
                                pendingImport = s
                            } else {
                                importFailed = true
                            }
                        }
                } header: {
                    Text("Listening")
                } footer: {
                    Text("Export saves your stats as a file (Files, iCloud Drive, AirDrop). Import brings them back, on this iPhone or a new one.")
                }

                Section {
                    Toggle(isOn: $alwaysShuffle) { Label("Always Shuffle", systemImage: "shuffle") }
                    // Like Settings → Music → Crossfade: the slider gets its own line with end labels,
                    // so it starts clear of the icon instead of under it.
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("Crossfade", systemImage: "wave.3.right")
                            Spacer()
                            Text(crossfade < 1 ? "Off" : "\(Int(crossfade)) s").foregroundStyle(.secondary).monospacedDigit()
                        }
                        Slider(value: $crossfade, in: 0...12, step: 1) {
                            Text("Crossfade")
                        } minimumValueLabel: {
                            Text("Off").font(.footnote).foregroundStyle(.secondary)
                        } maximumValueLabel: {
                            Text("12 s").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Always Shuffle: every song you tap plays in shuffle, and Pulse opens with shuffle on. Crossfade blends the end of each song into the next; Off plays songs gapless, back to back.")
                }

                Section {
                    Toggle(isOn: $haptics) { Label("Haptics", systemImage: "iphone.radiowaves.left.and.right") }
                    Toggle(isOn: $coverColor) { Label("Player Color from Cover", systemImage: "paintpalette") }
                } header: {
                    Text("Look and Feel")
                } footer: {
                    Text("Turn off Player Color from Cover for a plain gray player.")
                }

                Section {
                    LabeledContent("Songs", value: "\(player.tracks.count)")
                    LabeledContent("Favorites", value: "\(player.favorites.count)")
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                } header: {
                    Text("About")
                }
            }
            .tint(.pulse)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .confirmationDialog("Import Listening Stats?",
                                isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
                                titleVisibility: .visible, presenting: pendingImport) { s in
                Button("Add to My Stats") { player.importStats(s, merge: true); Haptic.success() }
                Button("Replace My Stats", role: .destructive) { player.importStats(s, merge: false); Haptic.success() }
            } message: { s in
                Text("This file has \(StatsView.time(s.seconds)) of listening and \(s.plays) plays.")
            }
            .alert("Can't Import", isPresented: $importFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("That file isn't a Pulse listening stats export.")
            }
        }
        .onAppear { player.logListening() }
        .onChange(of: alwaysShuffle) { _, on in
            Haptic.select()
            if on, !player.shuffle { player.toggleShuffle() }
        }
        .onChange(of: haptics) { Haptic.select() }
        .onChange(of: crossfade) { Haptic.select() }
        .onChange(of: coverColor) { Haptic.select() }
    }
}

/// A Settings action row: accent icon, normal white text, like the system Settings app (not all red).
struct SettingsLabel: View {
    let title: String, icon: String
    var body: some View {
        Label { Text(title).foregroundStyle(Color.primary) } icon: { Image(systemName: icon) }
    }
}

/// The exported stats file.
struct StatsDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

// MARK: - Song stats

/// A song's ⋯ → Song Stats: how much you've listened to it, plus file details.
struct SongStatsView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    let track: Track
    @State private var duration: Double?
    @State private var size: Int?

    var body: some View {
        let s = player.stats
        let key = track.url.lastPathComponent
        let secs = s.songs[key] ?? 0
        let plays = s.songPlays[key] ?? 0
        let ranked = s.songs.sorted { $0.value > $1.value }
        let rank = ranked.firstIndex { $0.key == key }.map { $0 + 1 }
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 8) {
                        ArtworkView(url: track.url, size: 150, radius: 12)
                            .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
                        Text(track.title).font(.title3.bold()).multilineTextAlignment(.center)
                        if !track.artist.isEmpty { Text(track.artist).foregroundStyle(.secondary) }
                        if player.isFavorite(track) {
                            Label("Favorite", systemImage: "star.fill").font(.caption.weight(.semibold)).foregroundStyle(Color.pulse)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section("Listening") {
                    LabeledContent("Plays", value: "\(plays)")
                    LabeledContent("Time Listened", value: secs < 1 ? "None yet" : StatsView.time(secs))
                    if let rank, secs >= 1 { LabeledContent("Rank", value: "#\(rank) of \(ranked.count) songs") }
                    if s.seconds > 0, secs >= 1 {
                        LabeledContent("Share of All Listening", value: (secs / s.seconds).formatted(.percent.precision(.fractionLength(0...1))))
                    }
                    if let d = duration, d > 0, secs >= 1 {
                        LabeledContent("Full Listens", value: (secs / d).formatted(.number.precision(.fractionLength(1))) + "×")
                    }
                    LabeledContent("First Played", value: s.firstPlayed[key].map { $0.formatted(date: .abbreviated, time: .omitted) }
                                   ?? (secs >= 1 ? "Before this update" : "Never"))
                    if let last = s.lastPlayed[key] {
                        LabeledContent("Last Played", value: last.formatted(.relative(presentation: .named)))
                    }
                }
                Section("File") {
                    if track.added != .distantPast {
                        LabeledContent("Added", value: track.added.formatted(date: .abbreviated, time: .omitted))
                    }
                    if let d = duration { LabeledContent("Length", value: Duration.seconds(d).formatted(.time(pattern: .minuteSecond))) }
                    LabeledContent("Format", value: track.url.pathExtension.uppercased())
                    if let size { LabeledContent("Size", value: Int64(size).formatted(.byteCount(style: .file))) }
                    LabeledContent("File Name", value: key)
                }
            }
            .navigationTitle("Song Stats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        // Count the song that's playing right now too.
        .onAppear { player.logListening() }
        .task {
            size = try? track.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            if let t = try? await AVURLAsset(url: track.url).load(.duration), t.seconds.isFinite { duration = t.seconds }
        }
    }
}
