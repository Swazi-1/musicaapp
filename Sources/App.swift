import SwiftUI
import UniformTypeIdentifiers

@main
struct MusicPlayerApp: App {
    @State private var player = Player()
    var body: some Scene {
        WindowGroup { LibraryView().environment(player) }
    }
}

struct LibraryView: View {
    @Environment(Player.self) private var player
    @State private var importing = false
    @State private var showNow = false
    @State private var search = ""

    private var filtered: [Track] {
        search.isEmpty ? player.tracks : player.tracks.filter {
            $0.title.localizedCaseInsensitiveContains(search) || $0.artist.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(filtered) { t in
                    Button { player.play(t) } label: { TrackRow(track: t, active: player.current == t, playing: player.isPlaying) }
                }
                .onDelete { idx in idx.map { filtered[$0] }.forEach(player.delete) }
            }
            .listStyle(.plain)
            .searchable(text: $search)
            .refreshable { await player.reload() }
            .overlay {
                if player.tracks.isEmpty {
                    ContentUnavailableView("No music yet", systemImage: "music.note", description: Text("Tap + to add songs from Files."))
                }
            }
            .navigationTitle("Music")
            .toolbar { Button { importing = true } label: { Image(systemName: "plus") } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { Task { await player.importFiles(urls) } }
            }
            .safeAreaInset(edge: .bottom) {
                if player.current != nil { MiniPlayer().onTapGesture { showNow = true } }
            }
            .sheet(isPresented: $showNow) { NowPlayingView().presentationDragIndicator(.visible) }
        }
    }
}

struct TrackRow: View {
    let track: Track, active: Bool, playing: Bool
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).foregroundStyle(active ? Color.accentColor : .primary)
                if !track.artist.isEmpty { Text(track.artist).font(.caption).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            Spacer()
            if active { Image(systemName: playing ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(Color.accentColor) }
        }
    }
}

struct MiniPlayer: View {
    @Environment(Player.self) private var player
    var body: some View {
        HStack(spacing: 20) {
            Text(player.current?.title ?? "").lineLimit(1)
            Spacer()
            Button { player.toggle() } label: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill") }
            Button { player.next() } label: { Image(systemName: "forward.fill") }
        }
        .font(.title3)
        .padding()
        .background(.bar)
        .contentShape(Rectangle())
    }
}

struct NowPlayingView: View {
    @Environment(Player.self) private var player
    @State private var scrub: Double?

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: "music.note")
                .font(.system(size: 110))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 280)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 20))
            VStack(spacing: 4) {
                Text(player.current?.title ?? "").font(.title2.bold())
                Text(player.current?.artist ?? "").foregroundStyle(.secondary)
            }
            .lineLimit(1)
            // Only redraws twice a second, and stops completely while paused.
            TimelineView(.animation(minimumInterval: 0.5, paused: !player.isPlaying || scrub != nil)) { _ in
                VStack {
                    Slider(value: Binding(get: { scrub ?? player.time }, set: { scrub = $0 }),
                           in: 0...max(player.duration, 1)) { editing in
                        if !editing, let s = scrub { player.seek(s); scrub = nil }
                    }
                    HStack {
                        Text(fmt(scrub ?? player.time))
                        Spacer()
                        Text(fmt(player.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 36) {
                Button { player.shuffle.toggle() } label: {
                    Image(systemName: "shuffle").foregroundStyle(player.shuffle ? Color.accentColor : .secondary)
                }
                Button { player.prev() } label: { Image(systemName: "backward.fill") }
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 64))
                }
                Button { player.next() } label: { Image(systemName: "forward.fill") }
                Image(systemName: "shuffle").hidden()
            }
            .font(.title)
            Spacer()
        }
        .padding(24)
    }

    private func fmt(_ t: TimeInterval) -> String {
        let s = Int(t.isFinite ? t : 0)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
