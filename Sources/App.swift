import AVFoundation
import AVKit
import Combine
import MediaPlayer
import SwiftUI
import UIKit.UIGestureRecognizerSubclass
import UniformTypeIdentifiers

extension Color {
    /// The app's one accent, Claude Code's orange #D77757 (buttons, highlights, the + button).
    static let pulse = Color(red: 215 / 255, green: 119 / 255, blue: 87 / 255)
    /// The same orange for small text: a little darker in Light Mode, where it's hard to read on white.
    static let pulseText = Color(UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(red: 215 / 255, green: 119 / 255, blue: 87 / 255, alpha: 1)
            : UIColor(red: 176 / 255, green: 78 / 255, blue: 44 / 255, alpha: 1)
    })
    /// Its gradient, the orange down to a deeper one, for songs without a cover, cards and tiles: white text reads on it.
    static let iconTop = pulse
    static let iconBottom = Color(red: 172 / 255, green: 74 / 255, blue: 40 / 255)
}

@main
struct MusicPlayerApp: App {
    @State private var player = Player()

    init() { WrappedTap.shared.listen() }

    var body: some Scene {
        WindowGroup { RootView().environment(player) }
    }
}

/// Reads as little player state as possible, so playing/pausing doesn't redraw the whole app.
/// No tab bar: one songs screen, search under the title, and a floating glass mini player.
struct RootView: View {
    @Environment(Player.self) private var player
    @Environment(\.scenePhase) private var phase
    @State private var showNow = false
    /// While the keyboard is up (searching) the mini player sits a bit higher, so it isn't squeezed against it.
    @State private var keyboard = false
    @State private var monthlyWrapped: WrapPeriod?

    private func showMonthlyWrapped() {
        // Not on top of the full player: then it waits for the next time Pulse comes to the front.
        guard monthlyWrapped == nil, !showNow, let p = MonthlyWrapped.due(player.stats) else { return }
        monthlyWrapped = p
    }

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
                            .padding(.bottom, keyboard ? 12 : 2)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .scrollEdgeEffectStyle(playing ? .hard : .soft, for: .bottom)
        }
        .animation(.snappy, value: playing)
            .background(MenuTouchWatcherInstaller())
            // Full screen like Apple Music: the cover color runs up under the notch.
            .fullScreenCover(isPresented: $showNow) { NowPlayingView(isPresented: $showNow) }
            // Last month's Wrapped, once at the start of a new month (like Spotify).
            .fullScreenCover(item: $monthlyWrapped) { p in WrappedView(initial: p).environment(player) }
            .onAppear {
                // iOS asks once: "Pulse would like to send you notifications" (for the monthly Wrapped).
                MonthlyWrapped.askOnce(player.stats)
                showMonthlyWrapped()
            }
            .modifier(DeleteConfirm(active: !showNow))
            .modifier(ImportAlert(active: !showNow))
            // The Wrapped notification was tapped: that month's recap opens on any day, after whatever is open has closed.
            .onChange(of: WrappedTap.shared.period, initial: true) { _, p in
                guard let p else { return }
                showNow = false
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    WrappedTap.shared.period = nil
                    monthlyWrapped = p
                }
            }
            // "Open with" from Files, AirDrop or the share sheet.
            .onOpenURL { url in Task { await player.importFiles([url]) } }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                withAnimation(.smooth(duration: 0.25)) { keyboard = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                withAnimation(.smooth(duration: 0.25)) { keyboard = false }
            }
            // Read here (not in the App), so picking another accent recolors everything at once.
            .tint(Color.pulse)
            .onChange(of: showNow) { _, open in
                // If Wrapped was held back while the full player was open on the 1st, show it once the player closes.
                if !open { showMonthlyWrapped() }
            }
            .onChange(of: phase) { _, p in
                // Pick up songs that arrived while away (an "Open with" that was still copying).
                if p == .active {
                    player.ensureNowPlayingClaimed()
                    // Songs that arrived while away get their lyrics too.
                    Task { await player.reload() }
                    showMonthlyWrapped()
                }
                if p == .background { player.saveState() }
            }
    }
}

/// One place for all haptics, so the Settings switch turns every one of them off.
@MainActor enum Haptic {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()
    private static var on: Bool { UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true }
    static func tap(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard on else { return }
        switch style {
        case .light: light.impactOccurred()
        case .medium: medium.impactOccurred()
        default: UIImpactFeedbackGenerator(style: style).impactOccurred()
        }
    }
    static func select() { if on { selection.selectionChanged() } }
    static func success() { if on { notification.notificationOccurred(.success) } }
    static func warning() { if on { notification.notificationOccurred(.warning) } }
}

/// iOS lets a tap that closes a menu "fall through" to whatever is under it.
/// A watcher on the window sees every touch as it starts (without blocking it) and notes whether
/// a menu was on screen right then. If so, that touch is the one closing the menu and rows ignore it.
@MainActor enum MenuGuard {
    fileprivate static var touchClosesMenu = false
    fileprivate static var touchTime: ContinuousClock.Instant?

    /// True if the current tap is the one that closed a menu (so it should do nothing).
    static func swallowTap() -> Bool {
        // Expire after 400 ms so tapping a menu item (which never calls swallowTap) can't swallow a later VoiceOver/keyboard press.
        defer { touchClosesMenu = false; touchTime = nil }
        guard touchClosesMenu, let t = touchTime else { return false }
        return ContinuousClock.now - t < .milliseconds(400)
    }

    /// Menus (⋯, long press, toolbar) show inside a "ContextMenu" container view near the top of the window.
    fileprivate static func menuOnScreen(in w: UIWindow) -> Bool {
        // The toolbar ⋯ menu leaves its container behind (hidden or see-through) after it closes,
        // so only a container that's actually showing something counts.
        func shown(_ v: UIView) -> Bool { !v.isHidden && v.alpha > 0.01 && v.layer.opacity > 0.01 }
        func isMenu(_ v: UIView) -> Bool {
            NSStringFromClass(type(of: v)).contains("ContextMenu") && shown(v) && v.subviews.contains(where: shown)
        }
        for a in w.subviews where shown(a) {
            if isMenu(a) { return true }
            for b in a.subviews where shown(b) {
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
        if let w = view as? UIWindow {
            let open = MenuGuard.menuOnScreen(in: w)
            MenuGuard.touchClosesMenu = open
            MenuGuard.touchTime = open ? .now : nil
        }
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
    @Environment(\.fullPlayerOpen) private var fullPlayerOpen
    @AppStorage("sort") private var sort = SortMode.title
    @AppStorage("favoritesOnly") private var favoritesOnly = false
    @State private var importing = false
    @State private var showSettings = false
    @State private var query = ""

    @State private var sortCache = SortCache()
    @State private var searchCache = SearchCache()

    /// Songs to show, and for songs found by their lyrics the matching line (shown instead of the artist).
    private var songs: SearchCache.Found {
        // Sorted once per library/sort change; filtering afterwards keeps the order, so typing in search stays fast.
        let q = query.trimmingCharacters(in: .whitespaces)
        return searchCache.songs(sortCache.sorted(player.tracks, by: sort), library: player.tracks,
                                 favorites: favoritesOnly ? player.favorites : nil, query: q,
                                 lyrics: q.count >= 3 ? LyricsIndex.shared.version : 0)
    }


    private var emptyKind: EmptyKind {
        if player.tracks.isEmpty { return player.libraryLoading || player.importProgress != nil ? .loading : .library }
        return query.trimmingCharacters(in: .whitespaces).isEmpty ? .favorites : .search
    }

    var body: some View {
        let found = songs
        SongList(tracks: found.list, empty: emptyKind, query: player.tracks.isEmpty ? nil : $query, lyricLines: found.lines)
            // Pause the list's live spectrum bars whenever a sheet or the full player covers the list.
            .environment(\.fullPlayerOpen, fullPlayerOpen || showSettings || player.infoTrack != nil)
            // The saved index is read once, the first time you search (one small file): nothing runs at launch.
            .task(id: query.isEmpty) { if !query.isEmpty { await LyricsIndex.shared.load() } }

            .navigationTitle("Songs")
            // Small title in the bar, between ⚙ and the buttons: more room for search and songs.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("Songs").font(.subheadline.weight(.semibold))
                        if let p = player.importProgress {
                            Text(p.text).font(.caption2).foregroundStyle(.secondary).contentTransition(.numericText())
                        } else if !found.list.isEmpty {
                            Text(found.list.count == 1 ? "1 song" : "\(found.list.count) songs")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                    }
                    .padding(.top, 2)
                    .animation(.snappy, value: found.list.count)
                }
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
            .onChange(of: WrappedTap.shared.period) { _, p in
                if p != nil { showSettings = false; player.infoTrack = nil }
            }
            .onChange(of: favoritesOnly) { Haptic.select() }
            .onChange(of: sort) { Haptic.select() }
    }
}

enum EmptyKind { case loading, library, favorites, search }

/// The search field at the top of the song list. A list row (not the bar's search), so it scrolls with the songs;
/// Cancel appears while typing, like Apple Music.
struct LibrarySearchField: View {
    @Binding var text: String
    var dismissTrigger = 0
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Songs, artists", text: $text)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !text.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(Color(.tertiarySystemFill), in: .capsule)
            .contentShape(.capsule)
            .onTapGesture { focused = true }

            if focused {
                Button("Cancel") {
                    text = ""
                    focused = false
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.pulse)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: focused)
        // Picking a result (or Play / Shuffle) puts the keyboard away, without dismissing it on song auto-advance.
        .onChange(of: dismissTrigger) { focused = false }
    }
}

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

/// The shown songs for the last filter and search, kept until one of them changes: opening a sheet, a play/pause or a
/// favorite elsewhere no longer filters and searches the whole library again. Titles and artists are folded (no case,
/// no accents) once per library change, so each key typed is a plain search instead of a locale-aware compare.
final class SearchCache {
    typealias Found = (list: [Track], lines: [URL: String])
    private var library: [Track] = []
    private var folded: [URL: (title: String, artist: String)] = [:]
    private var input: (sorted: [Track], favorites: Set<String>?, query: String, lyrics: Int)?
    private var output: Found = ([], [:])

    @MainActor
    func songs(_ sorted: [Track], library: [Track], favorites: Set<String>?, query q: String, lyrics: Int) -> Found {
        if let i = input, i.query == q, i.lyrics == lyrics, i.favorites == favorites, i.sorted == sorted { return output }
        input = (sorted, favorites, q, lyrics)
        var list = sorted
        if let favorites { list = list.filter { favorites.contains($0.url.lastPathComponent) } }
        guard !q.isEmpty else {
            output = (list, [:])
            return output
        }
        if library != self.library {
            self.library = library
            folded = Dictionary(library.map { ($0.url, ($0.title.searchFolded, $0.artist.searchFolded)) },
                                uniquingKeysWith: { a, _ in a })
        }
        let fq = q.searchFolded
        let words = fq.split(separator: " ").map(String.init)
        // Songs with the exact phrase first, then those with every word in the title or artist ("eminem lose").
        var phrase: [Track] = [], spread: [Track] = []
        for t in list where !words.isEmpty {
            let f = folded[t.url] ?? (t.title.searchFolded, t.artist.searchFolded)
            func has(_ s: String) -> Bool { f.title.range(of: s, options: .literal) != nil || f.artist.range(of: s, options: .literal) != nil }
            if has(fq) { phrase.append(t) } else if words.count > 1, words.allSatisfy(has) { spread.append(t) }
        }
        let byName = phrase + spread
        // Then songs with that line in their lyrics (3+ letters, so a single letter doesn't match everything).
        var lines: [URL: String] = [:]
        if q.count >= 3 {
            let named = Set(byName.map(\.url))
            for t in list where !named.contains(t.url) {
                if let line = LyricsIndex.shared.line(t.url.lastPathComponent, folded: fq) { lines[t.url] = line }
            }
        }
        output = (byName + list.filter { lines[$0.url] != nil }, lines)
        return output
    }
}

struct SongList: View {
    @Environment(Player.self) private var player
    let tracks: [Track]
    let empty: EmptyKind
    /// The search text; the field is the list's first row, so it scrolls away with Play and Shuffle.
    var query: Binding<String>? = nil
    /// Songs found by their lyrics: the matching line.
    var lyricLines: [URL: String] = [:]
    @State private var dismissSearch = 0

    var body: some View {
        let currentID = player.current?.id
        let firstID = tracks.first?.id
        List {
            if let query {
                LibrarySearchField(text: query, dismissTrigger: dismissSearch)
                    .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20))
                    .listRowSeparator(.hidden)
            }
            // Apple Music's Play / Shuffle buttons. They play exactly the songs shown (favorites only, search, sort).
            if !tracks.isEmpty {
                HStack(spacing: 16) {
                    // The tap that closes a song's ⋯ menu must not start playback (same guard as the rows).
                    Button {
                        if !MenuGuard.swallowTap() { dismissSearch &+= 1; Haptic.tap(.medium); player.playAll(tracks, shuffled: false) }
                    } label: { BigButtonLabel(title: "Play", icon: "play.fill") }
                    Button {
                        if !MenuGuard.swallowTap() { dismissSearch &+= 1; Haptic.tap(.medium); player.playAll(tracks, shuffled: true) }
                    } label: { BigButtonLabel(title: "Shuffle", icon: "shuffle") }
                }
                .buttonStyle(RowPressStyle())
                // Same side margins as the covers below, and Apple Music's gap before the first song.
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 22, trailing: 20))
                .listRowSeparator(.hidden)
            }
            ForEach(tracks) { t in
                TrackRow(track: t, playing: t.id == currentID, favorite: player.isFavorite(t), lyricLine: lyricLines[t.url]) {
                    dismissSearch &+= 1
                    player.play(t, in: tracks)
                }
                    // Apple Music's 56 pt rows: 48 pt cover 20 pt from the edge, ⋯ 34 pt from the other edge.
                    .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 14))
                    .listRowSeparator(t.id == firstID ? .hidden : .automatic, edges: .top)
                    .contextMenu { TrackActions(track: t) }
                    .tint(.primary) // white menu icons, like Apple Music
                    // Swipe right = Add to Queue, like Apple Music. A full swipe triggers it straight away.
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") {
                            player.addToQueue(t)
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
        // Scrolling the songs closes the keyboard, like Apple Music.
        .scrollDismissesKeyboard(.immediately)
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
        case .loading:
            ProgressView(player.importProgress?.text ?? "Loading songs…")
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

/// Files an import had to skip and songs that couldn't be deleted, so nothing goes wrong without a word.
/// Shown by whichever screen is in front.
struct ImportAlert: ViewModifier {
    @Environment(Player.self) private var player
    let active: Bool

    func body(content: Content) -> some View {
        content.alert("Not Everything Was Added", isPresented: Binding(get: { active && player.importNotice != nil },
                                                                       set: { if !$0 { player.importNotice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.importNotice ?? "")
        }
        .alert("Couldn't Delete Song", isPresented: Binding(get: { active && player.deleteNotice != nil },
                                                            set: { if !$0 { player.deleteNotice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.deleteNotice ?? "")
        }
    }
}

/// Reads its own player state: only the playing row redraws on play/pause.
struct TrackRow: View {
    let track: Track
    /// Passed in (not read from the player here), so a song change redraws only the old and new playing rows.
    var playing = false
    var favorite = false
    /// Found by its lyrics: this line shows instead of the artist.
    var lyricLine: String? = nil
    let onPlay: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "star.fill")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .opacity(favorite ? 1 : 0)
                .frame(width: 12)
            Button { if !MenuGuard.swallowTap() { onPlay() } } label: {
                HStack(spacing: 12) {
                    ArtworkView(url: track.url, size: 48, radius: 5)
                        .overlay { if playing { PlayingBadge() } }
                    // Title and artist sit close together, like Apple Music.
                    VStack(alignment: .leading, spacing: 0) {
                        Text(track.title).font(.body.leading(.tight)).foregroundStyle(.primary)
                        if let lyricLine {
                            Label(lyricLine, systemImage: "quote.bubble")
                                .labelStyle(LyricMatchLabel())
                                .font(.subheadline.leading(.tight))
                                .foregroundStyle(.secondary)
                        } else if !track.artist.isEmpty {
                            Text(track.artist).font(.subheadline.leading(.tight)).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(RowPressStyle())
            .accessibilityValue(Text(playing ? "Now Playing" : ""))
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
                WaveShape(lv)
                    .fill(.white.opacity(0.92))
                    .frame(width: 25, height: 18)
                    .animation(.smooth(duration: 0.18), value: lv)
            }
        }
        .clipShape(.rect(cornerRadius: 5))
        .onDisappear { player.stopMeter() }
        .onChange(of: covered) { _, now in if now { player.stopMeter() } }
    }
}

/// The lock screen's wave: 7 thin bars, bass on the left to treble on the right, growing up and down from the center.
/// A band with nothing in it is a dot (paused: all dots). One shape, so each frame redraws one small path instead of
/// laying out 7 views in the list.
private struct WaveShape: Shape {
    struct Levels: VectorArithmetic {
        var v = SIMD8<Double>()
        static var zero: Levels { Levels() }
        static func + (a: Levels, b: Levels) -> Levels { Levels(v: a.v + b.v) }
        static func - (a: Levels, b: Levels) -> Levels { Levels(v: a.v - b.v) }
        mutating func scale(by k: Double) { v *= k }
        var magnitudeSquared: Double { (v * v).sum() }
    }

    var animatableData = Levels()

    init(_ levels: [Float]) { for i in 0..<min(7, levels.count) { animatableData.v[i] = Double(levels[i]) } }

    func path(in r: CGRect) -> Path {
        var p = Path()
        for i in 0..<7 {
            let h = max(2, 2 + 15 * animatableData.v[i])
            p.addRoundedRect(in: CGRect(x: r.midX - 12.25 + 3.75 * Double(i), y: r.midY - h / 2, width: 2, height: h),
                             cornerSize: CGSize(width: 1, height: 1))
        }
        return p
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
    @State private var reload = 0

    private struct LoadID: Equatable {
        let url: URL?
        let reload: Int
    }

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
        .task(id: LoadID(url: url, reload: reload)) {
            guard let url else { return }
            // Keep our own reference even on an NSCache hit so >diskMaxPx covers don't turn gray if evicted while visible.
            if let hit = Artwork.cached(url, px: px) {
                img = hit
                loadedURL = url
                return
            }
            let loaded = await Artwork.load(url, px: px)
            guard !Task.isCancelled else { return }
            img = loaded
            loadedURL = url
        }
        // A replaced file keeps its URL, so `.task(id:)` alone would keep showing the old cover. Forget posts the
        // URLs it cleared; drop this row's copy and let the task decode the new art.
        .onReceive(NotificationCenter.default.publisher(for: Artwork.cacheCleared)) { note in
            guard let cleared = note.object as? Set<URL>, let url, cleared.contains(url) else { return }
            img = nil
            loadedURL = nil
            reload &+= 1
        }
    }
}

/// Rounded corners that follow the cover's size (6 pt small, 12 pt big), so they change smoothly as it moves.
struct ArtShape: Shape {
    func path(in r: CGRect) -> Path {
        Path(roundedRect: r, cornerRadius: min(12, max(6, r.width * 0.036)), style: .continuous)
    }
}

struct ArtPlaceholder: View {
    var symbolSize: CGFloat
    var body: some View {
        ZStack {
            LinearGradient(colors: [.iconTop, .iconBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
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
    @AppStorage("livingBackground") private var living = true
    @State private var pane = PlayerPane.art
    /// The song whose lyrics are being chosen (⋯ → Choose Lyrics).
    @State private var choosingLyrics: Track?
    @State private var drag: CGFloat = 0
    @State private var closing = false
    /// The cover's sideways slide while you swipe it to skip.
    @State private var coverShift: CGFloat = 0
    @State private var skipping = false
    /// Counts taps on the star: it bounces for those, not when the next song happens to be a favorite.
    @State private var starTaps = 0
    /// A drag picks its direction once: sideways skips (on the cover area), down closes.
    @State private var dragAxis: Axis?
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
                    coverSlot.padding(.horizontal, 30)
                    Spacer(minLength: 16)
                    titleRow(small: false).padding(.horizontal, 30)
                } else {
                    titleRow(small: true).padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 6)
                }
            }
            // The one cover, gliding between the big spot and the small one (never two covers cross-fading).
            .overlay(alignment: .topLeading) { movingCover }
            .contentShape(.rect)
            .gesture(dismissDrag(cover: true))

            if pane != .art {
                Group {
                    if pane == .lyrics {
                        LyricsView(lyrics: player.lyrics, loading: player.lyricsLoading)
                            .id(player.lyrics?.key ?? "none")
                    } else {
                        QueueList()
                    }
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
            .gesture(dismissDrag(cover: false))
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background {
            Group {
                if coverColor, living {
                    LivingBackground()
                } else {
                    LinearGradient(colors: [bg, bg.mix(with: .black, by: 0.45)], startPoint: .top, endPoint: .bottom)
                        .animation(.easeInOut(duration: 0.6), value: bg)
                }
            }
            .clipShape(.rect(cornerRadius: drag > 0 ? 40 : 0, style: .continuous))
            .ignoresSafeArea()
        }
        .offset(y: drag)
        .onChange(of: dragging) { _, now in
            guard !now, !closing else { return }
            dragAxis = nil
            withAnimation(.spring(duration: 0.35)) {
                drag = 0
                if !skipping { coverShift = 0 }
            }
        }
        .presentationBackground(.clear)
        .sheet(item: $choosingLyrics) { LyricsChooser(track: $0) }
        .background(StatusBarOwner())
        .modifier(DeleteConfirm(active: true))
        .modifier(ImportAlert(active: true))
        .onAppear { drag = 0; closing = false }
        .onChange(of: player.current) { _, now in
            if now == nil { isPresented = false }
        }
        // Like Apple Music: a song without lyrics goes back to the cover instead of showing "No Lyrics".
        .onChange(of: player.lyrics == nil && !player.lyricsLoading) { _, none in
            if none, pane == .lyrics, player.current != nil {
                withAnimation(.spring(duration: 0.4, bounce: 0.15)) { pane = .art }
            }
        }
    }

    /// Down closes. Sideways on the cover area skips, like Apple Music (only while the big cover shows).
    /// Sliders, buttons and the lists inside keep their own touches.
    private func dismissDrag(cover: Bool) -> some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .updating($dragging) { _, s, _ in s = true }
            .onChanged { v in
                guard !closing, !skipping else { return }
                if dragAxis == nil {
                    dragAxis = abs(v.translation.width) > abs(v.translation.height) ? .horizontal : .vertical
                }
                if dragAxis == .horizontal {
                    if cover, pane == .art { coverShift = v.translation.width }
                } else if drag > 0 || v.translation.height > 0 {
                    drag = max(0, v.translation.height)
                }
            }
            .onEnded { v in
                let axis = dragAxis
                dragAxis = nil
                if axis == .horizontal {
                    if cover, pane == .art { endCoverSwipe(v) }
                } else if drag > 140 || (drag > 20 && v.predictedEndTranslation.height > 450) {
                    close()
                }
            }
    }

    /// Far or fast enough: the cover flies out, the song changes and the new cover slides in from the other side.
    private func endCoverSwipe(_ v: DragGesture.Value) {
        let dx = v.translation.width, fling = v.predictedEndTranslation.width
        guard abs(dx) > 90 || (abs(fling) > 300 && (fling < 0) == (dx < 0)) else {
            withAnimation(.spring(duration: 0.35)) { coverShift = 0 }
            return
        }
        let forward = dx < 0
        let out: CGFloat = forward ? -520 : 520
        skipping = true
        Haptic.tap()
        withAnimation(.easeIn(duration: 0.16)) { coverShift = out } completion: {
            if forward { player.next() } else { player.prev(restart: false) }
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { coverShift = -out }
            withAnimation(.spring(duration: 0.42, bounce: 0.12)) { coverShift = 0 } completion: { skipping = false }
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
    /// Where the big cover goes: an empty square, a bit smaller while paused (as real layout, not a scale effect, so the
    /// move to the small cover starts from the size you actually see).
    private var coverSlot: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                GeometryReader { g in
                    Color.clear
                        .matchedGeometryEffect(id: "bigArt", in: ns)
                        .padding(player.isPlaying ? 0 : g.size.width * 0.11)
                }
            }
    }

    /// One cover view that follows whichever spot is showing (big, or small next to the title). The spots are empty, so
    /// when they swap only this moves: no second copy fading in or out, which flickered as it reached the small size.
    private var movingCover: some View {
        let big = pane == .art
        return artImage
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(ArtShape())
            // Hardware-composited shadow instead of a full-size offscreen blur pass on every animation frame.
            .shadow(color: .black.opacity(big ? 0.35 : 0),
                    radius: big ? (player.isPlaying ? 24 : 10) : 0,
                    y: big ? (player.isPlaying ? 14 : 6) : 0)
            .matchedGeometryEffect(id: big ? "bigArt" : "smallArt", in: ns, isSource: false)
            .offset(x: coverShift)
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: player.isPlaying)
            .onTapGesture { if !big, !MenuGuard.swallowTap() { setPane(pane) } }
    }

    private func titleRow(small: Bool) -> some View {
        HStack(spacing: small ? 12 : 14) {
            if small {
                // Only the spot: the cover itself is movingCover.
                Color.clear
                    .frame(width: 56, height: 56)
                    .matchedGeometryEffect(id: "smallArt", in: ns)
            }
            VStack(alignment: .leading, spacing: small ? 0 : 2) {
                MarqueeText(text: player.current?.title ?? "", font: small ? .headline : .title3.bold())
                MarqueeText(text: player.current?.artist ?? "", font: small ? .subheadline : .title3)
                    .foregroundStyle(.white.opacity(0.6))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if let t = player.current {
                let fav = player.isFavorite(t)
                Button(fav ? "Unfavorite" : "Favorite", systemImage: fav ? "star.fill" : "star") {
                    if MenuGuard.swallowTap() { return }
                    if fav { Haptic.tap() } else { Haptic.success() }
                    starTaps += 1
                    player.toggleFavorite(t)
                }
                .symbolEffect(.bounce, value: starTaps)
                // A very soft glow, only while it's a favorite.
                .shadow(color: .white.opacity(fav ? 0.55 : 0), radius: 3)
                .animation(.easeInOut(duration: 0.25), value: fav)
                .frame(width: 32, height: 32)
                // Only what makes sense for the song that's already playing.
                Menu {
                    Section {
                        ShareLink(item: t.url) { Label("Share Song", systemImage: "square.and.arrow.up") }
                        // Wrong lyrics (another version, a verse in another language): pick the right ones.
                        Button("Choose Lyrics", systemImage: "quote.bubble") { choosingLyrics = t }
                    }
                    Section { DeleteSongButton(track: t) }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.14), in: .circle)
                }
                .menuOrder(.fixed)
                .tint(.primary)
            }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .buttonStyle(.plain)
    }

    /// Sized like Apple Music's (a bit smaller than before).
    private var transport: some View {
        HStack(spacing: 0) {
            Button("Previous", systemImage: "backward.fill") { if !MenuGuard.swallowTap() { Haptic.tap(); player.prev() } }
                .font(.system(size: 30))
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                if MenuGuard.swallowTap() { return }
                Haptic.tap(.medium)
                player.toggle()
            }
            .font(.system(size: 44))
            .contentTransition(.symbolEffect(.replace))
            Button("Next", systemImage: "forward.fill") { if !MenuGuard.swallowTap() { Haptic.tap(); player.next() } }
                .font(.system(size: 30))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(PressStyle())
    }

    /// Apple Music's row: Lyrics · AirPlay (with the speaker's name) · Queue. Shuffle and repeat live in the queue.
    private var bottomRow: some View {
        HStack(spacing: 0) {
            ToggleIcon(systemImage: pane == .lyrics ? "quote.bubble.fill" : "quote.bubble", on: pane == .lyrics) {
                if !MenuGuard.swallowTap() { setPane(.lyrics) }
            }
                .opacity(player.lyrics == nil && !player.lyricsLoading && pane != .lyrics ? 0.35 : 1)
                .disabled(player.lyrics == nil && !player.lyricsLoading && pane != .lyrics)
                .accessibilityLabel("Lyrics")
                .frame(maxWidth: .infinity)
            RouteButton()
                .frame(maxWidth: .infinity)
            ToggleIcon(systemImage: "list.bullet", on: pane == .queue) {
                if !MenuGuard.swallowTap() { setPane(.queue) }
            }
                .accessibilityLabel("Queue")
                .frame(maxWidth: .infinity)
        }
    }
}

/// The player's living background: the cover's colors (3×3, each where it sits on the cover) in a mesh that slowly drifts.
/// The drift follows the song's play position, so it stands still while paused (no timer then), carries on exactly
/// where it stopped, and a new song fades over to its own colors.
struct LivingBackground: View {
    @Environment(Player.self) private var player
    @Environment(\.scenePhase) private var phase

    var body: some View {
        // A slow drift of soft colors (about a point per frame): 12 fps looks the same as 20. Each frame also redraws the
        // blurs and shadows on top of it, so this is the full player's biggest battery saver.
        TimelineView(.animation(minimumInterval: 1.0 / 12, paused: !player.isPlaying || phase != .active)) { _ in
            MeshGradient(width: 3, height: 3, points: Self.points(player.time), colors: player.palette, smoothsColors: true)
        }
        .animation(.easeInOut(duration: 0.9), value: player.palette)
        // Darker towards the controls, so white text and the bars stay readable on any cover.
        .overlay(LinearGradient(colors: [.clear, .black.opacity(0.4)], startPoint: .top, endPoint: .bottom))
    }

    /// Corners stay put, the edge points slide along their side and the middle one wanders: slow, never repeating quickly.
    private static func points(_ t: TimeInterval) -> [SIMD2<Float>] {
        func w(_ speed: Double, _ phase: Double, _ amp: Double = 0.14) -> Float { Float(sin(t * speed + phase) * amp) }
        return [
            [0, 0], [0.5 + w(0.21, 0), 0], [1, 0],
            [0, 0.5 + w(0.17, 1)], [0.5 + w(0.13, 2, 0.2), 0.5 + w(0.19, 3, 0.2)], [1, 0.5 + w(0.23, 4)],
            [0, 1], [0.5 + w(0.15, 5), 1], [1, 1],
        ]
    }
}

/// A line that slides along when it's too long to fit, like Apple Music's player: waits, glides through once with a
/// copy following, waits again. Short text just sits still (no timer at all then).
struct MarqueeText: View {
    @Environment(\.scenePhase) private var phase
    let text: String
    let font: Font
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    private let gap: CGFloat = 40

    private struct Run: Hashable { let text: String; let over: Bool; let width: CGFloat; let active: Bool }

    var body: some View {
        let over = boxWidth > 0 && textWidth > boxWidth + 1
        Text(text)
            .font(font)
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .overlay(alignment: .leading) {
                HStack(spacing: gap) {
                    Text(text)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                    if over { Text(text).accessibilityHidden(true) }
                }
                .font(font)
                .lineLimit(1)
                .fixedSize()
                .offset(x: offset)
            }
            // Soft edges only while it slides, so the text never looks cut by a hard line.
            .mask {
                LinearGradient(stops: [.init(color: over && offset < 0 ? .clear : .black, location: 0),
                                       .init(color: .black, location: over ? 0.05 : 0),
                                       .init(color: .black, location: over ? 0.92 : 1),
                                       .init(color: over ? .clear : .black, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .task(id: Run(text: text, over: over, width: textWidth, active: phase == .active)) {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { offset = 0 }
                guard over, phase == .active else { return }
                let dist = textWidth + gap
                let dur = Double(dist / 32)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2.5))
                    guard !Task.isCancelled else { return }
                    withAnimation(.linear(duration: dur)) { offset = -dist }
                    try? await Task.sleep(for: .seconds(dur))
                    guard !Task.isCancelled else { return }
                    // The copy now sits exactly where the text started: jump back without a visible move.
                    withTransaction(t) { offset = 0 }
                }
            }
    }
}

/// The full player owns the status bar while it's open. Otherwise closing the AirPlay / Bluetooth list
/// hands it to the song list behind for a moment, and the time, Wi-Fi and battery blink off.
struct StatusBarOwner: UIViewControllerRepresentable {
    final class Probe: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            claim()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            claim()
        }

        private func claim() {
            var top: UIViewController = self
            while let p = top.parent { top = p }
            guard top.presentingViewController != nil else { return }
            // The player is always dark, so it's dark for UIKit too: white status bar text (and dark menus/dialogs)
            // even with the phone in Light Mode, where the clock and battery used to be black on the dark player.
            if top.overrideUserInterfaceStyle != .dark { top.overrideUserInterfaceStyle = .dark }
            if !top.modalPresentationCapturesStatusBarAppearance { top.modalPresentationCapturesStatusBarAppearance = true }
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
                        // A long name ("…'s AirPods Pro") gets "…" instead of running over the buttons next to it.
                        .frame(width: 130)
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
    @AppStorage("coverColor") private var coverColor = true
    @State private var drag: QueueDrag?
    @State private var target = 0
    /// Live scroll metrics kept outside SwiftUI state so normal scrolling doesn't rebuild all 200 rows every frame.
    @State private var scrollBox = QueueScrollBox()
    @State private var scrolled = false
    /// Synced with scroll offset only while actively dragging a row.
    @State private var dragScrollY: CGFloat = 0
    @State private var scroll = ScrollPosition(edge: .top)
    @State private var autoScroll: Task<Void, Never>?
    /// Goes false even when the drag is cancelled (player closed, a call), which onEnded doesn't report.
    @GestureState private var holding = false
    /// The song changed mid-drag and the drag was dropped: ignore that finger until it lifts.
    @State private var dragCancelled = false
    static let rowHeight: CGFloat = 56

    var body: some View {
        let up = player.upcoming
        let upTotal = player.upcomingTotalCount
        // Repeat All with ≤ 100 songs appends the wrapped current anchor at the end; exclude it from drag bounds.
        let upDraggable = player.repeatMode == .one ? 0
            : (player.upcomingEndsWithWrappedAnchor ? max(0, up.count - 1) : up.count)
        // A plain VStack keeps the held row alive during auto-scroll, but VStack renders every child eagerly.
        // Cap each section so a very long queue can't create hundreds of rows just to show the top of the list.
        let next = Array(player.upNext.prefix(100))
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    QueuePill(systemImage: "shuffle", on: player.shuffle) {
                        if !MenuGuard.swallowTap() { Haptic.select(); player.toggleShuffle() }
                    }
                        .accessibilityLabel("Shuffle")
                    QueuePill(systemImage: player.repeatMode.icon, on: player.repeatMode != .off) {
                        if !MenuGuard.swallowTap() { Haptic.select(); player.cycleRepeat() }
                    }
                        .accessibilityLabel("Repeat")
                        .accessibilityValue(player.repeatMode == .one ? "One" : player.repeatMode == .all ? "All" : "Off")
                }
                .padding(.leading, 24).padding(.trailing, 14).padding(.vertical, 8)

                if !player.upNext.isEmpty {
                    HStack {
                        QueueHeader(text: "Playing Next")
                        Spacer()
                        Button("Clear") { if !MenuGuard.swallowTap() { Haptic.tap(); player.clearQueue() } }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(.leading, 24).padding(.trailing, 20).padding(.top, 14).padding(.bottom, 6)
                    ForEach(Array(next.enumerated()), id: \.offset) { i, t in
                        row(t, index: i, part: .next, draggableCount: next.count) { player.playFromQueue(t, at: i) }
                    }
                    if player.upNext.count > next.count {
                        Text("…and \(player.upNext.count - next.count) more")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.leading, 24)
                            .padding(.top, 6)
                    }
                }

                if !up.isEmpty {
                    QueueHeader(text: player.shuffle ? "Up Next · Shuffled" : "Up Next")
                        .padding(.leading, 24).padding(.top, 14).padding(.bottom, 6)
                    ForEach(Array(up.enumerated()), id: \.offset) { i, t in
                        row(t, index: i, part: .upcoming, draggableCount: upDraggable) { player.jump(to: t) }
                    }
                    if upTotal > up.count {
                        Text("…and \(upTotal - up.count) more")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.leading, 24)
                            .padding(.top, 6)
                    }
                }
            }
            .padding(.bottom, 12)
        }
        .scrollPosition($scroll)
        // Rows fade out softly at the top and bottom instead of being sliced off under the header.
        // The top fade only kicks in once scrolled, so it never dims the shuffle/repeat pills.
        .mask {
            LinearGradient(stops: [.init(color: scrolled ? .clear : .black, location: 0), .init(color: .black, location: 0.05),
                                   .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .onScrollGeometryChange(for: QueueScroll.self) {
            QueueScroll(y: $0.contentOffset.y, view: $0.containerSize.height, content: $0.contentSize.height)
        } action: { _, g in
            scrollBox.geo = g
            let isScrolled = g.y > 2
            if isScrolled != scrolled { scrolled = isScrolled }
            if drag != nil { dragScrollY = g.y }
        }
        .scrollDisabled(drag != nil)
        .coordinateSpace(.named("queue"))
        .buttonStyle(RowPressStyle())
        .tint(.white)
        .onChange(of: holding) { _, now in if !now { dragCancelled = false; drop() } }
        // The song changed under your finger: the list moved on, so let go.
        .onChange(of: player.current) {
            autoScroll?.cancel()
            if drag != nil, holding { dragCancelled = true }
            drag = nil
        }
        .onDisappear { autoScroll?.cancel() }
    }

    private func row(_ t: Track, index i: Int, part: QueuePart, draggableCount: Int, play: @escaping () -> Void) -> some View {
        let canDrag = i < draggableCount
        let held = drag?.part == part && drag?.from == i
        let y = offset(part, i)
        let song = Button { if !MenuGuard.swallowTap() { Haptic.tap(); play() } } label: { QueueRow(track: t) }
            .accessibilityActions {
                if canDrag, i > 0 { Button("Move Up") { commit(part, from: i, to: i - 1, track: t) } }
                if canDrag, i < draggableCount - 1 { Button("Move Down") { commit(part, from: i, to: i + 1, track: t) } }
            }
        return HStack(spacing: 0) {
            if part == .next {
                song.contextMenu {
                    Button("Remove from Queue", systemImage: "minus.circle") {
                        Haptic.tap()
                        player.removeFromQueue(t, at: i)
                    }
                }
            } else {
                song
            }
            // Repeat One and Repeat All's wrapped anchor row have no draggable order slot.
            if canDrag {
                Image(systemName: "line.3.horizontal")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 44, height: Self.rowHeight)
                    .contentShape(.rect)
                    .gesture(handleDrag(part, i, draggableCount, t))
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 24)
        .padding(.trailing, 14)
        .frame(height: Self.rowHeight)
        .background {
            // The lifted song gets a solid card (a see-through one let the rows it passed show through its text),
            // and only the card casts the shadow, not every letter and icon.
            if held {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(liftColor)
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 5)
                    .padding(.horizontal, 10)
            }
        }
        .offset(y: y)
        // The held song sticks to your finger; the others slide out of its way.
        .animation(held && drag?.dropping != true ? nil : .snappy(duration: 0.22), value: y)
        .zIndex(held ? 1 : 0)
    }

    private func offset(_ part: QueuePart, _ i: Int) -> CGFloat {
        guard let d = drag, d.part == part else { return 0 }
        if i == d.from { return d.moved + dragScrollY - d.startY }
        if d.from < target, i > d.from, i <= target { return -Self.rowHeight }
        if target < d.from, i >= target, i < d.from { return Self.rowHeight }
        return 0
    }

    /// The player's own color, a little lighter: the lifted row reads as raised on any cover color.
    private var liftColor: Color {
        (coverColor ? player.background : Color(white: 0.32)).mix(with: .white, by: 0.16)
    }

    private func handleDrag(_ part: QueuePart, _ i: Int, _ count: Int, _ t: Track) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("queue"))
            .updating($holding) { _, s, _ in s = true }
            .onChanged { v in
                if drag == nil {
                    // Don't start a new drag (with the old finger's whole movement) on whatever row is here now.
                    guard !dragCancelled else { return }
                    let y0 = scrollBox.geo.y
                    dragScrollY = y0
                    drag = QueueDrag(part: part, from: i, track: t, startY: y0)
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
        let shift = d.moved + dragScrollY - d.startY
        let t = min(max(d.from + Int((shift / Self.rowHeight).rounded()), 0), max(count - 1, 0))
        if t != target { target = t; Haptic.select() }
    }

    /// Holding a song near the top or bottom edge scrolls the list, faster the closer you get.
    private func startAutoScroll(_ count: Int) {
        autoScroll?.cancel()
        autoScroll = Task { @MainActor in
            while !Task.isCancelled, let d = drag, !d.dropping {
                let g = scrollBox.geo
                let edge: CGFloat = 60
                var step: CGFloat = 0
                if d.finger < edge { step = -(edge - max(d.finger, 0)) / edge * 9 }
                else if d.finger > g.view - edge { step = (min(d.finger, g.view) - (g.view - edge)) / edge * 9 }
                let y = min(max(g.y + step, 0), max(0, g.content - g.view))
                if abs(y - g.y) > 0.1 {
                    scroll.scrollTo(y: y)
                    scrollBox.geo.y = y
                    dragScrollY = y
                    let isScrolled = y > 2
                    if isScrolled != scrolled { scrolled = isScrolled }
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
        d.moved = CGFloat(to - d.from) * Self.rowHeight - (dragScrollY - d.startY)
        withAnimation(.snappy(duration: 0.22)) { drag = d }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(240))
            guard drag?.dropping == true else { return }
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                if to != d.from { commit(d.part, from: d.from, to: to, track: d.track) }
                drag = nil
            }
        }
    }

    private func commit(_ part: QueuePart, from: Int, to: Int, track t: Track) {
        let list = part == .next ? player.upNext : player.upcoming
        // The queue moved on since this row was drawn: never move a different song.
        guard list.indices.contains(from), list[from] == t else { return }
        // The list can get shorter during the drop animation: never move past its end.
        let dest = min(to > from ? to + 1 : to, list.count)
        if part == .next { player.moveQueue(IndexSet(integer: from), dest) } else { player.moveUpcoming(IndexSet(integer: from), dest) }
    }
}

final class QueueScrollBox {
    var geo = QueueScroll()
}

enum QueuePart { case next, upcoming }

struct QueueDrag {
    let part: QueuePart
    let from: Int
    /// The song being moved, checked again before the move is made.
    let track: Track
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
    /// Instead of `onEnd` when the touch only closed a menu.
    var onCancel: (() -> Void)?
    @State private var start: Double?
    @State private var live: Double?
    /// Goes false even when the drag is cancelled (sheet swipe, a call), which onEnded doesn't report.
    @GestureState private var touching = false
    /// This touch closed a ⋯ menu: it must not move the bar.
    @State private var ignoring = false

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
                    if !ignoring, MenuGuard.swallowTap() { ignoring = true }
                    guard !ignoring else { return }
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
        if let live {
            if let onCancel, ignoring || MenuGuard.swallowTap() { onCancel() } else { onEnd(live) }
        }
        start = nil
        live = nil
        ignoring = false
    }
}

/// Song progress. Redraws twice a second at most, and not at all while paused or dragging.
struct ScrubBar: View {
    @Environment(Player.self) private var player
    @State private var scrub: Double?
    /// The song being scrubbed: if it ends under your finger, letting go doesn't jump the next one.
    @State private var scrubbed: URL?

    var body: some View {
        // Redraw after a seek even while paused (the timeline is stopped then).
        let _ = player.seekCount
        TimelineView(.animation(minimumInterval: 0.5, paused: !player.isPlaying || scrub != nil)) { _ in
            let dur = max(player.duration, 0.01)
            let frac = min(max(scrub ?? player.time / dur, 0), 1)
            VStack(spacing: 4) {
                SliderBar(value: frac, label: "Position") { v in
                    if scrub == nil { scrubbed = player.current?.url }
                    scrub = v
                } onEnd: { v in
                    if scrubbed == player.current?.url { player.seek(v * dur) }
                    scrub = nil
                } onCancel: { scrub = nil }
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
    /// Bumped by every drag, so an older drag's delayed "stop ignoring" can't cut into a newer one.
    @State private var dragGen = 0
    @State private var host = VolumeHost()

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
            SliderBar(value: volume ?? Double(AVAudioSession.sharedInstance().outputVolume), relative: true, label: "Volume", glide: true) { v in
                // A tick when you hit silent or full, like the system slider.
                let old = volume ?? 0.5
                if (v <= 0 && old > 0) || (v >= 1 && old < 1) { Haptic.select() }
                dragging = true
                dragGen &+= 1
                volume = v
                host.set(Float(v))
            } onEnd: { v in
                volume = v
                host.set(Float(v))
                dragGen &+= 1
                let gen = dragGen
                // Late reports from the drag can still arrive for a moment: keep ignoring them briefly.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    if gen == dragGen { dragging = false }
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
    private weak var cachedSlider: UISlider?
    func set(_ value: Float) {
        guard let root = view else { return }
        if let s = cachedSlider, s.isDescendant(of: root) {
            s.value = value
            return
        }
        // The slider isn't guaranteed to be a direct subview on every iOS: look once through the view tree and cache it.
        func slider(in view: UIView) -> UISlider? {
            if let s = view as? UISlider { return s }
            for sub in view.subviews {
                if let s = slider(in: sub) { return s }
            }
            return nil
        }
        if let s = slider(in: root) {
            cachedSlider = s
            s.value = value
        }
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
        // Single-pass rank (same order as Top Songs: plays first, then time) without sorting the whole library.
        let rank: Int? = s.songs[key] != nil ? 1 + s.songs.reduce(0) { acc, pair in
            let p = s.songPlays[pair.key] ?? 0
            return acc + ((p > plays || (p == plays && pair.value > secs)) ? 1 : 0)
        } : nil
        let rankedCount = s.songs.count
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 8) {
                        ArtworkView(url: track.url, size: 150, radius: 12)
                            .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
                        Text(track.title).font(.title3.bold()).multilineTextAlignment(.center)
                        if !track.artist.isEmpty { Text(track.artist).foregroundStyle(.secondary) }
                        if player.isFavorite(track) {
                            Label("Favorite", systemImage: "star.fill").font(.caption.weight(.semibold)).foregroundStyle(Color.pulseText)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section("Listening") {
                    LabeledContent("Plays", value: "\(plays)")
                    LabeledContent("Time Listened", value: secs < 1 ? "None yet" : StatsView.time(secs))
                    if let rank, secs >= 1 { LabeledContent("Rank", value: "#\(rank) of \(rankedCount) songs") }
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
