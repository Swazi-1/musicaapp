import AVKit
import MediaPlayer
import SwiftUI
import UniformTypeIdentifiers

@main
struct MusicPlayerApp: App {
    @State private var player = Player()
    var body: some Scene {
        WindowGroup { RootView().environment(player).tint(.pink) }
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
                Button { player.play(t) } label: {
                    TrackRow(track: t, active: player.current == t, playing: player.isPlaying, favorite: player.isFavorite(t))
                }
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
    let track: Track, active: Bool, playing: Bool, favorite: Bool
    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: track.url, size: 48, radius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).foregroundStyle(active ? Color.accentColor : .primary)
                if !track.artist.isEmpty { Text(track.artist).font(.subheadline).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if favorite { Image(systemName: "star.fill").font(.caption).foregroundStyle(.secondary) }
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
                ArtPlaceholder(symbolSize: size * 0.4)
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

// MARK: - Full player

struct NowPlayingView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            cover
            Spacer(minLength: 20)
            titleRow
            ScrubBar().padding(.top, 22)
            transport.padding(.vertical, 30)
            volume
            bottomRow.padding(.top, 26).padding(.bottom, 8)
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
            if let t = player.current {
                let fav = player.isFavorite(t)
                Button(fav ? "Unfavorite" : "Favorite", systemImage: fav ? "star.fill" : "star") { player.toggleFavorite(t) }
                    .symbolEffect(.bounce, value: fav)
                    .frame(width: 32, height: 32)
                Menu {
                    Button(fav ? "Unfavorite" : "Favorite", systemImage: fav ? "star.slash" : "star") { player.toggleFavorite(t) }
                    Button("Delete from Library", systemImage: "trash", role: .destructive) {
                        dismiss()
                        player.delete(t)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.14), in: .circle)
                }
            }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .buttonStyle(.plain)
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

    private var volume: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
            VolumeSlider().frame(height: 34)
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption)
        .foregroundStyle(.white.opacity(0.55))
    }

    private var bottomRow: some View {
        HStack {
            Button("Shuffle", systemImage: "shuffle") { player.shuffle.toggle() }
                .foregroundStyle(.white.opacity(player.shuffle ? 1 : 0.5))
                .background(player.shuffle ? .white.opacity(0.18) : .clear, in: .circle)
                .frame(maxWidth: .infinity)
            RoutePicker().frame(width: 40, height: 40).frame(maxWidth: .infinity)
            Button("Repeat", systemImage: player.repeatMode.icon) { player.cycleRepeat() }
                .foregroundStyle(.white.opacity(player.repeatMode == .off ? 0.5 : 1))
                .background(player.repeatMode == .off ? .clear : .white.opacity(0.18), in: .circle)
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: .infinity)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.title3)
        .frame(height: 40)
        .buttonBorderShape(.circle)
        .controlSize(.large)
    }
}

/// Thin progress bar that grows while you drag it, like the system player.
/// Redraws twice a second at most, and not at all while paused.
struct ScrubBar: View {
    @Environment(Player.self) private var player
    @State private var drag: Double?

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: !player.isPlaying || drag != nil)) { _ in
            let dur = max(player.duration, 0.01)
            let frac = min(max(drag ?? player.time / dur, 0), 1)
            VStack(spacing: 8) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.22))
                        Rectangle().fill(.white.opacity(drag == nil ? 0.7 : 1)).frame(width: g.size.width * frac)
                    }
                    .frame(height: drag == nil ? 7 : 12)
                    .clipShape(.capsule)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in drag = min(max(v.location.x / g.size.width, 0), 1) }
                        .onEnded { _ in
                            if let d = drag { player.seek(d * dur) }
                            drag = nil
                        })
                }
                .frame(height: 20)
                .animation(.spring(duration: 0.25), value: drag == nil)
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

/// The system volume slider (moves the real device volume), drawn without a thumb.
struct VolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: .zero)
        v.setVolumeThumbImage(UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }, for: .normal)
        v.tintColor = .white
        return v
    }
    func updateUIView(_ v: MPVolumeView, context: Context) {}
}

/// Apple's AirPlay / Bluetooth output picker.
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = .systemPink
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}
