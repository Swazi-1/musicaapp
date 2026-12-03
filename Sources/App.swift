import AVKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct MusicPlayerApp: App {
    @State private var player = Player()
    var body: some Scene {
        WindowGroup { RootView().environment(player) }
    }
}

struct RootView: View {
    @Environment(Player.self) private var player
    @State private var showNow = false
    @State private var query = ""
    @Namespace private var ns

    private var results: [Track] {
        query.isEmpty ? player.tracks : player.tracks.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.artist.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        TabView {
            Tab("Songs", systemImage: "music.note.list") {
                NavigationStack { SongsView(tracks: player.tracks, canImport: true).navigationTitle("Songs") }
            }
            Tab(role: .search) {
                NavigationStack {
                    SongsView(tracks: results, canImport: false)
                        .navigationTitle("Search")
                        .searchable(text: $query, prompt: "Songs, artists")
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: player.current != nil) {
            MiniPlayer()
                .contentShape(.rect)
                .onTapGesture { showNow = true }
                .matchedTransitionSource(id: "now", in: ns)
        }
        .sheet(isPresented: $showNow) {
            NowPlayingView().navigationTransition(.zoom(sourceID: "now", in: ns))
        }
    }
}

struct SongsView: View {
    @Environment(Player.self) private var player
    let tracks: [Track]
    let canImport: Bool
    @State private var importing = false

    var body: some View {
        List {
            ForEach(tracks) { t in
                Button { player.play(t) } label: { TrackRow(track: t, active: player.current == t, playing: player.isPlaying) }
                    .listRowSeparator(.hidden)
            }
            .onDelete { idx in idx.map { tracks[$0] }.forEach(player.delete) }
        }
        .listStyle(.plain)
        .refreshable { await player.reload() }
        .overlay {
            if tracks.isEmpty {
                if canImport {
                    ContentUnavailableView("No music yet", systemImage: "music.note", description: Text("Tap + to add songs from Files."))
                } else {
                    ContentUnavailableView.search
                }
            }
        }
        .toolbar {
            if canImport {
                Button("Add Songs", systemImage: "plus") { importing = true }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { Task { await player.importFiles(urls) } }
        }
    }
}

struct TrackRow: View {
    let track: Track, active: Bool, playing: Bool
    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: track.url, size: 48, radius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).foregroundStyle(active ? Color.accentColor : .primary)
                if !track.artist.isEmpty { Text(track.artist).font(.subheadline).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if active {
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative, isActive: playing)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .contentShape(.rect)
    }
}

/// Small cover art that loads lazily and only at the pixel size it's shown at.
struct ArtworkView: View {
    let url: URL?
    let size: CGFloat
    let radius: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var img: UIImage?

    var body: some View {
        ZStack {
            if let img {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [.pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: radius))
        .task(id: url) {
            img = nil
            if let url { img = await Artwork.load(url, px: size * scale) }
        }
    }
}

struct MiniPlayer: View {
    @Environment(Player.self) private var player
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: player.current?.url, size: 30, radius: 6)
            Text(player.current?.title ?? "")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.toggle() }
                .contentTransition(.symbolEffect(.replace))
            if placement != .inline {
                Button("Next", systemImage: "forward.fill") { player.next() }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.title3)
        .padding(.horizontal, 16)
    }
}

struct NowPlayingView: View {
    @Environment(Player.self) private var player
    @State private var scrub: Double?

    var body: some View {
        VStack(spacing: 28) {
            ArtworkView(url: player.current?.url, size: 320, radius: 24)
                .shadow(radius: 20, y: 10)
                .scaleEffect(player.isPlaying ? 1 : 0.85)
                .animation(.spring(duration: 0.4), value: player.isPlaying)
                .padding(.top, 32)

            VStack(spacing: 4) {
                Text(player.current?.title ?? "").font(.title2.bold())
                Text(player.current?.artist ?? "").font(.title3).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            // Redraws only twice a second, and not at all while paused.
            TimelineView(.animation(minimumInterval: 0.5, paused: !player.isPlaying || scrub != nil)) { _ in
                VStack(spacing: 6) {
                    Slider(value: Binding(get: { scrub ?? player.time }, set: { scrub = $0 }),
                           in: 0...max(player.duration, 1)) { editing in
                        if !editing, let s = scrub { player.seek(s); scrub = nil }
                    }
                    HStack {
                        Text(fmt(scrub ?? player.time))
                        Spacer()
                        Text("-" + fmt(player.duration - (scrub ?? player.time)))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            GlassEffectContainer(spacing: 24) {
                HStack(spacing: 24) {
                    Button("Shuffle", systemImage: "shuffle") { player.shuffle.toggle() }
                        .foregroundStyle(player.shuffle ? Color.accentColor : .primary)
                        .buttonStyle(.glass)
                    Button("Previous", systemImage: "backward.fill") { player.prev() }
                        .buttonStyle(.glass)
                    Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.toggle() }
                        .font(.largeTitle)
                        .contentTransition(.symbolEffect(.replace))
                        .buttonStyle(.glassProminent)
                    Button("Next", systemImage: "forward.fill") { player.next() }
                        .buttonStyle(.glass)
                    RoutePicker().frame(width: 44, height: 44).glassEffect(in: .circle)
                }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .font(.title2)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .background {
            ArtworkView(url: player.current?.url, size: 120, radius: 0)
                .scaleEffect(9)
                .blur(radius: 50)
                .opacity(0.55)
                .ignoresSafeArea()
        }
        .presentationDragIndicator(.visible)
    }

    private func fmt(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.isFinite ? t : 0))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Apple's AirPlay / Bluetooth output picker.
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .label
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}
