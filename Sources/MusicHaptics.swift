import AudioToolbox
import CoreHaptics
import Foundation
import UIKit

/// Music Haptics, like Apple Music's: taps on the kick and snare, rumbles on 808s, accents on drops.
///
/// Prepared songs (HapticAnalyzer, once per song) play their saved track:
/// - On screen: Core Haptics, scheduled a few seconds ahead on the haptic engine's own clock, so every tap lands
///   exactly on its hit (no timer jitter). Seek, skip, pause and Strength changes reschedule at once.
/// - Screen off / in the background: iOS stops Core Haptics there, but system sounds keep working for an app that is
///   playing music. The Taptic Engine's own "peek" (1519) and "pop" (1520) taps play the stronger hits, each timed
///   to its exact moment. They follow the iPhone's vibration setting (Settings → Sounds & Haptics).
/// Songs not prepared yet use a live version (the song is analysed while it plays), so nothing is ever silent.
/// Everything runs on its own queue, never on the main thread.
final class MusicHaptics: @unchecked Sendable {
    static let shared = MusicHaptics()
    static let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics

    private let queue = DispatchQueue(label: "music-haptics", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var engine: CHHapticEngine?
    private var running = false
    private var lastStartTry: TimeInterval = 0
    /// Screen off or another app in front: system-sound taps instead of Core Haptics.
    private var background = false
    /// Strength setting: Light, Medium, Strong.
    private var gain: Float = 0.82

    // Where the song is: `base` seconds at uptime `syncedAt`, moving at normal speed while playing.
    private var url: URL?
    private var base: TimeInterval = 0
    private var syncedAt: TimeInterval = 0
    private var songNow: TimeInterval { base + ProcessInfo.processInfo.systemUptime - syncedAt }

    // Prepared track playback.
    private var track: HapticTrack?
    private var players: [CHHapticPatternPlayer] = []
    /// Song time already handed to the engine.
    private var scheduledUntil: TimeInterval = -1
    /// Screen off: the next tap to play (-1 = find it again).
    private var nextTap = -1
    private var lastSystem: TimeInterval = -10

    // Live version (songs not prepared yet).
    private let spectrum = Spectrum()
    private var texture: CHHapticAdvancedPatternPlayer?
    private var lowPrev: Float = -120, midPrev: Float = -120
    private var lowAvg: Float = -60, midAvg: Float = -60
    private var peak: Float = -40
    private var lastLow: TimeInterval = 0, lastMid: TimeInterval = 0

    /// The Taptic Engine starts a few milliseconds after the call: everything is sent that much early.
    private static let lead: TimeInterval = 0.015
    private static let tick = DispatchTimeInterval.milliseconds(25)
    /// System-sound taps can't come as fast as Core Haptics ones.
    private static let systemGap: TimeInterval = 0.15
    private static let peek: SystemSoundID = 1519, pop: SystemSoundID = 1520

    static func gain(forStrength s: Int) -> Float { [0.6, 0.82, 1][min(2, max(0, s))] }

    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.setBackground(true) }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.setBackground(false) }
        }
    }

    /// Follow `u` from `time` (the position you're hearing). Called on play, seek, song change, Strength change and
    /// every 20 seconds. `inBackground`: the app's state right now.
    func follow(_ u: URL, at time: TimeInterval, inBackground: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let strength = UserDefaults.standard.object(forKey: "musicHapticsStrength") as? Int ?? 1
        queue.async { [self] in
            if inBackground != background { setBackground(inBackground) }
            gain = Self.gain(forStrength: strength)
            if u != url {
                url = u
                track = HapticStore.load(u)
                lowPrev = -120; midPrev = -120; lowAvg = -60; midAvg = -60; peak = -40
            } else if track == nil {
                track = HapticStore.load(u) // prepared since
            }
            // A jump back (seek, repeat) must not wait for the old "last hit" time to come round again.
            if abs(songNow - time) > 1 { lastLow = 0; lastMid = 0 }
            base = time
            syncedAt = now
            resetSchedule()
            if !background { startEngine() }
            if timer == nil {
                let t = DispatchSource.makeTimerSource(queue: queue)
                t.schedule(deadline: .now(), repeating: Self.tick, leeway: .milliseconds(3))
                t.setEventHandler { [weak self] in self?.step() }
                t.resume()
                timer = t
            }
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            resetSchedule()
            stopEngine()
        }
    }

    /// A song was just prepared: if it's the one playing, switch from the live version to its track now.
    func trackReady(_ u: URL) {
        queue.async { [self] in
            guard u == url, track == nil, let t = HapticStore.load(u) else { return }
            track = t
            try? texture?.stop(atTime: CHHapticTimeImmediate)
            texture = nil
            resetSchedule()
        }
    }

    private func setBackground(_ on: Bool) {
        background = on
        resetSchedule()
        if on { stopEngine() } else if timer != nil { startEngine() }
    }

    private func resetSchedule() {
        for p in players { try? p.stop(atTime: CHHapticTimeImmediate) }
        players.removeAll()
        scheduledUntil = -1
        nextTap = -1
    }

    // MARK: - Engine

    private func startEngine() {
        guard Self.supported else { return }
        lastStartTry = ProcessInfo.processInfo.systemUptime
        if engine == nil {
            guard let e = try? CHHapticEngine() else { return }
            e.playsHapticsOnly = true
            e.isAutoShutdownEnabled = false
            // iOS stopped it (call, audio reset): started again by the next tick.
            e.stoppedHandler = { [weak self] _ in self?.queue.async { self?.engineLost() } }
            e.resetHandler = { [weak self] in self?.queue.async { self?.engineLost() } }
            engine = e
        }
        guard let engine, !running else { return }
        do { try engine.start(); running = true } catch {}
    }

    private func engineLost() {
        running = false
        texture = nil
        players.removeAll()
        scheduledUntil = -1
    }

    private func stopEngine() {
        try? texture?.stop(atTime: CHHapticTimeImmediate)
        texture = nil
        if running { engine?.stop(completionHandler: nil) }
        running = false
    }

    // MARK: - Every tick

    private func step() {
        guard url != nil else { return }
        if !background, !running {
            // Stopped by iOS: try again about once a second.
            guard ProcessInfo.processInfo.systemUptime - lastStartTry > 1 else { return }
            startEngine()
            guard running else { return }
        }
        if let track { playTrack(track) } else { playLive() }
    }

    // MARK: - Prepared track

    private func playTrack(_ tr: HapticTrack) {
        let now = songNow
        if background {
            if nextTap < 0 { nextTap = firstTap(tr, after: now) }
            while nextTap < tr.taps.count {
                let tap = tr.taps[nextTap]
                let due = tap.t - now - Self.lead
                if due > 0.03 { break }
                nextTap += 1
                let i = tap.i * gain
                guard due > -0.03, i >= 0.4 || tap.k == .kick || tap.k == .accent,
                      tap.t - lastSystem >= Self.systemGap else { continue }
                lastSystem = tap.t
                let sound = i >= 0.62 ? Self.pop : Self.peek
                queue.asyncAfter(deadline: .now() + max(0, due)) { AudioServicesPlaySystemSound(sound) }
            }
            return
        }
        guard let engine, running, scheduledUntil < now + 1.5 else { return }
        let from = max(scheduledUntil, now + 0.02), to = now + 4
        scheduledUntil = to
        var events: [CHHapticEvent] = []
        func p(_ id: CHHapticEvent.ParameterID, _ v: Float) -> CHHapticEventParameter { CHHapticEventParameter(parameterID: id, value: v) }
        for tap in tr.taps where tap.t >= from && tap.t < to {
            let i = min(1, tap.i * gain)
            guard i >= 0.12 else { continue }
            events.append(CHHapticEvent(eventType: .hapticTransient, parameters: [p(.hapticIntensity, i), p(.hapticSharpness, tap.s)],
                                        relativeTime: tap.t - from))
        }
        for r in tr.rumbles where r.t >= from && r.t < to {
            let i = min(1, r.i * gain)
            guard i >= 0.12 else { continue }
            events.append(CHHapticEvent(eventType: .hapticContinuous,
                                        parameters: [p(.hapticIntensity, i), p(.hapticSharpness, r.s), p(.attackTime, 0),
                                                     p(.decayTime, Float(r.d)), p(.sustained, 0)],
                                        relativeTime: r.t - from, duration: r.d))
        }
        if !tr.texture.isEmpty {
            let step = HapticTrack.textureStep
            var k = Int(from / step)
            while k < tr.texture.count, Double(k) * step < to {
                let start = max(Double(k) * step, from)
                let i = tr.texture[k] * gain * 0.35
                if i >= 0.05 {
                    events.append(CHHapticEvent(eventType: .hapticContinuous, parameters: [p(.hapticIntensity, i), p(.hapticSharpness, 0.2)],
                                                relativeTime: start - from, duration: Double(k + 1) * step - start))
                }
                k += 1
            }
        }
        guard !events.isEmpty, let pattern = try? CHHapticPattern(events: events, parameters: []),
              let player = try? engine.makePlayer(with: pattern) else { return }
        // On the engine's own clock: `from` is this far ahead of what you're hearing now.
        try? player.start(atTime: engine.currentTime + max(0, from - now - Self.lead))
        players.append(player)
        if players.count > 4 { players.removeFirst() }
    }

    private func firstTap(_ tr: HapticTrack, after t: TimeInterval) -> Int {
        var a = 0, b = tr.taps.count
        while a < b {
            let m = (a + b) / 2
            if tr.taps[m].t < t { a = m + 1 } else { b = m }
        }
        return a
    }

    // MARK: - Live version (not prepared yet)

    private func playLive() {
        guard let url else { return }
        let t = songNow + Self.lead
        guard let db = spectrum.rawDB(url: url, at: t) else { return }
        func energy(_ r: ClosedRange<Int>) -> Float { 10 * log10(r.reduce(Float(0)) { $0 + pow(10, db[$1] / 10) } + 1e-12) }
        let low = energy(0...1)   // 40–180 Hz: kick and bass
        let mid = energy(3...4)   // 360–1500 Hz: snare and claps
        let all = energy(0...6)
        peak = max(all, peak - 0.03) // ~1.2 dB a second

        let floor = peak - 24
        lowAvg += (low - lowAvg) * 0.08
        midAvg += (mid - midAvg) * 0.08
        if low - lowPrev > 2.5, low > lowAvg + 1.5, low > floor, t - lastLow > 0.12 {
            liveHit(min(1, max(0.35, (low - floor) / 18)), sharpness: 0.3, at: t)
            lastLow = t
        } else if mid - midPrev > 3, mid > midAvg + 2, mid > floor, t - lastMid > 0.1, t - lastLow > 0.06 {
            liveHit(min(0.75, max(0.25, (mid - floor) / 24)), sharpness: 0.8, at: t)
            lastMid = t
        }
        lowPrev = low
        midPrev = mid

        guard !background, let engine, running else { return }
        if texture == nil { texture = makeTexture(engine) }
        let level = min(1, max(0, (all - (peak - 30)) / 30))
        try? texture?.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl,
                                                               value: level * level * 0.35 * gain, relativeTime: 0)],
                                     atTime: CHHapticTimeImmediate)
    }

    private func liveHit(_ intensity: Float, sharpness: Float, at t: TimeInterval) {
        let i = min(1, intensity * gain)
        if background {
            guard t - lastSystem >= Self.systemGap else { return }
            lastSystem = t
            AudioServicesPlaySystemSound(i >= 0.6 ? Self.pop : Self.peek)
            return
        }
        guard let engine, running else { return }
        let ev = CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: i),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ], relativeTime: 0)
        guard let pattern = try? CHHapticPattern(events: [ev], parameters: []) else { return }
        try? engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
    }

    /// One long, looping soft vibration whose strength is turned up and down with the music.
    private func makeTexture(_ engine: CHHapticEngine) -> CHHapticAdvancedPatternPlayer? {
        let ev = CHHapticEvent(eventType: .hapticContinuous, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.15),
        ], relativeTime: 0, duration: 30)
        guard let pattern = try? CHHapticPattern(events: [ev], parameters: []),
              let p = try? engine.makeAdvancedPlayer(with: pattern) else { return nil }
        p.loopEnabled = true
        try? p.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: 0, relativeTime: 0)],
                              atTime: CHHapticTimeImmediate)
        try? p.start(atTime: CHHapticTimeImmediate)
        return p
    }
}
