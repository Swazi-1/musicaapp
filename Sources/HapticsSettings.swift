import SwiftUI
import UIKit

// MARK: - Preparing songs

/// Which songs have their haptics ready, and the preparing itself (two songs at a time, off the main thread).
@MainActor @Observable
final class HapticPrep {
    static let shared = HapticPrep()

    private(set) var readyNames: Set<String> = []
    private(set) var bytes: Int64 = 0
    private(set) var running = false
    /// Stopped because the app left the screen; carries on when it's back.
    private(set) var paused = false
    private(set) var finished = false
    private(set) var done = 0
    private(set) var total = 0
    private(set) var currentTitle = ""
    private(set) var startedAt = Date.now
    var showSheet = false
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    func readyCount(_ tracks: [Track]) -> Int { tracks.reduce(0) { $0 + (readyNames.contains($1.url.lastPathComponent) ? 1 : 0) } }
    func missing(_ tracks: [Track]) -> [Track] { tracks.filter { !readyNames.contains($0.url.lastPathComponent) } }

    /// Seconds left, once a song or two is done.
    var secondsLeft: Double? {
        guard done > 0, total > done else { return nil }
        return Date.now.timeIntervalSince(startedAt) / Double(done) * Double(total - done)
    }

    /// Checks which songs are ready (off the main thread: it reads file sizes).
    func refresh(_ tracks: [Track]) async {
        let urls = tracks.map(\.url)
        let (names, size) = await Task.detached(priority: .utility) { () -> (Set<String>, Int64) in
            (Set(urls.filter { HapticStore.isReady($0) }.map(\.lastPathComponent)), HapticStore.bytes())
        }.value
        readyNames = names
        bytes = size
    }

    /// Prepares `list`. `quiet`: songs just added, no sheet (skipped if a run is already going).
    func prepare(_ list: [Track], quiet: Bool = false) {
        guard !list.isEmpty, !(quiet && running) else { return }
        let previous = work
        previous?.cancel()
        generation += 1
        let gen = generation
        running = true
        paused = false
        finished = false
        done = 0
        total = list.count
        currentTitle = list[0].title
        startedAt = .now
        if !quiet { showSheet = true }
        work = Task {
            await previous?.value
            await run(list, gen: gen)
        }
    }

    private func run(_ list: [Track], gen: Int) async {
        await withTaskGroup(of: (URL, Bool).self) { group in
            var pending = list[...]
            for _ in 0..<2 {
                guard let t = pending.popFirst() else { break }
                let u = t.url
                group.addTask { (u, HapticAnalyzer.prepare(u)) }
            }
            while let result = await group.next() {
                let (u, ok) = result
                if gen == generation {
                    done += 1
                    if ok {
                        readyNames.insert(u.lastPathComponent)
                        MusicHaptics.shared.trackReady(u)
                    }
                }
                guard !Task.isCancelled, let t = pending.popFirst() else { continue }
                if gen == generation { currentTitle = t.title }
                let next = t.url
                group.addTask { (next, HapticAnalyzer.prepare(next)) }
            }
        }
        guard gen == generation else { return }
        bytes = await Task.detached(priority: .utility) { HapticStore.bytes() }.value
        running = false
        finished = !Task.isCancelled && !paused
    }

    /// Stop: songs already prepared stay prepared.
    func stop() {
        showSheet = false
        work?.cancel()
    }

    func pause() {
        paused = true
        work?.cancel()
    }

    /// A deleted or replaced song.
    func forget(_ name: String) {
        HapticStore.forget(name)
        readyNames.remove(name)
    }
}

// MARK: - Settings row

/// Settings → Playback: opens the Music Haptics screen and says how far the songs are.
struct HapticsSettingsRow: View {
    @Environment(Player.self) private var player
    let on: Bool

    var body: some View {
        let prep = HapticPrep.shared
        HStack(spacing: 14) {
            IconTile(systemImage: "iphone.radiowaves.left.and.right", colors: [.pink, .red])
            VStack(alignment: .leading, spacing: 2) {
                Text("Music Haptics").foregroundStyle(.primary)
                Text(status(prep)).font(.footnote).foregroundStyle(.secondary).contentTransition(.numericText())
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 12)
        .contentShape(.rect)
        .task(id: player.tracks) { await prep.refresh(player.tracks) }
    }

    private func status(_ prep: HapticPrep) -> String {
        guard on else { return "Off" }
        if prep.running { return "Preparing \(prep.done) of \(prep.total)" }
        return "On · \(prep.readyCount(player.tracks)) of \(player.tracks.count) songs ready"
    }
}

// MARK: - Music Haptics screen

/// Apple style: one switch, Strength as a pop-up menu, and the songs. Timing and what to feel are worked out per song.
struct MusicHapticsView: View {
    @Environment(Player.self) private var player
    @AppStorage("musicHaptics") private var on = false
    @AppStorage("musicHapticsStrength") private var strength = 1

    var body: some View {
        let prep = HapticPrep.shared
        let missing = prep.missing(player.tracks)
        Form {
            Section {
                Toggle("Music Haptics", isOn: $on).tint(.green)
                if on {
                    Picker("Strength", selection: $strength) {
                        Text("Light").tag(0)
                        Text("Medium").tag(1)
                        Text("Strong").tag(2)
                    }
                    .pickerStyle(.menu)
                }
            } footer: {
                Text("Feel the beat in your hand, also with the screen off.")
            }
            if on {
                Section {
                    LabeledContent("Songs ready") {
                        Text("\(prep.readyCount(player.tracks)) of \(player.tracks.count)").contentTransition(.numericText())
                    }
                    if prep.running {
                        Button { prep.showSheet = true } label: {
                            HStack {
                                Text("Preparing \(prep.done) of \(prep.total)…")
                                Spacer()
                                ProgressView()
                            }
                        }
                    } else if !missing.isEmpty {
                        Button(missing.count == 1 ? "Prepare 1 song" : "Prepare \(missing.count) songs") { prep.prepare(missing) }
                    }
                } footer: {
                    Text("Each song is prepared once, so its haptics fit it exactly. Uses \(prep.bytes.formatted(.byteCount(style: .file))).")
                }
            }
        }
        .navigationTitle("Music Haptics")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.default, value: on)
        .animation(.default, value: prep.running)
        .task(id: player.tracks) { await prep.refresh(player.tracks) }
        .onChange(of: on) { _, now in
            Haptic.select()
            // First time on: prepare everything right away.
            if now, !prep.running {
                let m = prep.missing(player.tracks)
                if !m.isEmpty { prep.prepare(m) }
            }
        }
        .onChange(of: strength) { Haptic.select(); player.syncHaptics() }
        .sheet(isPresented: Binding(get: { prep.showSheet }, set: { prep.showSheet = $0 })) { PrepareSheet() }
    }
}

// MARK: - Prepare sheet

/// The glass sheet: progress while preparing, then how much is ready and the space used, then it closes by itself.
private struct PrepareSheet: View {
    @Environment(Player.self) private var player
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let prep = HapticPrep.shared
        VStack(spacing: 14) {
            if prep.finished {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(.green)
                    .symbolEffect(.bounce, value: prep.finished)
                Text("\(prep.readyCount(player.tracks)) songs ready").font(.title3.bold())
                Text("\(prep.bytes.formatted(.byteCount(style: .file))) used").foregroundStyle(.secondary)
            } else {
                Text("Preparing songs").font(.title3.bold())
                ProgressView(value: Double(prep.done), total: Double(max(prep.total, 1)))
                    .tint(.pulse)
                    .animation(.smooth, value: prep.done)
                Text(detail(prep))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                Button("Stop") { prep.stop() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .presentationDetents([.height(250)])
        .interactiveDismissDisabled(prep.running)
        // Keep the screen on while preparing (leaving the app pauses it).
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: phase) { _, p in
            if p == .background, prep.running {
                prep.pause()
            } else if p == .active, prep.paused {
                prep.prepare(prep.missing(player.tracks))
            }
        }
        .task(id: prep.finished) {
            guard prep.finished else { return }
            Haptic.success()
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled { prep.showSheet = false }
        }
    }

    private func detail(_ prep: HapticPrep) -> String {
        var s = "\(prep.done) of \(prep.total)"
        if let left = prep.secondsLeft {
            s += left < 60 ? " · under a minute" : " · about \(Int((left / 60).rounded())) min"
        } else {
            s += " · \(prep.currentTitle)"
        }
        return s
    }
}
