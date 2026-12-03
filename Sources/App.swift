import AVKit
import Combine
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
        }
        .sheet(isPresented: $showNow) { NowPlayingView() }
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
                let fav = player.isFavorite(t)
                TrackRow(track: t, active: player.current == t, playing: player.isPlaying, favorite: fav)
                    .contentShape(.rect)
                    .onTapGesture { player.play(t) }
                    .contextMenu { TrackActions(track: t) }
                    .swipeActions(edge: .leading) {
                        Button(fav ? "Unfavorite" : "Favorite", systemImage: fav ? "star.slash" : "star.fill") { player.toggleFavorite(t) }
                            .tint(.orange)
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

/// The same actions in the row's ⋯ menu, its long-press menu and the full player's ⋯ menu.
struct TrackActions: View {
    @Environment(Player.self) private var player
    let track: Track

    var body: some View {
        let fav = player.isFavorite(track)
        Button("Play", systemImage: "play") { player.play(track) }
        Button(fav ? "Unfavorite" : "Favorite", systemImage: fav ? "star.slash" : "star") { player.toggleFavorite(track) }
        ShareLink(item: track.url) { Label("Share Song", systemImage: "square.and.arrow.up") }
        Divider()
        Button("Delete from Library", systemImage: "trash", role: .destructive) { player.delete(track) }
    }
}

struct TrackRow: View {
    let track: Track, active: Bool, playing: Bool, favorite: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "star.fill")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .opacity(favorite ? 1 : 0)
                .frame(width: 10)
            ArtworkView(url: track.url, size: 50, radius: 6)
                .overlay {
                    if active {
                        RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.35))
                        Image(systemName: "waveform")
                            .symbolEffect(.variableColor.iterative, isActive: playing)
                            .foregroundStyle(.white)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                if !track.artist.isEmpty { Text(track.artist).font(.subheadline).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Menu {
                TrackActions(track: track)
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 44)
                    .contentShape(.rect)
            }
        }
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
            if let t = player.current {
                let fav = player.isFavorite(t)
                Button(fav ? "Unfavorite" : "Favorite", systemImage: fav ? "star.fill" : "star") { player.toggleFavorite(t) }
                    .symbolEffect(.bounce, value: fav)
                    .frame(width: 32, height: 32)
                Menu {
                    TrackActions(track: t)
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

    private var bottomRow: some View {
        HStack {
            ToggleIcon(systemImage: "shuffle", on: player.shuffle) { player.shuffle.toggle() }
                .frame(maxWidth: .infinity)
            RoutePicker().frame(width: 44, height: 44).frame(maxWidth: .infinity)
            ToggleIcon(systemImage: player.repeatMode.icon, on: player.repeatMode != .off) { player.cycleRepeat() }
                .frame(maxWidth: .infinity)
        }
    }
}

/// Thin bar that grows while you drag it. Absolute: jumps to where you touch.
/// Relative: moves from where it was by how far you drag, so you can grab it anywhere.
struct SliderBar: View {
    let value: Double
    var relative = false
    let onChange: (Double) -> Void
    var onEnd: (Double) -> Void = { _ in }
    @State private var start: Double?
    @State private var live: Double?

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
                .onChanged { v in
                    let s = start ?? (relative ? value : v.startLocation.x / w)
                    start = s
                    let n = min(max(s + v.translation.width / w, 0), 1)
                    live = n
                    onChange(n)
                }
                .onEnded { _ in
                    if let live { onEnd(live) }
                    start = nil
                    live = nil
                })
        }
        .frame(height: 28)
        .animation(.spring(duration: 0.25), value: live == nil)
    }
}

/// Song progress. Redraws twice a second at most, and not at all while paused or dragging.
struct ScrubBar: View {
    @Environment(Player.self) private var player
    @State private var scrub: Double?

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: !player.isPlaying || scrub != nil)) { _ in
            let dur = max(player.duration, 0.01)
            let frac = min(max(scrub ?? player.time / dur, 0), 1)
            VStack(spacing: 4) {
                SliderBar(value: frac, onChange: { scrub = $0 }, onEnd: { player.seek($0 * dur); scrub = nil })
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
    @State private var volume = Double(AVAudioSession.sharedInstance().outputVolume)
    @State private var host = VolumeHost()

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
            SliderBar(value: volume, relative: true) { v in
                volume = v
                host.set(Float(v))
            }
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption)
        .foregroundStyle(.white.opacity(0.55))
        .background { HiddenVolumeView(host: host).frame(width: 1, height: 1).opacity(0.01) }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { volume = Double($0) }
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
        host.view = v
        return v
    }
    func updateUIView(_ v: MPVolumeView, context: Context) {}
}

/// Shuffle / repeat: dim when off, white with a full-size soft circle when on. No flicker on tap.
struct ToggleIcon: View {
    let systemImage: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(on ? 1 : 0.5))
                .frame(width: 44, height: 44)
                .background(.white.opacity(on ? 0.2 : 0), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(ScaleStyle())
        .animation(.snappy(duration: 0.2), value: on)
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
