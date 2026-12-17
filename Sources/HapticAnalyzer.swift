import Accelerate
import AVFoundation
import Foundation

// MARK: - A prepared song

/// One song's Music Haptics, worked out once from the whole file (HapticAnalyzer) and played in step with the music.
struct HapticTrack: Codable, Sendable {
    /// Bump when the analysis changes: older tracks then count as "not ready" and are prepared again.
    static let version = 5
    /// Seconds between two `texture` values.
    static let textureStep = 0.1

    enum Kind: UInt8, Codable, Sendable { case kick, snare, hat, note, accent }

    /// A tap: `t` seconds into the song, intensity `i` (before the Strength setting), sharpness `s`.
    struct Tap: Codable, Sendable {
        var t: Double
        var i: Float
        var s: Float
        var k: Kind
    }

    /// A felt bass note (808): starts at `i` and fades out over `d` seconds.
    struct Rumble: Codable, Sendable {
        var t: Double
        var d: Double
        var i: Float
        var s: Float
    }

    var duration: Double
    /// Beats per minute, 0 if the song has no steady beat.
    var tempo: Double
    var taps: [Tap]
    var rumbles: [Rumble]
    /// Songs without drums only: a soft level (0...1) every `textureStep` seconds. Empty otherwise.
    var texture: [Float]
}

// MARK: - Saved tracks

/// Prepared tracks live in Application Support/Haptics (iOS never clears it), left out of iCloud backup (they can be
/// made again). The file name holds the song's file name, the analysis version and the file size, so a replaced file
/// or a newer analysis simply finds no track and is prepared again.
enum HapticStore {
    static let folder: URL = {
        var d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Haptics", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? d.setResourceValues(v)
        return d
    }()

    private static func size(_ song: URL) -> Int {
        (try? song.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
    }

    static func file(for song: URL) -> URL {
        folder.appendingPathComponent("\(song.lastPathComponent).v\(HapticTrack.version).\(size(song)).haptics",
                                      isDirectory: false)
    }

    static func isReady(_ song: URL) -> Bool { FileManager.default.fileExists(atPath: file(for: song).path) }

    static func load(_ song: URL) -> HapticTrack? {
        guard let d = try? Data(contentsOf: file(for: song)) else { return nil }
        return try? PropertyListDecoder().decode(HapticTrack.self, from: d)
    }

    static func save(_ track: HapticTrack, for song: URL) {
        forget(song.lastPathComponent) // an older version of this song's track
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        guard let d = try? e.encode(track) else { return }
        try? d.write(to: file(for: song), options: .atomic)
    }

    /// A deleted or replaced song's track goes too.
    static func forget(_ name: String) {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where f.hasPrefix(name + ".v") {
            try? fm.removeItem(at: folder.appendingPathComponent(f, isDirectory: false))
        }
    }

    static func bytes() -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        var total: Int64 = 0
        for f in files {
            let size = (try? f.resourceValues(forKeys: Set(keys)).totalFileAllocatedSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}

// MARK: - Analysis

/// Works out a song's haptics once, as precisely as the file allows (time doesn't matter much: it runs once per song).
///
/// 1. The whole song is read at its own sample rate. A short spectrum every 128 samples (~3 ms) feeds the drum and
///    melody detection; the low end (35–150 Hz) and the "body" (above 200 Hz) are also followed as fine loudness
///    curves every 32 samples (~0.7 ms), which place each hit on its exact attack.
/// 2. The spectrum is split into hits and held notes (harmonic/percussive separation by median filtering, soft masks),
///    so vocals and melodies don't pass for drums.
/// 3. Kicks come from sharp rises of the low end, snares/claps from the hits part between 150 Hz and 5 kHz, hi-hats
///    from 6–16 kHz, and note attacks (for songs without drums) from the held part.
/// 4. A beat tracker finds the tempo and every beat: hits on the beat (and the bar's first beat) get a little more,
///    weak ticks off the grid go.
/// 5. Long low notes after a kick (808s) become rumbles that fade with the note; big drops get an accent.
/// 6. Strengths are set against the song's own range (quiet old masters feel as full as loud new ones), louder
///    sections feel a little stronger, and there are never more than 8 taps a second.
enum HapticAnalyzer {
    private static let n = 1024
    private static let log2n = vDSP_Length(10)
    private static let hop = 128
    private static let block = 32

    /// Analyses and saves. False if the file couldn't be read (or the work was stopped).
    static func prepare(_ url: URL) -> Bool {
        guard let t = analyze(url), !Task.isCancelled else { return false }
        HapticStore.save(t, for: url)
        return true
    }

    static func analyze(_ url: URL) -> HapticTrack? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let fmt = file.processingFormat
        let sr = fmt.sampleRate
        let length = Int(file.length)
        let chans = Int(fmt.channelCount)
        guard sr >= 8000, length > Int(sr), chans > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1 << 16),
              let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }
        let duration = Double(length) / sr

        // Spectrum bands: 40 log-spaced from 30 Hz, each at least one FFT bin wide.
        let binHz = sr / Double(n)
        let top = min(16000, sr * 0.47)
        var lo: [Int] = [], hi: [Int] = [], hz: [Double] = []
        var edge = 1
        for b in 0..<40 {
            let f0 = 30 * pow(top / 30, Double(b) / 40), f1 = 30 * pow(top / 30, Double(b + 1) / 40)
            let l = max(edge, Int(f0 / binHz)), h = max(l + 1, Int(f1 / binHz))
            guard h <= n / 2 else { break }
            lo.append(l)
            hi.append(h)
            hz.append(Double(l + h) / 2 * binHz)
            edge = h
        }
        let nb = lo.count
        guard nb > 8,
              var lowFilter = vDSP.Biquad(coefficients: rbj(lowPass: false, 35, sr) + rbj(lowPass: true, 150, sr)
                                              + rbj(lowPass: true, 150, sr),
                                          channelCount: 1, sectionCount: 3, ofType: Float.self),
              var bodyFilter = vDSP.Biquad(coefficients: rbj(lowPass: false, 200, sr) + rbj(lowPass: false, 200, sr),
                                           channelCount: 1, sectionCount: 2, ofType: Float.self) else { return nil }

        // MARK: Read the whole song once
        var lowSq: [Float] = [], bodySq: [Float] = [], lowCarry: [Float] = [], bodyCarry: [Float] = []
        lowSq.reserveCapacity(length / block + 2)
        bodySq.reserveCapacity(length / block + 2)
        var spec: [Float] = []
        spec.reserveCapacity((length / hop + 2) * nb)
        var pending: [Float] = []
        // The low band at 1/16 of the sample rate (plenty below 150 Hz): for telling a new 808 note from a held one.
        var bass: [Float] = []
        bass.reserveCapacity(length / 16 + 2)
        var bassPhase = 0
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        var frame = [Float](repeating: 0, count: n)
        var re = [Float](repeating: 0, count: n / 2)
        var im = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)

        while file.framePosition < file.length {
            if Task.isCancelled { return nil }
            do { try file.read(into: buf) } catch { break }
            let m = Int(buf.frameLength)
            guard m > 0, let ch = buf.floatChannelData else { break }
            var mono = [Float](repeating: 0, count: m)
            mono.withUnsafeMutableBufferPointer { p in
                guard let base = p.baseAddress else { return }
                for c in 0..<chans { vDSP_vadd(base, 1, ch[c], 1, base, 1, vDSP_Length(m)) }
                var k = 1 / Float(chans)
                vDSP_vsmul(base, 1, &k, base, 1, vDSP_Length(m))
            }
            let lowBand = lowFilter.apply(input: mono)
            blocks(lowBand, carry: &lowCarry, into: &lowSq)
            var q = bassPhase
            while q < lowBand.count { bass.append(lowBand[q]); q += 16 }
            bassPhase = q - lowBand.count
            blocks(bodyFilter.apply(input: mono), carry: &bodyCarry, into: &bodySq)

            pending += mono
            var start = 0
            while start + n <= pending.count {
                pending.withUnsafeBufferPointer { p in
                    vDSP_vmul(p.baseAddress! + start, 1, window, 1, &frame, 1, vDSP_Length(n))
                }
                re.withUnsafeMutableBufferPointer { rp in
                    im.withUnsafeMutableBufferPointer { ip in
                        var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                        frame.withUnsafeBufferPointer { fp in
                            fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                                vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                            }
                        }
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                        mags.withUnsafeMutableBufferPointer { vDSP_zvmags(&split, 1, $0.baseAddress!, 1, vDSP_Length(n / 2)) }
                    }
                }
                mags.withUnsafeBufferPointer { mp in
                    for b in 0..<nb {
                        var s: Float = 0
                        vDSP_sve(mp.baseAddress! + lo[b], 1, &s, vDSP_Length(hi[b] - lo[b]))
                        spec.append(s)
                    }
                }
                start += hop
            }
            if start > 0 { pending.removeFirst(start) }
        }

        let frames = spec.count / nb
        guard frames > 200, lowSq.count > 200, bodySq.count > 200, !Task.isCancelled else { return nil }
        let fineStep = Double(hop) / sr, envStep = Double(block) / sr
        let peakE = spec.max() ?? 0
        guard peakE > 0 else { return nil }
        let floorE = peakE * 1e-7

        // MARK: Hits vs held notes (median filtering on a 4× coarser grid, soft masks)
        let factor = 4, coarseCount = frames / factor
        guard coarseCount > 20 else { return nil }
        var coarse = [Float](repeating: 0, count: coarseCount * nb)
        for c in 0..<coarseCount {
            for b in 0..<nb {
                var s: Float = 0
                for j in 0..<factor { s += spec[(c * factor + j) * nb + b] }
                coarse[c * nb + b] = (s / Float(factor)).squareRoot()
            }
        }
        var mask = [Float](repeating: 0.5, count: coarseCount * nb) // share of each cell that is "hit"
        var win: [Float] = []
        win.reserveCapacity(17)
        for c in 0..<coarseCount {
            if c % 2000 == 0, Task.isCancelled { return nil }
            for b in 0..<nb {
                win.removeAll(keepingCapacity: true)
                for cc in max(0, c - 8)...min(coarseCount - 1, c + 8) { win.append(coarse[cc * nb + b]) }
                win.sort()
                let held = win[win.count / 2]
                win.removeAll(keepingCapacity: true)
                for bb in max(0, b - 3)...min(nb - 1, b + 3) { win.append(coarse[c * nb + bb]) }
                win.sort()
                let hit = win[win.count / 2]
                mask[c * nb + b] = hit * hit / (held * held + hit * hit + 1e-24)
            }
        }
        var hitDB = [Float](repeating: 0, count: frames * nb), heldDB = hitDB
        for f in 0..<frames {
            let c = min(coarseCount - 1, f / factor)
            for b in 0..<nb {
                let e = spec[f * nb + b], m = mask[c * nb + b]
                hitDB[f * nb + b] = 10 * log10(max(e * m, floorE))
                heldDB[f * nb + b] = 10 * log10(max(e * (1 - m), floorE))
            }
        }
        if Task.isCancelled { return nil }

        func bands(_ a: Double, _ z: Double) -> Range<Int> {
            let idx = hz.indices.filter { hz[$0] >= a && hz[$0] < z }
            guard let first = idx.first, let last = idx.last else { return 0..<0 }
            return first..<(last + 1)
        }
        /// Rise of each band against ~9 ms earlier (and its neighbours, so vibrato and slides don't count as hits).
        func flux(_ L: [Float], _ r: Range<Int>) -> [Float] {
            var out = [Float](repeating: 0, count: frames)
            let lag = 3
            guard !r.isEmpty, frames > lag else { return out }
            for f in lag..<frames {
                var s: Float = 0
                let pf = (f - lag) * nb, cf = f * nb
                for b in r {
                    let prev = max(L[pf + max(0, b - 1)], L[pf + b], L[pf + min(nb - 1, b + 1)])
                    let d = L[cf + b] - prev
                    if d > 0 { s += d }
                }
                out[f] = s / Float(r.count)
            }
            return out
        }
        func frameTime(_ f: Int) -> Double { (Double(f * hop) + Double(n) / 2) / sr }

        // MARK: Kicks (low end, placed on the exact attack)
        let lowDB = decibels(trailing(lowSq, 16)), bodyDB = decibels(trailing(bodySq, 8))
        let rise = max(1, Int(0.012 / envStep))
        var kickODF = [Float](repeating: 0, count: lowDB.count)
        for i in rise..<lowDB.count { kickODF[i] = max(0, lowDB[i] - lowDB[i - rise]) }
        let lowTop = percentile(lowDB, 0.99)
        var kicks: [(t: Double, level: Float)] = []
        let bassRate = sr / 16
        for p in pick(kickODF, step: envStep, gap: 0.09, delta: 0.22) where kickODF[p] >= 3 {
            // Loud enough = its peak (not the middle of its rise) within 18 dB of the song's loudest bass. Measuring
            // mid-rise threw away big 808s coming out of silence (Sprinter 62.3 s); 22 dB let low bleed through (Gas).
            guard (lowDB[p...min(lowDB.count - 1, p + Int(0.06 / envStep))].max() ?? -200) > lowTop - 18 else { continue }
            // A small rise (3–6 dB) is a new 808 note cutting off the last one at about the same loudness (drill,
            // trap). It counts when it clearly beats the ripple of the half second before it, so a ringing bass
            // doesn't tap on its own wobble. (A 6 dB minimum missed every second 808 in a row.)
            let small = kickODF[p] < 6
            if small {
                let a = max(0, p - Int(0.5 / envStep)), b = max(a + 1, p - Int(0.05 / envStep))
                guard kickODF[p] >= 3 * percentile(Array(kickODF[a..<b]), 0.9) else { continue }
            }
            var on = riseStart(lowDB, peak: p, back: Int(0.04 / envStep))
            // A modest rise inside a held 808 is only a new note if the pitch jumps up (808s start high and glide
            // down). Same pitch = the note wobbling; lower = the end of its glide. Tested on "Gas": 20 bass taps in
            // 10 s became the 7 real notes.
            if kickODF[p] < 10 {
                let t = Double(on) * envStep
                let before = bassPitch(bass, rate: bassRate, at: t - 0.11, setup: setup)
                let after = bassPitch(bass, rate: bassRate, at: t + 0.02, setup: setup)
                guard before > 0, after > before * 1.08 else { continue }
            }
            if small {
                // The new note starts where the old one was cut: the dip right before the rise.
                let a = max(0, on - Int(0.02 / envStep))
                var m = on
                for j in a...on where lowDB[j] < lowDB[m] { m = j }
                if lowDB[on] - lowDB[m] >= 1 { on = m }
            }
            let end = min(lowDB.count - 1, on + Int(0.06 / envStep))
            kicks.append((Double(on) * envStep, lowDB[on...end].max() ?? lowDB[p]))
        }

        // MARK: Snares and claps
        // Snares and claps hit the whole top of the spectrum at once; rap and melodies only parts of it. So: the
        // rise of the hit part across 1.5–14 kHz, weighted by how many of those bands rise together. Tested on
        // "Gas": 5 "snares" a second (mostly syllables) became 2.5, on the song's drum pattern.
        let high = bands(1500, 14000)
        var snareODF = [Float](repeating: 0, count: frames), broad = [Float](repeating: 0, count: frames)
        if !high.isEmpty {
            for f in 3..<frames {
                var sum: Float = 0, rising = 0
                let pf = (f - 3) * nb, cf = f * nb
                for b in high {
                    let prev = max(hitDB[pf + max(0, b - 1)], hitDB[pf + b], hitDB[pf + min(nb - 1, b + 1)])
                    let d = hitDB[cf + b] - prev
                    if d > 0 { sum += d }
                    if d > 3 { rising += 1 }
                }
                let share = Float(rising) / Float(high.count)
                broad[f] = share
                snareODF[f] = sum / Float(high.count) * share * share
            }
        }
        let bodyTop = percentile(bodyDB, 0.99)
        let near = Int(0.02 / envStep)
        var snares: [(t: Double, v: Float)] = []
        for p in pick(snareODF, step: fineStep, gap: 0.1, delta: 0.3) where broad[p] >= 0.4 {
            let ei = min(bodyDB.count - 1, Int(frameTime(p) / envStep))
            var pk = ei
            for j in max(0, ei - near)...min(bodyDB.count - 1, ei + near) where bodyDB[j] > bodyDB[pk] { pk = j }
            guard bodyDB[pk] > bodyTop - 26 else { continue }
            let on = riseStart(bodyDB, peak: pk, back: Int(0.03 / envStep))
            snares.append((Double(on) * envStep, snareODF[p]))
        }
        if Task.isCancelled { return nil }

        // MARK: Hi-hats and note attacks
        let hatODF = flux(hitDB, bands(6000, 16000))
        let hats = pick(hatODF, step: fineStep, gap: 0.06, delta: 0.3).map { (t: max(0, frameTime($0) - 0.01), v: hatODF[$0]) }
        let noteODF = flux(heldDB, bands(200, 4000))
        let notes = pick(noteODF, step: fineStep, gap: 0.1, delta: 0.25).map { (t: max(0, frameTime($0) - 0.01), v: noteODF[$0]) }

        // MARK: Loudness every 0.1 s: sections and drops
        let per = max(1, Int(HapticTrack.textureStep / fineStep))
        var loud: [Float] = []
        var f0 = 0
        while f0 < frames {
            let f1 = min(frames, f0 + per)
            var s: Float = 0
            for g in f0..<f1 { for b in 0..<nb { s += spec[g * nb + b] } }
            loud.append(10 * log10(max(s / Float(f1 - f0), floorE)))
            f0 = f1
        }
        var cum = [Double](repeating: 0, count: loud.count + 1)
        for i in loud.indices { cum[i + 1] = cum[i] + pow(10, Double(loud[i]) / 10) }
        func avgDB(_ a: Int, _ z: Int) -> Float {
            let a = max(0, a), z = min(loud.count, z)
            guard z > a else { return -200 }
            return Float(10 * log10((cum[z] - cum[a]) / Double(z - a) + 1e-30))
        }
        let sectionDB = loud.indices.map { avgDB($0 - 15, $0 + 15) } // 3 s around each point
        let loudRef = percentile(sectionDB, 0.9)
        func sectionGain(_ t: Double) -> Float {
            let i = min(sectionDB.count - 1, max(0, Int(t / HapticTrack.textureStep)))
            return 0.82 + 0.18 * clamp((sectionDB[i] - (loudRef - 10)) / 10)
        }
        var drops: [Double] = []
        if loud.count > 40 {
            for i in 30..<(loud.count - 10) {
                let after = avgDB(i, i + 10), before = avgDB(i - 30, i - 10)
                let t = Double(i) * HapticTrack.textureStep
                if after - before > 7, after > loudRef - 4, t - (drops.last ?? -100) > 8 { drops.append(t) }
            }
        }

        // MARK: Taps, set against the song's own range
        let snareN = spread(snares.map { $0.v })
        let hatN = spread(hats.map { $0.v }), noteN = spread(notes.map { $0.v })
        // Bass strength from its real level against the song's loudest bass: a soft low hit feels soft.
        var taps: [HapticTrack.Tap] = kicks.map {
            HapticTrack.Tap(t: $0.t, i: 0.3 + 0.7 * clamp(($0.level - (lowTop - 24)) / 22), s: 0.28, k: .kick)
        }
        let kickTimes = kicks.map { $0.t }
        for s in snares {
            // Kick and snare together (layered hit): one firmer, crisper tap.
            if let j = nearest(kickTimes, s.t), abs(kickTimes[j] - s.t) < 0.025 {
                taps[j].s = 0.45
                continue
            }
            taps.append(HapticTrack.Tap(t: s.t, i: 0.32 + 0.43 * snareN(s.v), s: 0.85, k: .snare))
        }
        let noDrums = Double(kicks.count + snares.count) / (duration / 60) < 24
        if noDrums {
            for x in notes { taps.append(HapticTrack.Tap(t: x.t, i: 0.28 + 0.32 * noteN(x.v), s: 0.6, k: .note)) }
        } else if Double(hats.count) / duration < 5 {
            // Fast hi-hat rolls would just buzz: only calmer ones become tiny ticks.
            for h in hats { taps.append(HapticTrack.Tap(t: h.t, i: 0.16 + 0.06 * hatN(h.v), s: 1, k: .hat)) }
        }
        for i in taps.indices { taps[i].i *= sectionGain(taps[i].t) }
        taps.sort { $0.t < $1.t }

        // MARK: Beat grid
        let (tempo, beats) = beatGrid(kicks.map { $0.t }, snares.map { $0.t }, hats.map { $0.t }, duration)
        if tempo > 0, beats.count > 8 {
            var phase = [Float](repeating: 0, count: 4)
            for tap in taps where tap.k == .kick {
                if let j = nearest(beats, tap.t), abs(beats[j] - tap.t) < 0.05 { phase[j % 4] += tap.i }
            }
            let downbeat = phase.indices.max { phase[$0] < phase[$1] } ?? 0
            let sixteenth = 60 / tempo / 4
            for i in taps.indices {
                guard let j = nearest(beats, taps[i].t) else { continue }
                let off = taps[i].t - beats[j]
                if abs(off) < 0.04 { taps[i].i *= j % 4 == downbeat ? 1.12 : 1.06 }
                if taps[i].k == .hat || taps[i].k == .note, taps[i].i < 0.35 {
                    let q = off / sixteenth
                    if abs(q - q.rounded()) * sixteenth > 0.045 { taps[i].i = 0 }
                }
            }
        }

        // MARK: Parts without bass (intros, breakdowns)
        // No bass within 2 s: rap consonants easily pass for snares there, and with nothing else it feels empty.
        // So snares must be strong and on the 16th grid, and a soft tap from the music marks the beat (every beat,
        // or every second beat above 100 BPM), with a gentle swell underneath. Tested: Sprinter's breakdown went
        // from 3.4 random "snares" a second to 1.5 real ones plus a steady soft pulse; Gas's intro got its pulse.
        let lowTimes = kicks.map { $0.t }
        func bassless(_ t: Double) -> Bool {
            guard let j = nearest(lowTimes, t) else { return true }
            return abs(lowTimes[j] - t) > 2
        }
        if !noDrums {
            let snareMid = percentile(taps.filter { $0.k == .snare }.map { $0.i }, 0.5)
            let sixteenth = tempo > 0 ? 60 / tempo / 4 : 0
            for i in taps.indices where taps[i].k == .snare && bassless(taps[i].t) {
                var keep = taps[i].i >= snareMid
                if keep, tempo > 0, let j = nearest(beats, taps[i].t) {
                    let q = (taps[i].t - beats[j]) / sixteenth
                    keep = abs(q - q.rounded()) * sixteenth < 0.03
                }
                if !keep { taps[i].i = 0 }
            }
            if tempo > 0 {
                let every = tempo > 100 ? 2 : 1
                let noteTimes = notes.map { $0.t }
                for (j, b) in beats.enumerated() where j % every == 0 && bassless(b) {
                    guard let n = nearest(noteTimes, b), abs(noteTimes[n] - b) < 0.045 else { continue }
                    taps.append(HapticTrack.Tap(t: notes[n].t, i: 0.25 + 0.25 * noteN(notes[n].v), s: 0.5, k: .note))
                }
                taps.sort { $0.t < $1.t }
            }
        }

        // MARK: Drops
        for d in drops {
            if let j = taps.indices.first(where: { taps[$0].k == .kick && taps[$0].t >= d - 0.15 && taps[$0].t <= d + 0.6 }) {
                taps[j].i = 1
                taps[j].k = .accent
            }
        }

        // MARK: 808s: a rumble that fades with the note
        var rumbles: [HapticTrack.Rumble] = []
        let lows = taps.filter { $0.k == .kick || $0.k == .accent }
        for (x, hit) in lows.enumerated() {
            let on = Int(hit.t / envStep)
            guard on < lowDB.count else { continue }
            var pk = on
            for j in on...min(lowDB.count - 1, on + Int(0.08 / envStep)) where lowDB[j] > lowDB[pk] { pk = j }
            let next = x + 1 < lows.count ? Int(lows[x + 1].t / envStep) - 1 : Int.max
            let stop = min(lowDB.count - 1, on + Int(2.5 / envStep), next)
            var e = pk
            while e < stop, lowDB[e] > lowDB[pk] - 18 { e += 1 }
            let d = Double(e - on) * envStep
            if d >= 0.2 {
                rumbles.append(HapticTrack.Rumble(t: hit.t + 0.015, d: d, i: min(1, hit.i) * 0.7, s: 0.1))
            } else if hit.k == .accent {
                rumbles.append(HapticTrack.Rumble(t: hit.t + 0.015, d: 0.4, i: 0.8, s: 0.12))
            }
        }
        // Songs whose bass never stops: softer rumbles, so the beat still stands out.
        if rumbles.reduce(0, { $0 + $1.d }) / duration > 0.6 {
            for i in rumbles.indices { rumbles[i].i *= 0.65 }
        }

        // MARK: Density: the strongest win, never closer than 70 ms, at most 8 a second
        var kept: [HapticTrack.Tap] = []
        for tap in taps.filter({ $0.i >= 0.12 }).sorted(by: { $0.i > $1.i }) {
            let gap = tap.k == .hat || tap.k == .note ? 0.09 : 0.07
            if !kept.contains(where: { abs($0.t - tap.t) < gap }) { kept.append(tap) }
        }
        var perSecond: [Int: [HapticTrack.Tap]] = [:]
        for tap in kept { perSecond[Int(tap.t), default: []].append(tap) }
        taps = perSecond.values.flatMap { $0.prefix(8) }.sorted { $0.t < $1.t }
        for i in taps.indices { taps[i].i = min(1, taps[i].i) }

        // MARK: Texture for songs without drums
        // Texture: the whole song without drums, else only the parts without bass.
        let ref = percentile(loud, 0.95)
        var texture = loud.indices.map { k -> Float in
            let t = Double(k) * HapticTrack.textureStep
            return noDrums || bassless(t) ? pow(clamp((loud[k] - (ref - 30)) / 30), 1.5) : 0
        }
        if !texture.contains(where: { $0 >= 0.05 }) { texture = [] }

        return HapticTrack(duration: duration, tempo: tempo, taps: taps,
                           rumbles: rumbles.sorted { $0.t < $1.t }, texture: texture)
    }

    // MARK: - Beat tracking

    /// Tempo and every beat, from the hits found (kicks, snares, hi-hats): a tempo scores by how well the rhythm
    /// repeats after 1, 2 and 4 beats (a single lag mixed up triplets: Sprinter came out at 93 instead of 139),
    /// then a beat tracker places every beat (dynamic programming over the whole song). Tempo 0 = no steady beat.
    private static func beatGrid(_ kicks: [Double], _ snares: [Double], _ hats: [Double],
                                 _ duration: Double) -> (Double, [Double]) {
        let fps = 100.0
        let count = Int(duration * fps)
        guard count > 400 else { return (0, []) }
        var raw = [Double](repeating: 0, count: count)
        for (list, w) in [(kicks, 1.0), (snares, 0.8), (hats, 0.3)] {
            for t in list {
                let j = Int(t * fps)
                if j >= 0, j < count { raw[j] += w }
            }
        }
        // Smoothed (Gaussian, 20 ms), so hits a few ms off still line up.
        let kernel = (-6...6).map { exp(-0.5 * Double($0 * $0) / 4) }
        var oe = [Double](repeating: 0, count: count)
        for i in 0..<count where raw[i] > 0 {
            for (k, g) in kernel.enumerated() {
                let j = i + k - 6
                if j >= 0, j < count { oe[j] += raw[i] * g }
            }
        }
        let mean = oe.reduce(0, +) / Double(count)
        let z = oe.map { $0 - mean }
        let maxLag = Int(4 * fps * 60 / 60) + 2
        var ac = [Double](repeating: 0, count: maxLag + 1)
        z.withUnsafeBufferPointer { p in
            for lag in 0...maxLag where lag < count {
                var v = 0.0
                vDSP_dotprD(p.baseAddress!, 1, p.baseAddress! + lag, 1, &v, vDSP_Length(count - lag))
                ac[lag] = v
            }
        }
        guard ac[0] > 0 else { return (0, []) }
        func at(_ lag: Double) -> Double {
            let i = Int(lag), f = lag - Double(i)
            guard i + 1 < ac.count else { return 0 }
            return (ac[i] * (1 - f) + ac[i + 1] * f) / ac[0]
        }
        func score(_ bpm: Double) -> Double {
            let lag = fps * 60 / bpm
            return at(lag) + 0.5 * at(2 * lag) + 0.25 * at(4 * lag)
        }
        var bpm = 60.0, best = -Double.infinity
        for b in stride(from: 60.0, through: 180.0, by: 0.5) where score(b) > best {
            best = score(b)
            bpm = b
        }
        guard best >= 0.15 else { return (0, []) }
        // Half-time feel (drill at 70): beats at the full tempo when it fits almost as well.
        if bpm * 2 <= 180, score(bpm * 2) >= 0.8 * best { bpm *= 2 }

        let period = fps * 60 / bpm
        let pMin = max(1, Int(period / 2)), pMax = Int(period * 2)
        var total = oe
        var back = [Int](repeating: -1, count: count)
        for t in 0..<count {
            let hi = t - pMin
            guard hi >= 0 else { continue }
            var bs = -Double.infinity, bp = -1
            for p in max(0, t - pMax)...hi {
                let d = log(Double(t - p) / period)
                let c = total[p] - 100 * d * d
                if c > bs { bs = c; bp = p }
            }
            if bp >= 0 { total[t] += bs; back[t] = bp }
        }
        var t = (max(0, count - pMax)..<count).max { total[$0] < total[$1] } ?? count - 1
        var beats: [Double] = []
        while t >= 0 {
            beats.append(Double(t) / fps)
            t = back[t]
        }
        return (bpm, Array(beats.reversed()))
    }

    // MARK: - Helpers

    /// The bass note's pitch (30–160 Hz) in a 93 ms window starting at `t`, from the low band kept at 1/16 rate.
    /// 0 if outside the song. Zero-padded FFT plus parabolic interpolation: about 1 Hz accurate.
    private static func bassPitch(_ x: [Float], rate: Double, at t: Double, setup: FFTSetup) -> Double {
        let w = 256, i = Int(t * rate)
        guard i >= 0, i + w <= x.count else { return 0 }
        var hann = [Float](repeating: 0, count: w)
        vDSP_hann_window(&hann, vDSP_Length(w), Int32(vDSP_HANN_NORM))
        var buf = [Float](repeating: 0, count: n)
        x.withUnsafeBufferPointer { p in vDSP_vmul(p.baseAddress! + i, 1, hann, 1, &buf, 1, vDSP_Length(w)) }
        var re = [Float](repeating: 0, count: n / 2), im = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                buf.withUnsafeBufferPointer { bp in
                    bp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                mags.withUnsafeMutableBufferPointer { vDSP_zvabs(&split, 1, $0.baseAddress!, 1, vDSP_Length(n / 2)) }
            }
        }
        let binHz = rate / Double(n)
        let lo = max(1, Int(30 / binHz)), hi = min(n / 2 - 2, Int(160 / binHz))
        guard hi > lo else { return 0 }
        var j = lo
        for k in lo...hi where mags[k] > mags[j] { j = k }
        let a = log(Double(mags[j - 1]) + 1e-12), b = log(Double(mags[j]) + 1e-12), c = log(Double(mags[j + 1]) + 1e-12)
        let den = a - 2 * b + c
        return (Double(j) + (den != 0 ? 0.5 * (a - c) / den : 0)) * binHz
    }

    /// RBJ biquad (b0, b1, b2, a1, a2), Butterworth Q.
    private static func rbj(lowPass: Bool, _ f: Double, _ sr: Double) -> [Double] {
        let w = 2 * Double.pi * f / sr, cw = cos(w), alpha = sin(w) / (2 * 0.70710678)
        let a0 = 1 + alpha
        let b: (Double, Double, Double) = lowPass ? ((1 - cw) / 2, 1 - cw, (1 - cw) / 2) : ((1 + cw) / 2, -(1 + cw), (1 + cw) / 2)
        return [b.0 / a0, b.1 / a0, b.2 / a0, -2 * cw / a0, (1 - alpha) / a0]
    }

    /// Sum of squares every 32 samples (the rest waits for the next chunk).
    private static func blocks(_ x: [Float], carry: inout [Float], into out: inout [Float]) {
        let a = carry + x
        var k = 0
        a.withUnsafeBufferPointer { p in
            while k + block <= a.count {
                var s: Float = 0
                vDSP_svesq(p.baseAddress! + k, 1, &s, vDSP_Length(block))
                out.append(s)
                k += block
            }
        }
        carry = Array(a[k...])
    }

    /// Mean power over the last `w` blocks: it starts rising exactly when a sound begins.
    private static func trailing(_ sq: [Float], _ w: Int) -> [Float] {
        var out = [Float](repeating: 0, count: sq.count)
        var acc: Double = 0
        for i in sq.indices {
            acc += Double(sq[i])
            if i >= w { acc -= Double(sq[i - w]) }
            out[i] = Float(max(acc, 0)) / Float(w * block)
        }
        return out
    }

    private static func decibels(_ e: [Float]) -> [Float] {
        let floor = max((e.max() ?? 0) * 1e-7, 1e-20)
        return e.map { 10 * log10(max($0, floor)) }
    }

    private static func percentile(_ x: [Float], _ p: Double) -> Float {
        guard !x.isEmpty else { return 0 }
        let s = x.sorted()
        return s[min(s.count - 1, Int(p * Double(s.count - 1)))]
    }

    private static func clamp(_ x: Float) -> Float { min(1, max(0, x)) }

    /// 0...1 within the song's own range (20th to 95th percentile).
    private static func spread(_ v: [Float]) -> (Float) -> Float {
        let lo = percentile(v, 0.2), hi = percentile(v, 0.95)
        return { x in hi > lo ? clamp((x - lo) / (hi - lo)) : 0.7 }
    }

    /// Index of the closest value in a sorted list.
    private static func nearest(_ s: [Double], _ t: Double) -> Int? {
        guard !s.isEmpty else { return nil }
        var a = 0, b = s.count - 1
        while a < b {
            let m = (a + b) / 2
            if s[m] < t { a = m + 1 } else { b = m }
        }
        if a > 0, abs(s[a - 1] - t) < abs(s[a] - t) { return a - 1 }
        return a
    }

    /// Where a hit really starts: the steep part of the rise before the peak (down to a quarter of its steepest
    /// slope, measured over ~2 ms), not the slow swell or ripple of a note that was already ringing.
    /// Tested on overlapping 808s: within 2.5 ms of the true attack.
    private static func riseStart(_ x: [Float], peak p: Int, back: Int) -> Int {
        let k = 3
        let lo = max(k, p - back)
        guard p > lo else { return p }
        func d(_ j: Int) -> Float { x[j] - x[j - k] }
        var top = lo
        for j in lo...p where d(j) > d(top) { top = j }
        let thr = 0.25 * d(top)
        var j = top
        while j > lo, d(j - 1) >= thr { j -= 1 }
        return max(0, j - k)
    }

    /// Peaks that are the highest around them and stand out from the local average (scaled to the song's own strong
    /// onsets), at least `gap` seconds apart.
    private static func pick(_ x: [Float], step: Double, gap: Double, delta: Float) -> [Int] {
        guard x.count > 2 else { return [] }
        let ref = percentile(x.filter { $0 > 0 }, 0.98)
        guard ref > 0 else { return [] }
        let w = max(1, Int(0.03 / step)), pre = Int(0.1 / step), post = Int(0.07 / step), g = max(1, Int(gap / step))
        var prefix = [Double](repeating: 0, count: x.count + 1)
        for i in x.indices { prefix[i + 1] = prefix[i] + Double(x[i]) }
        var out: [Int] = []
        for i in x.indices {
            let v = x[i]
            guard v / ref >= delta else { continue }
            var top = true
            for j in max(0, i - w)...min(x.count - 1, i + w) where x[j] > v || (x[j] == v && j < i) {
                top = false
                break
            }
            guard top else { continue }
            let a = max(0, i - pre), z = min(x.count, i + post + 1)
            let mean = Float((prefix[z] - prefix[a]) / Double(z - a))
            guard (v - mean) / ref >= delta else { continue }
            if let last = out.last, i - last < g {
                // The first rise of a hit wins unless a later one is much stronger (a ringing note's ripple isn't a new hit).
                if v > 1.5 * x[last] { out[out.count - 1] = i }
            } else {
                out.append(i)
            }
        }
        return out
    }
}
