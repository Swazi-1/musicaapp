import AVFoundation
import MediaPlayer
import Observation

struct Track: Identifiable, Hashable, Sendable {
    let url: URL
    var id: URL { url }
    var title: String
    var artist: String
}

@MainActor @Observable
final class Player: NSObject, AVAudioPlayerDelegate {
    private(set) var tracks: [Track] = []
    private(set) var current: Track?
    private(set) var isPlaying = false
    var shuffle = false

    @ObservationIgnored private var audio: AVAudioPlayer?
    @ObservationIgnored private let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    nonisolated static let exts: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf"]

    var time: TimeInterval { audio?.currentTime ?? 0 }
    var duration: TimeInterval { audio?.duration ?? 0 }

    override init() {
        super.init()
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        setupRemote()
        observeInterruptions()
        Task { await reload() }
    }

    // MARK: Library

    func reload() async {
        let urls = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { Self.exts.contains($0.pathExtension.lowercased()) }
        let list = await withTaskGroup(of: Track.self) { group in
            for u in urls { group.addTask { await Self.load(u) } }
            return await group.reduce(into: [Track]()) { $0.append($1) }
        }
        tracks = list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    nonisolated static func load(_ url: URL) async -> Track {
        var title = url.deletingPathExtension().lastPathComponent, artist = ""
        if let items = try? await AVURLAsset(url: url).load(.commonMetadata) {
            for i in items {
                guard let v = try? await i.load(.stringValue), !v.isEmpty else { continue }
                if i.commonKey == .commonKeyTitle { title = v }
                if i.commonKey == .commonKeyArtist { artist = v }
            }
        }
        return Track(url: url, title: title, artist: artist)
    }

    func importFiles(_ urls: [URL]) async {
        for u in urls {
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            let dest = dir.appendingPathComponent(u.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: u, to: dest)
        }
        await reload()
    }

    func delete(_ t: Track) {
        if current == t { stop() }
        try? FileManager.default.removeItem(at: t.url)
        tracks.removeAll { $0 == t }
    }

    // MARK: Playback

    func play(_ t: Track) {
        guard let a = try? AVAudioPlayer(contentsOf: t.url) else { return }
        audio?.stop()
        a.delegate = self
        try? AVAudioSession.sharedInstance().setActive(true)
        a.play()
        audio = a
        current = t
        isPlaying = true
        updateNowPlaying()
    }

    func resume(_ on: Bool) {
        guard let a = audio else {
            if on, let f = tracks.first { play(f) }
            return
        }
        if on { a.play() } else { a.pause() }
        isPlaying = a.isPlaying
        updateNowPlaying()
    }

    func toggle() { resume(!(audio?.isPlaying ?? false)) }

    func next() { step(1) }

    func prev() {
        if let a = audio, a.currentTime > 3 { seek(0); return }
        step(-1)
    }

    func seek(_ t: TimeInterval) {
        audio?.currentTime = t
        updateNowPlaying()
    }

    func stop() {
        audio?.stop()
        audio = nil
        current = nil
        isPlaying = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func step(_ d: Int) {
        guard !tracks.isEmpty else { return }
        if shuffle, let r = tracks.randomElement() { play(r); return }
        let i = current.flatMap { tracks.firstIndex(of: $0) } ?? -d
        play(tracks[((i + d) % tracks.count + tracks.count) % tracks.count])
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.next() }
    }

    // MARK: Lock screen / Control Center

    private func updateNowPlaying() {
        guard let t = current, let a = audio else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyPlaybackDuration: a.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: a.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: a.isPlaying ? 1.0 : 0.0,
        ]
    }

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume(true) }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume(false) }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.prev() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let pos = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(pos) }
            return .success
        }
    }

    private func observeInterruptions() {
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let began = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            let opts = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = opts & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0
            Task { @MainActor in
                if began { self?.isPlaying = false } else if shouldResume { self?.resume(true) }
            }
        }
    }
}
