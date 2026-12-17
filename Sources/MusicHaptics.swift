import AudioToolbox
import CoreHaptics
import Foundation
import UIKit

/// Music Haptics, like Apple Music's (Settings → Accessibility → Music Haptics): taps on the kick and the snare and a soft
/// texture that follows how loud the song is. Apple's come from haptic tracks made for its catalog (iPhone 12 and later);
/// these are worked out live from the song file, so they work for every song and on any iPhone with a Taptic Engine.
///
/// Two ways to play them:
/// - On screen: Core Haptics, the full version (taps of any strength and sharpness, plus the texture).
/// - Screen off / in the background: Core Haptics is stopped by iOS there ("applicationSuspended"), but system sounds
///   keep working for an app that is playing audio. The Taptic Engine's own "peek" (1519) and "pop" (1520) system sounds
///   are used for the beats: two strengths, no texture. They follow the iPhone's vibration setting (Settings → Sounds &
///   Haptics), like every system haptic.
/// Everything runs on its own queue, about 40 times a second, never on the main thread.
final class MusicHaptics: @unchecked Sendable {
    static let shared = MusicHaptics()
    static let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics

    private let queue = DispatchQueue(label: "music-haptics", qos: .userInteractive)
    private let spectrum = Spectrum()
    private var timer: DispatchSourceTimer?
    private var engine: CHHapticEngine?
    private var running = false
    private var texture: CHHapticAdvancedPatternPlayer?
    /// Screen off or another app in front: system-sound taps instead of Core Haptics.
    private var background = false

    // Where the song is: `base` seconds at uptime `syncedAt`, moving at normal speed while playing.
    private var url: URL?
    private var base: TimeInterval = 0
    private var syncedAt: TimeInterval = 0

    // Beat tracking (dB). `peak` is the loudest lately, falling slowly, so quiet songs still get their beats.
    private var lowPrev: Float = -120, midPrev: Float = -120
    private var lowAvg: Float = -60, midAvg: Float = -60
    private var peak: Float = -40
    private var lastLow: TimeInterval = 0, lastMid: TimeInterval = 0, lastSystem: TimeInterval = 0

    /// The Taptic Engine starts a few milliseconds after the call: look that far ahead so taps land on the beat.
    private static let lead: TimeInterval = 0.02
    private static let tick = DispatchTimeInterval.milliseconds(25)
    /// System-sound taps can't come as fast as Core Haptics ones.
    private static let systemGap: TimeInterval = 0.15
    private static let peek: SystemSoundID = 1519, pop: SystemSoundID = 1520

    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.setBackground(true) }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.setBackground(false) }
        }
    }

    /// Follow `u` from `time` (the position you're hearing). Called on play, seek, song change and every 20 seconds.
    /// `inBackground`: the app's state right now, for a song started from the lock screen before any notification came.
    func follow(_ u: URL, at time: TimeInterval, inBackground: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            if inBackground != background { setBackground(inBackground) }
            if u != url {
                url = u
                lowPrev = -120; midPrev = -120; lowAvg = -60; midAvg = -60; peak = -40
            }
            // A jump back (seek, repeat) must not wait for the old "last hit" time to come round again.
            if abs(base + now - syncedAt - time) > 1 { lastLow = 0; lastMid = 0; lastSystem = 0 }
            base = time
            syncedAt = now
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
            stopEngine()
        }
    }

    private func setBackground(_ on: Bool) {
        background = on
        if on { stopEngine() } else if timer != nil { startEngine() }
    }

    // MARK: - Core Haptics (on screen)

    private func startEngine() {
        guard Self.supported else { return }
        if engine == nil {
            guard let e = try? CHHapticEngine() else { return }
            e.playsHapticsOnly = true
            e.isAutoShutdownEnabled = false
            // iOS stopped it (app in the background, audio service reset): started again on the next follow().
            e.stoppedHandler = { [weak self] _ in self?.queue.async { self?.running = false; self?.texture = nil } }
            e.resetHandler = { [weak self] in self?.queue.async { self?.running = false; self?.texture = nil } }
            engine = e
        }
        guard let engine else { return }
        if !running {
            do { try engine.start(); running = true } catch { return }
        }
        if texture == nil { texture = makeTexture(engine) }
    }

    private func stopEngine() {
        try? texture?.stop(atTime: CHHapticTimeImmediate)
        texture = nil
        if running { engine?.stop(completionHandler: nil) }
        running = false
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

    /// A beat: Core Haptics on screen, the Taptic Engine's peek/pop system sounds with the screen off.
    private func hit(_ intensity: Float, sharpness: Float, at t: TimeInterval) {
        if background {
            guard t - lastSystem >= Self.systemGap else { return }
            lastSystem = t
            AudioServicesPlaySystemSound(intensity >= 0.6 ? Self.pop : Self.peek)
            return
        }
        guard let engine, running else { return }
        let ev = CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ], relativeTime: 0)
        guard let pattern = try? CHHapticPattern(events: [ev], parameters: []) else { return }
        try? engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
    }

    // MARK: - Beats

    private func step() {
        guard let url else { return }
        let t = base + ProcessInfo.processInfo.systemUptime - syncedAt + Self.lead
        guard let db = spectrum.rawDB(url: url, at: t) else { return }
        func energy(_ r: ClosedRange<Int>) -> Float { 10 * log10(r.reduce(Float(0)) { $0 + pow(10, db[$1] / 10) } + 1e-12) }
        let low = energy(0...1)   // 40–180 Hz: kick and bass
        let mid = energy(3...4)   // 360–1500 Hz: snare and claps
        let all = energy(0...6)
        peak = max(all, peak - 0.03) // ~1.2 dB a second

        // A hit = a quick jump above the recent level, loud enough compared with the song (not a quiet bass line).
        let floor = peak - 24
        lowAvg += (low - lowAvg) * 0.08
        midAvg += (mid - midAvg) * 0.08
        if low - lowPrev > 2.5, low > lowAvg + 1.5, low > floor, t - lastLow > 0.12 {
            hit(min(1, max(0.35, (low - floor) / 18)), sharpness: 0.3, at: t)
            lastLow = t
        } else if mid - midPrev > 3, mid > midAvg + 2, mid > floor, t - lastMid > 0.1, t - lastLow > 0.06 {
            hit(min(0.75, max(0.25, (mid - floor) / 24)), sharpness: 0.8, at: t)
            lastMid = t
        }
        lowPrev = low
        midPrev = mid

        // The texture (on screen only): barely there in quiet parts, a soft buzz in loud ones.
        guard !background else { return }
        let level = min(1, max(0, (all - (peak - 30)) / 30))
        try? texture?.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl,
                                                               value: level * level * 0.35, relativeTime: 0)],
                                     atTime: CHHapticTimeImmediate)
    }
}
