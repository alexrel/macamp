import Foundation

// Enhancer 0.17 Remake: a DSP/Effect plug-in (`audio.process`) that recreates the sound of Enhancer 0.17 for Winamp, by
// Adrian Iosif (2001). The original is a closed Windows DLL. Its processing was reverse-engineered (filters, curves,
// delays and constants) and rewritten from scratch in Swift: none of the original's code is inside. A null test against
// the original, run in an emulator, matches it within a bit or two of 16-bit audio. All the work happens on the 16-bit
// scale the original used (full scale about ±32768), then goes back to MacAmp's floats.
//
//   Harmonic Bass    the lows common to both sides, low-passed, bent through a double log curve (overtones), filtered again
//   Drum Bass        a resonant band near 90...115 Hz (Range moves it), per side
//   Dry Signal       the plain sound, -20...0 dB
//   Harmonic Treble  a band near 8.6...13.4 kHz (Range moves it) through a sine curve that adds overtones
//   Ambience         Schroeder / Moorer reverb: five damped combs and four diffusers per side, crossed; Range is 1...4 s
//   Volume           -20...+20 dB, with the original's automatic gain that pulls back above 29000 and returns at 1 dB/s
//   Boost            a little less low end, +4 dB and a sine knee up to full scale
// A look-ahead limiter (511 frames) always keeps the result inside 16 bits. Power off: the sound passes unchanged.
//
// Where the original misbehaves this version is fixed on purpose: the right reverb's combs follow the sample rate (the
// original's overflowed its buffers at 48 kHz) and below 44.1 kHz its taps too, the limiter starts without a fade-in,
// the Boost curve is read as a smooth function instead of a 16-bit table, and only the first two channels are processed.

private enum Constants {
    static let powerKey = "power"
    static let boostKey = "boost"
    /// The ten sliders, in the original's order (also its preset order)
    static let sliderKeys = ["volume", "harmonicBass", "harmonicBassRange", "drumBass", "drumBassRange",
                             "drySignal", "harmonicTreble", "harmonicTrebleRange", "ambience", "ambienceRange"]
    /// The original's "Normal" preset
    static let defaults = [72, 31, 50, 30, 50, 100, 50, 50, 0, 50]
    static let sliderMax = 100

    static let scale = 32_768.0
    static let referenceRate = 44_100.0

    // Auto volume and limiter
    static let autoThreshold = 29_000.0
    static let autoSlope = 0.99833333333333
    static let autoOffset = 48.333333333333
    static let limiterCeiling = 32_685.7843137255
    static let limiterLength = 511
    static let limiterDivisor = 510.0
    static let limiterHold = 1020
    static let limiterHoldStart = 1000

    // Reverb, in frames at 44.1 kHz
    static let combLengths = [2202.0, 2529, 2910, 3340, 3840]
    static let combTaps = [1116.0, 1253, 1484, 1659, 1946]
    static let rightSpread = 1.3
    static let allpassLengths = [339.0, 398, 478, 728]
    static let allpassGains = [0.63, 0.57, 0.52, 0.48]
    static let crossfeed = 0.5

    // Boost
    static let boostDB = 4.0
    static let boostLowCut = 0.34
    static let boostKnee = 20_000.0
    static let boostTop = 32_750.0
    static let boostMaxIndex = 32_766.0

    /// How often the ring is looked at while playing: well inside MacAmp's 0.1 s delay
    static let pollMicroseconds: useconds_t = 2_000
    static let processStream = "process"
    static let capability = "audio.process"
    static let layoutCapability = "window.skin.layout"
    /// The skinned window's id in `window_shown` / `window_hidden`
    static let skinWindow = "@skin"
    static let windowMicroseconds: useconds_t = 100_000
    static let presetInterval: TimeInterval = 1
    static let presetsWindow = "presets"
    static let presetsWindowTitle = "Enhancer Presets"
    static let helpWindow = "help"
    static let helpWindowTitle = "Enhancer Help"
    static let aboutWindow = "about"
    static let aboutWindowTitle = "About Enhancer"
    static let windowHeight = 232
    /// Characters per help or about line: lines windows don't wrap, and this fits the 275-point window in the playlist font
    static let helpColumns = 42

    // The ring's layout (plugins/SDK.md, "audio.process")
    static let magic: UInt32 = 0x5244_414D // "MADR"
    static let version: UInt32 = 1
    static let writtenOffset = 64
    static let processedOffset = 128
    static let dataOffset = 4096
}

private final class Output {
    private let lock = NSLock()

    func send(_ object: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0a)
        lock.withLock { FileHandle.standardOutput.write(data) }
    }
}

// MARK: - The shared ring

/// MacAmp's ring file mapped into this process: `in` and `out` halves of Float32 frames, interleaved, and two counters.
/// MacAmp moves `written` after it fills `in`; this side moves `processed` after it fills `out` up to there.
final class Ring {
    let channels: Int
    let frames: Int
    let rate: Double
    private let base: UnsafeMutableRawPointer
    private let size: Int
    let input: UnsafeMutablePointer<Float>
    let output: UnsafeMutablePointer<Float>

    init?(path: String) {
        let fd = open(path, O_RDWR)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size > Constants.dataOffset,
              let map = mmap(nil, Int(info.st_size), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), map != MAP_FAILED else { return nil }
        base = map
        size = Int(info.st_size)
        let header = map.assumingMemoryBound(to: UInt32.self)
        channels = Int(header[3])
        frames = Int(header[4])
        rate = Double(header[2])
        // Only what the header says and the file holds
        guard header[0] == Constants.magic, header[1] == Constants.version, (1...8).contains(channels), rate > 0,
              frames > 0, frames & (frames - 1) == 0,
              Constants.dataOffset + 2 * frames * channels * MemoryLayout<Float>.size <= size else {
            munmap(map, size)
            return nil
        }
        input = (map + Constants.dataOffset).assumingMemoryBound(to: Float.self)
        output = input + frames * channels
    }

    deinit { munmap(base, size) }

    /// Read after MacAmp's write of the samples before it
    var written: UInt64 {
        let value = base.load(fromByteOffset: Constants.writtenOffset, as: UInt64.self)
        OSMemoryBarrier()
        return value
    }

    /// Written after the samples it vouches for
    var processed: UInt64 {
        get { base.load(fromByteOffset: Constants.processedOffset, as: UInt64.self) }
        set {
            OSMemoryBarrier()
            base.storeBytes(of: newValue, toByteOffset: Constants.processedOffset, as: UInt64.self)
        }
    }
}

// MARK: - Sound

/// The amount sliders' log taper: 0 at 0, about a quarter at 50, 1 at 100
func taper(_ p: Int) -> Double { 1 - log10(9 * Double(100 - p) * 0.01 + 1) }

/// A two-pole section from a backward-Euler step of A·y'' + B·y' + C·y = u; every bass filter is one of these
struct Section {
    var b0 = 0.0, a1 = 0.0, a2 = 0.0
    var y1 = 0.0, y2 = 0.0

    init() {}

    init(k: Double, s: Double, rho: Double, rate: Double) {
        let t = 1 / rate
        let m = 1 / rho + s / t
        let d = (20 * t + k) * m + t
        b0 = t / d
        a1 = (m * k + s * k / t + 20 * s) / d
        a2 = s * k / (d * t)
    }

    /// The bass sections' shape: a low pass whose natural frequency is about √f / 2 Hz
    init(frequencySquared f: Double, rate: Double) {
        self.init(k: 1 / (2e-6 * Double.pi * Double.pi * f), s: 2e-6, rho: 500, rate: rate)
    }

    mutating func retune(_ other: Section) { (b0, a1, a2) = (other.b0, other.a1, other.a2) }

    mutating func process(_ u: Double) -> Double {
        let y = b0 * u + a1 * y1 - a2 * y2
        (y2, y1) = (y1, y)
        return y
    }
}

/// The 60 Hz high pass in front of everything (Q 0.95, +1 dB), direct form I
struct HighPass {
    var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

    init() {}

    init(rate: Double) {
        let w = 2 * Double.pi * 60 / rate
        let alpha = sin(w) / (2 * 0.95)
        let k0 = 1 / (1 + alpha)
        b1 = -(1 + cos(w)) * pow(10, 1.0 / 20) * k0
        b0 = -0.5 * b1
        b2 = b0
        a1 = -2 * cos(w) * k0
        a2 = (1 - alpha) * k0
    }

    mutating func retune(_ other: HighPass) { (b0, b1, b2, a1, a2) = (other.b0, other.b1, other.b2, other.a1, other.a2) }

    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        (x2, x1, y2, y1) = (x1, x, y1, y)
        return y
    }
}

/// One side's reverb: five damped combs with a second input tap, then four diffusers in series
struct Reverb {
    // The five combs one after another in one buffer, and the four diffusers in another: nothing is allocated per frame
    private var combs: [Double]
    private var starts: [Int]
    private var counts: [Int]
    private var reads: [Int]
    private var taps: [Int]
    private var lows: [Double]
    private var gains: [Double]
    private var damping = 0.4
    private var allpasses: [Double]
    private var allpassStarts: [Int]
    private var allpassCounts: [Int]
    private var allpassIndex: [Int]

    init(rate: Double, right: Bool) {
        let r = rate / Constants.referenceRate
        // The right side's combs 1.3 times longer, so the room is wide; lengths are the last index, as in the original.
        // Only the right side follows the sample rate there: the left lengths and all the taps stay at their 44.1 kHz values
        let last = Constants.combLengths.map { right ? Int(2 * floor($0 / 2) * r * Constants.rightSpread) : Int($0) }
        let counts = last.map { $0 + 1 }
        self.counts = counts
        starts = counts.indices.map { counts[..<$0].reduce(0, +) }
        combs = [Double](repeating: 0, count: counts.reduce(0, +))
        // Below 44.1 kHz the right side's combs get shorter than its taps: there the taps follow the rate too, so the
        // early echo stays inside its comb (the original never ran below 44.1 kHz; at 44.1 and 48 kHz nothing changes)
        let tapScale = right && r < 1 ? r : 1
        taps = Constants.combTaps.map { Int($0 * (right ? Constants.rightSpread : 1) * tapScale) }
        reads = [Int](repeating: 0, count: last.count)
        lows = [Double](repeating: 0, count: last.count)
        gains = [Double](repeating: 0, count: last.count)
        let allpassCounts = Constants.allpassLengths.map { Int($0 * r) + 1 }
        self.allpassCounts = allpassCounts
        allpassStarts = allpassCounts.indices.map { allpassCounts[..<$0].reduce(0, +) }
        allpasses = [Double](repeating: 0, count: allpassCounts.reduce(0, +))
        allpassIndex = [Int](repeating: 0, count: allpassCounts.count)
    }

    /// Every tap inside its comb (the self-test checks it at every rate MacAmp may use)
    var tapsInside: Bool { taps.indices.allSatisfy { taps[$0] >= 0 && taps[$0] < counts[$0] } }

    /// Range 0...1: a tail of 1...4 s to -40 dB, and brighter as it grows
    mutating func tune(range d: Double, rate: Double) {
        damping = 0.4 + 0.3 * d
        gains = counts.map { pow(0.01, Double($0 - 1) / ((1 + 3 * d) * rate)) }
    }

    mutating func process(_ x: Double) -> Double {
        var sum = 0.0
        for i in counts.indices {
            let start = starts[i], count = counts[i]
            lows[i] = (1 - damping) * lows[i] + damping * combs[start + reads[i]]
            combs[start + reads[i]] = gains[i] * lows[i] + x
            combs[start + taps[i]] += x // an early echo: the sound goes in a second time further along
            reads[i] = reads[i] + 1 == count ? 0 : reads[i] + 1
            taps[i] = taps[i] + 1 == count ? 0 : taps[i] + 1
            sum += lows[i]
        }
        var y = sum
        for i in allpassCounts.indices {
            let at = allpassStarts[i] + allpassIndex[i]
            let delayed = allpasses[at]
            allpasses[at] = Constants.allpassGains[i] * delayed + y
            y = delayed - y
            allpassIndex[i] = allpassIndex[i] + 1 == allpassCounts[i] ? 0 : allpassIndex[i] + 1
        }
        return y
    }

    mutating func clear() {
        for i in combs.indices { combs[i] = 0 }
        for i in lows.indices { lows[i] = 0 }
        for i in allpasses.indices { allpasses[i] = 0 }
    }
}

/// Keeps both sides inside 16 bits: one gain for both, the smallest one needed in the 511 frames before each frame,
/// smoothed by a moving sum, applied to the sound 511 frames late
struct Limiter {
    private let channels: Int
    /// The sound 511 frames late, interleaved
    private var delay: [Double]
    private var index = 0
    /// The sliding minimum: a ring of (position, gain), oldest first, gains rising
    private var minimumPositions: [Int]
    private var minimumGains: [Double]
    private var head = 0
    private var queued = 0
    private var history: [Double]
    private var sum: Double
    private var position = 0
    /// Frames the moving sum still follows after the last overshoot; past them it stays put, as the original's
    private var hold = Constants.limiterHoldStart

    init(channels: Int) {
        self.channels = channels
        delay = [Double](repeating: 0, count: Constants.limiterLength * channels)
        // at most one entry per frame of the window, plus the one coming in
        minimumPositions = [Int](repeating: 0, count: Constants.limiterLength + 2)
        minimumGains = [Double](repeating: 0, count: Constants.limiterLength + 2)
        history = [Double](repeating: 1, count: Constants.limiterLength)
        sum = Double(Constants.limiterLength)
    }

    /// The first `channels` values of `frame` in place
    mutating func process(_ frame: inout [Double]) {
        var peak = 0.0
        for c in 0..<channels { peak = max(peak, abs(frame[c])) }
        let needed = peak > Constants.limiterCeiling ? Constants.limiterCeiling / peak : 1
        let capacity = minimumGains.count
        // Sliding minimum over the 511 frames before this one: the original reads it before adding the frame
        while queued > 0, minimumPositions[head] < position - Constants.limiterLength {
            head = head + 1 == capacity ? 0 : head + 1
            queued -= 1
        }
        let smallest = queued > 0 ? minimumGains[head] : 1
        while queued > 0, minimumGains[(head + queued - 1) % capacity] >= needed { queued -= 1 }
        let tail = (head + queued) % capacity
        minimumPositions[tail] = position
        minimumGains[tail] = needed
        queued += 1
        // The sum leaves a couple of stale slots once the hold runs out (1020 < 1022 frames): the original's, kept
        hold = needed < 1 ? Constants.limiterHold : max(0, hold - 1)
        if hold > 0 {
            sum += smallest - history[index]
            history[index] = smallest
        }
        let gain = sum / Constants.limiterDivisor
        let at = index * channels
        for c in 0..<channels {
            let late = delay[at + c]
            delay[at + c] = frame[c]
            frame[c] = late * gain
        }
        index = index + 1 == Constants.limiterLength ? 0 : index + 1
        position += 1
    }

    mutating func clearDelay() {
        for i in delay.indices { delay[i] = 0 }
    }
}

/// The switches and the ten sliders, as the window shows them (0...100)
struct Settings: Equatable {
    var power = true
    var boost = false
    var sliders = Constants.defaults

    var volume: Int { sliders[0] }
    var harmonicBass: Int { sliders[1] }
    var harmonicBassRange: Int { sliders[2] }
    var drumBass: Int { sliders[3] }
    var drumBassRange: Int { sliders[4] }
    var drySignal: Int { sliders[5] }
    var harmonicTreble: Int { sliders[6] }
    var harmonicTrebleRange: Int { sliders[7] }
    var ambience: Int { sliders[8] }
    var ambienceRange: Int { sliders[9] }
}

/// The effect itself, frame by frame
struct Enhancer {
    let rate: Double
    let channels: Int
    private let sides: Int
    private(set) var settings: Settings

    // Front end, per side
    private let dcCoefficient: Double
    private var dcIn: [Double]
    private var dcOut: [Double]
    private var highPass: [HighPass]
    // Harmonic Bass, shared
    private var bassIn1: Section
    private var bassIn2: Section
    private var bassOut1: Section
    private var bassOut2: Section
    // Drum Bass, two of the same section per side
    private var drum1: [Section]
    private var drum2: [Section]
    // Harmonic Treble: the last three `main` samples per side, side after side
    private var history: [Double]
    private var trebleR = 1.0
    private var trebleK = 0.25
    // What the sliders work out to, from tune(): nothing slow is left for every frame
    private var bassAmount = 0.0
    private var bassDrive = 1.0
    private var drumAmount = 0.0
    private var trebleAmount = 0.0
    private var dryGain = 1.0
    private var wet = 0.0
    private var dryWithAmbience = 1.0
    // Per frame, one value per side; kept here so process() allocates nothing
    private var x: [Double]
    private var h: [Double]
    private var main: [Double]
    private var s: [Double]
    private var low: [Double]
    private var tails: [Double]
    private var y: [Double]
    // Ambience
    private var reverbs: [Reverb]
    // Output
    private var volume = 1.0
    private var auto = 1.0
    private let release: Double
    private var limiter: Limiter
    private let boostCoefficient: Double
    private var boostLow: [Double]
    private let boostGain = pow(10, Constants.boostDB / 20)
    private let kneeStart = asin(Constants.boostKnee / Constants.boostTop)
    private let kneeSpan: Double

    init(rate: Double, channels: Int, settings: Settings) {
        self.rate = rate
        self.channels = channels
        sides = min(channels, 2)
        self.settings = settings
        dcCoefficient = 1 / (1 + 10 * Double.pi / rate)
        dcIn = [Double](repeating: 0, count: sides)
        dcOut = dcIn
        highPass = Array(repeating: HighPass(rate: rate), count: sides)
        bassIn1 = Section(frequencySquared: 62_500, rate: rate)
        bassIn2 = Section(frequencySquared: 40_000, rate: rate)
        bassOut1 = Section(k: 1 / (0.2 * Double.pi * Double.pi), s: 5e-6, rho: 500, rate: rate)
        bassOut2 = Section(frequencySquared: 25_600, rate: rate)
        drum1 = Array(repeating: Section(), count: sides)
        drum2 = drum1
        history = [Double](repeating: 0, count: 3 * sides)
        x = [Double](repeating: 0, count: sides)
        (h, main, s, low, tails, y) = (x, x, x, x, x, x)
        reverbs = (0..<sides).map { Reverb(rate: rate, right: $0 == 1) }
        release = pow(10, 1 / (20 * rate))
        limiter = Limiter(channels: sides)
        boostCoefficient = 1 / (1 + 500 * Double.pi / rate)
        boostLow = [Double](repeating: 0, count: sides)
        kneeSpan = (Double.pi / 2 + 5_000 * Double.pi / (Constants.boostTop * boostGain) - kneeStart)
            / (Constants.boostTop * boostGain - Constants.boostKnee)
        volume = Self.gain(volumeSlider: settings.volume)
        tune()
    }

    static func gain(volumeSlider p: Int) -> Double { pow(10, (0.4 * Double(p) - 20) / 20) }

    /// What Volume really is now, with the automatic gain: the window's MAX marker
    var effectiveGain: Double { volume * auto }

    /// New settings without losing what the filters remember
    mutating func apply(_ new: Settings) {
        let old = settings
        settings = new
        if new.volume != old.volume {
            // As the original: a lower volume takes over at once; a higher one keeps the loudness and the automatic
            // gain climbs towards it at 1 dB/s
            let wanted = Self.gain(volumeSlider: new.volume)
            if wanted < auto * volume { auto = 1 } else { auto = auto * volume / wanted }
            volume = wanted
        }
        if new.ambience == 0 && old.ambience != 0 { for c in reverbs.indices { reverbs[c].clear() } }
        if !new.power && old.power { clearTails() }
        tune()
    }

    private mutating func tune() {
        let drumRange = 1 - 0.01 * Double(settings.drumBassRange)
        let q = 115 - 25 * drumRange
        let drum = Section(k: 1 / (2e-6 * Double.pi * Double.pi * 4 * q * q), s: 2e-6, rho: 300 * drumRange + 1000, rate: rate)
        for c in 0..<sides {
            drum1[c].retune(drum)
            drum2[c].retune(drum)
            reverbs[c].tune(range: Double(settings.ambienceRange) / 100, rate: rate)
        }
        trebleR = 1 - 0.02 * Double(settings.harmonicTrebleRange)
        trebleK = 1 / (2 + 2 * abs(trebleR))
        bassAmount = taper(settings.harmonicBass)
        bassDrive = 1 + 0.02 * Double(settings.harmonicBassRange)
        drumAmount = 2 * taper(settings.drumBass)
        trebleAmount = taper(settings.harmonicTreble)
        dryGain = pow(10, (0.2 * Double(settings.drySignal) - 20) / 20)
        let amount = Double(settings.ambience) / 100
        wet = 0.027 * amount
        dryWithAmbience = 1 - 0.5 * amount
    }

    /// Power off: the reverb and the limiter's delay start empty next time
    private mutating func clearTails() {
        for c in reverbs.indices { reverbs[c].clear() }
        limiter.clearDelay()
    }

    /// After a seek: nothing of the old place rings on
    mutating func reset() {
        self = Enhancer(rate: rate, channels: channels, settings: settings)
    }

    /// The double log curve of Harmonic Bass: steep near zero, then flatter and flatter, odd
    static func bend(_ z: Double) -> Double {
        let y = 150_000 * log10(1 + 9 * log10(1 + 6e-5 * abs(z)))
        return z < 0 ? -y : y
    }

    /// Boost's curve on the 16-bit scale: +4 dB up to 20000, then a quarter sine up to 32750
    func boostCurve(_ x: Double) -> Double {
        let v = boostGain * min(abs(x), Constants.boostMaxIndex)
        let y = v <= Constants.boostKnee ? v : Constants.boostTop * sin(kneeStart + (v - Constants.boostKnee) * kneeSpan)
        return x < 0 ? -y : y
    }

    /// One interleaved frame in place; Power off leaves it exactly as it was
    mutating func process(_ frame: UnsafeMutablePointer<Float>) {
        guard settings.power else { return }
        for c in 0..<sides { x[c] = Double(frame[c]) * Constants.scale }

        for c in 0..<sides {
            h[c] = dcCoefficient * (dcOut[c] + x[c] - dcIn[c])
            dcIn[c] = x[c]
            dcOut[c] = h[c]
        }

        // Harmonic Bass, and (as in the original) the 60 Hz high pass runs only while it is on
        var bass = 0.0
        if settings.harmonicBass > 0 {
            let u = sides == 2 ? (h[0] + h[1]) / 2 : h[0]
            let bent = Self.bend(bassDrive * bassIn2.process(bassIn1.process(u)))
            bass = bassOut2.process(bassOut1.process(bassAmount * bent))
            for c in 0..<sides { main[c] = highPass[c].process(h[c]) }
        } else {
            for c in 0..<sides { main[c] = x[c] }
        }

        for c in 0..<sides {
            low[c] = bass
            if settings.drumBass > 0 {
                let d1 = drum1[c].process(drumAmount * main[c])
                low[c] += d1 - drum2[c].process(d1)
            }
            // Harmonic Treble; the plain sound waits one or two frames so both line up
            var aligned = main[c]
            var treble = 0.0
            let past0 = history[3 * c], past1 = history[3 * c + 1], past2 = history[3 * c + 2]
            if settings.harmonicTreble > 0 {
                let t = trebleK * (-trebleR * main[c] + past0 + trebleR * past1 - past2)
                treble = sin(Double.pi * t / 21_845) * trebleAmount * 49_152
                aligned = trebleR > 0 ? past1 : past0
            }
            history[3 * c] = main[c]
            history[3 * c + 1] = past0
            history[3 * c + 2] = past1
            s[c] = aligned * dryGain + treble
        }

        if settings.ambience > 0 {
            for c in 0..<sides { tails[c] = reverbs[c].process(s[c]) }
            if sides == 2 {
                s[0] = dryWithAmbience * s[0] + wet * (tails[0] - Constants.crossfeed * tails[1])
                s[1] = dryWithAmbience * s[1] + wet * (tails[1] - Constants.crossfeed * tails[0])
            } else {
                s[0] = dryWithAmbience * s[0] + wet * tails[0]
            }
        }

        // The automatic gain, for the next frame
        var peak = 0.0
        for c in 0..<sides {
            y[c] = (s[c] + low[c]) * volume * auto
            peak = max(peak, abs(y[c]))
        }
        if peak > Constants.autoThreshold {
            auto *= Constants.autoSlope + Constants.autoOffset / peak
        } else if auto < 1 {
            auto *= release
        }

        limiter.process(&y)
        for c in 0..<sides {
            var out = y[c]
            if settings.boost {
                // A third less of what's below about 250 Hz, then the curve
                let shaped = out - Constants.boostLowCut * (1 - boostCoefficient) * boostLow[c]
                boostLow[c] = boostCoefficient * boostLow[c] + out
                out = boostCurve(shaped)
            }
            frame[c] = Float(min(32_767, max(-32_768, out)) / Constants.scale)
        }
    }
}

/// Processes `in` into `out` from `processed` up to `written`; false when there was nothing new
func pass(_ ring: Ring, _ enhancer: inout Enhancer) -> Bool {
    let written = ring.written
    var from = ring.processed
    guard written > from else { return false }
    // Fell a whole ring behind (the Mac slept): what's gone is gone, MacAmp played it unchanged
    if written - from > UInt64(ring.frames) { from = written - UInt64(ring.frames / 2) }
    let mask = UInt64(ring.frames - 1)
    for index in from..<written {
        let offset = Int(index & mask) * ring.channels
        let frame = ring.output + offset
        frame.update(from: ring.input + offset, count: ring.channels)
        enhancer.process(frame)
    }
    ring.processed = written
    return true
}

// MARK: - The window

/// The original's presets (its enhancer.set): a name and the ten sliders
let presets: [(name: String, sliders: [Int])] = [
    ("Normal", [72, 31, 50, 30, 50, 100, 50, 50, 0, 50]),
    ("Normal with ambience", [72, 31, 50, 30, 50, 100, 50, 50, 25, 50]),
    ("General improvements", [72, 31, 50, 30, 50, 100, 72, 50, 17, 31]),
    ("Party ! (with ambience)", [100, 31, 100, 38, 71, 100, 82, 62, 20, 50]),
    ("Party ! (with more bass)", [100, 40, 100, 38, 56, 100, 62, 62, 0, 50]),
    ("Aggressive", [100, 31, 50, 30, 50, 100, 90, 53, 0, 50]),
    ("Bass & Treble boost", [72, 50, 50, 50, 50, 100, 85, 50, 0, 50]),
    ("Extrem Bass & Treble", [72, 50, 50, 50, 50, 50, 89, 40, 0, 50]),
    ("Drums boost", [72, 0, 50, 75, 100, 100, 30, 85, 0, 50]),
    ("Deep Bass boost", [72, 62, 62, 62, 38, 100, 30, 85, 0, 50]),
    ("I'm a Bass freak :)", [72, 85, 85, 85, 0, 100, 50, 85, 0, 50]),
    ("Closer sound", [72, 0, 50, 0, 50, 100, 69, 100, 0, 50]),
    ("Treble boost", [72, 0, 50, 0, 50, 100, 79, 61, 0, 50]),
    ("I'm crazy about cymballs", [72, 0, 50, 0, 50, 50, 100, 0, 0, 50]),
    ("I'm a Treble freak :)", [72, 0, 50, 0, 50, 41, 100, 34, 0, 50]),
    ("Hi Contrast", [72, 31, 100, 36, 0, 58, 100, 0, 0, 50]),
    ("Tape recording (max +10dB)", [72, 0, 50, 0, 50, 100, 0, 50, 0, 50]),
    ("Tape recording (max +20dB)", [100, 0, 50, 0, 50, 100, 0, 50, 0, 50]),
    ("Pop", [72, 17, 50, 17, 50, 100, 70, 58, 0, 50]),
    ("Rock", [72, 36, 100, 37, 72, 95, 89, 71, 0, 50]),
    ("Techno", [72, 47, 0, 39, 0, 86, 86, 16, 0, 50]),
    ("Hip Hop", [72, 25, 50, 25, 50, 100, 79, 100, 0, 50]),
    ("House", [72, 48, 80, 48, 0, 86, 87, 30, 0, 50]),
    ("Classic", [72, 37, 51, 0, 0, 85, 84, 100, 0, 100]),
    ("Classic with Ambience", [72, 37, 51, 0, 0, 85, 84, 100, 37, 100]),
    ("Small speakers", [72, 0, 0, 50, 100, 89, 100, 78, 0, 50]),
    ("Live ambience", [72, 0, 50, 0, 50, 100, 30, 78, 30, 100]),
    ("Open space ambience", [72, 0, 50, 0, 50, 100, 0, 50, 25, 100]),
    ("Large open space ambience", [72, 0, 50, 0, 50, 100, 0, 50, 50, 100]),
    ("Hall ambience", [72, 0, 50, 0, 50, 100, 0, 50, 35, 70]),
    ("Large hall ambience", [72, 0, 50, 0, 50, 100, 0, 50, 62, 70]),
    ("Club ambience", [72, 0, 50, 0, 50, 100, 0, 50, 50, 50]),
    ("Large club ambience", [72, 0, 50, 0, 50, 100, 0, 50, 80, 50]),
    ("Inside the music", [72, 0, 50, 0, 50, 100, 84, 68, 50, 24]),
    ("Room ambience", [72, 0, 50, 0, 50, 100, 0, 50, 75, 0]),
    ("...far away...", [72, 50, 50, 50, 50, 50, 0, 50, 100, 62]),
    // Ours, not the original's, for today's loud, full-band masters (Boost off): Volume under 0 dB so the limiter
    // rarely works, little treble (no 128 kbps highs to restore), bass by harmonics where the speaker can't reach
    ("Modern master", [45, 15, 40, 10, 50, 100, 0, 50, 0, 50]),
    ("AirPods Pro 3", [45, 25, 40, 15, 50, 100, 10, 60, 0, 30]),
    ("MacBook Pro speakers", [45, 45, 55, 15, 90, 100, 10, 50, 10, 30]),
]

/// The original's thumbs carry their value (OFF, 1...10). On Volume the thumb shows what Volume really is now, with the
/// automatic gain, and a second marker, MAX, stays where the user set it. MacAmp's own thumbs are invisible here; these are pictures (`image` controls) the plug-in moves over them.
final class Overlay {
    private struct Rect { let x, y, w, h: Double }
    private var tracks: [String: Rect] = [:]
    private var thumb = (w: 0.0, h: 0.0)
    private var pictures: [String: String] = [:]
    /// What MacAmp shows now, per id; empty after `hello`, when MacAmp has forgotten every `skin_set`
    private var shown: [String: String] = [:]
    static let maxID = "volume-max"
    static func thumbID(_ setting: String) -> String { "thumb-" + setting }

    /// From the plug-in's own skin.json and thumbs/*.png; nil without them (the plug-in still works, unskinned)
    init?(resources: URL) {
        guard let data = try? Data(contentsOf: resources.appendingPathComponent("skin.json")),
              let skin = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controls = skin["controls"] as? [[String: Any]] else { return nil }
        for control in controls where control["type"] as? String == "slider" {
            guard let setting = control["setting"] as? String, let r = control["rect"] as? [Double], r.count == 4,
                  let t = control["thumb"] as? [Double], t.count == 4 else { continue }
            tracks[setting] = Rect(x: r[0], y: r[1], w: r[2], h: r[3])
            thumb = (t[2], t[3])
        }
        for name in ["off", "max"] + (1...10).map(String.init) {
            guard let png = try? Data(contentsOf: resources.appendingPathComponent("thumbs/\(name).png")) else { return nil }
            pictures[name] = png.base64EncodedString()
        }
        guard tracks.count == Constants.sliderKeys.count else { return nil }
    }

    func forget() { shown = [:] }

    static func label(_ p: Int) -> String { p == 0 ? "off" : String(max(1, (p + 5) / 10)) }

    /// MacAmp's own thumb place for a value (PluginSkin.thumbRect), so the picture covers what the mouse grabs
    private func place(_ setting: String, _ p: Double) -> [Int] {
        let r = tracks[setting]!
        let f = min(1, max(0, p / Double(Constants.sliderMax)))
        return [Int((r.x + f * (r.w - thumb.w)).rounded()), Int((r.y + r.h / 2 - thumb.h / 2).rounded())]
    }

    /// The `skin_set` items for what changed since the last call
    func changes(_ settings: Settings, effectiveGain: Double) -> [[String: Any]] {
        var items: [[String: Any]] = []
        func put(_ id: String, _ at: [Int], _ picture: String) {
            let key = "\(at[0]),\(at[1]),\(picture)"
            guard shown[id] != key else { return }
            var item: [String: Any] = ["id": id, "at": at]
            if shown[id]?.hasSuffix("," + picture) != true { item["image"] = pictures[picture]! }
            shown[id] = key
            items.append(item)
        }
        // Volume: MAX where it is set (under the thumb while the automatic gain leaves it alone), the thumb where it is
        let effective = min(Double(Constants.sliderMax), max(0, (20 * log10(max(effectiveGain, 1e-6)) + 20) * 2.5))
        let volume = Constants.sliderKeys[0]
        put(Self.maxID, place(volume, Double(settings.volume)), "max")
        put(Self.thumbID(volume), place(volume, effective), Self.label(Int(effective.rounded())))
        for (i, key) in Constants.sliderKeys.enumerated().dropFirst() {
            put(Self.thumbID(key), place(key, Double(settings.sliders[i])), Self.label(settings.sliders[i]))
        }
        return items
    }
}

// MARK: - The plug-in

private final class Plugin {
    private let output = Output()
    private let condition = NSCondition()
    // Guarded by `condition`
    private var ring: Ring?
    private var playing = false
    private var settings = Settings()
    private var flushed = false
    private var effectiveGain = 1.0
    private var overlay = Bundle.main.resourceURL.flatMap { Overlay(resources: $0) }
    private var windowReady = false
    private var lastPresetTime = Date.distantPast // guarded by `condition`
    /// The skinned window is open (`window_shown` / `window_hidden` for "@skin"); guarded by `condition`
    private var skinVisible = false
    /// Something the pictures show changed since they were last sent; guarded by `condition`
    private var windowDirty = true

    func run() {
        Thread.detachNewThread { [self] in audioLoop() }
        Thread.detachNewThread { [self] in windowLoop() }
        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if !handle(event) { break }
        }
    }

    private func handle(_ event: [String: Any]) -> Bool {
        switch event["event"] as? String {
        case "hello":
            update(event["settings"])
            let supports = event["supports"] as? [String] ?? []
            condition.withLock {
                overlay?.forget()
                windowReady = overlay != nil && supports.contains(Constants.layoutCapability)
                windowDirty = true
                condition.broadcast()
            }
            output.send(["cmd": "window", "id": Constants.presetsWindow, "title": Constants.presetsWindowTitle, "height": Constants.windowHeight])
            output.send(["cmd": "window_lines", "window": Constants.presetsWindow, "lines": presets.map(\.name)])
            output.send(["cmd": "window", "id": Constants.helpWindow, "title": Constants.helpWindowTitle, "height": Constants.windowHeight])
            output.send(["cmd": "window_lines", "window": Constants.helpWindow, "lines": helpLines])
            output.send(["cmd": "window", "id": Constants.aboutWindow, "title": Constants.aboutWindowTitle, "height": Constants.windowHeight])
            output.send(["cmd": "window_lines", "window": Constants.aboutWindow, "lines": aboutLines])
            if supports.contains(Constants.capability) {
                output.send(["cmd": "audio_subscribe", "stream": Constants.processStream])
            } else {
                output.send(["cmd": "status", "text": "Enhancer 0.17 Remake needs MacAmp 0.16 or newer"])
            }
        case "settings":
            update(event["settings"])
        case "state":
            condition.withLock {
                playing = event["state"] as? String == "playing"
                windowDirty = true // stopped, the MAX marker goes back under Volume's thumb
                condition.broadcast()
            }
        case "window_shown" where event["window"] as? String == Constants.skinWindow,
             "window_hidden" where event["window"] as? String == Constants.skinWindow:
            condition.withLock {
                skinVisible = event["event"] as? String == "window_shown"
                windowDirty = true
                condition.broadcast()
            }
        case "audio_ready":
            guard event["stream"] as? String == Constants.processStream, let path = event["path"] as? String else { break }
            let mapped = Ring(path: path)
            if mapped == nil { output.send(["cmd": "status", "text": "Enhancer 0.17 Remake: can't open the sound ring"]) }
            condition.withLock {
                ring = mapped
                condition.broadcast()
            }
        case "audio_flush":
            condition.withLock { flushed = true }
        case "skin_click":
            click(event["id"] as? String)
        case "window_click" where event["window"] as? String == Constants.presetsWindow:
            guard let line = event["line"] as? Int, presets.indices.contains(line) else { break }
            load(line)
        case "quit":
            return false
        default:
            break
        }
        return true
    }

    private func update(_ raw: Any?) {
        guard let values = raw as? [String: Any] else { return }
        condition.withLock {
            if let power = values[Constants.powerKey] as? Bool { settings.power = power }
            if let boost = values[Constants.boostKey] as? Bool { settings.boost = boost }
            for (i, key) in Constants.sliderKeys.enumerated() {
                if let value = values[key] as? Int { settings.sliders[i] = min(Constants.sliderMax, max(0, value)) }
            }
            windowDirty = true
            condition.broadcast()
        }
    }

    /// The window's keys open the original's panels as lines windows: the presets list, the help and About
    private func click(_ id: String?) {
        switch id {
        case "presets":
            output.send(["cmd": "window_show", "window": Constants.presetsWindow])
        case "help":
            output.send(["cmd": "window_show", "window": Constants.helpWindow])
        case "about":
            output.send(["cmd": "window_show", "window": Constants.aboutWindow])
        default:
            break
        }
    }

    /// One of the original's presets onto the sliders, lit in the list
    private func load(_ index: Int) {
        // One preset is ten `setting` commands: at most one a second keeps well inside MacAmp's limit
        let preset = presets[index]
        let due = condition.withLock {
            guard Date().timeIntervalSince(lastPresetTime) >= Constants.presetInterval else { return false }
            lastPresetTime = Date()
            settings.sliders = preset.sliders
            windowDirty = true
            condition.broadcast()
            return true
        }
        guard due else { return }
        for (key, value) in zip(Constants.sliderKeys, preset.sliders) { output.send(["cmd": "setting", "key": key, "value": value]) }
        output.send(["cmd": "window_select", "window": Constants.presetsWindow, "line": index])
    }

    /// Keeps the window's pictures where the settings and the automatic gain put them, at most ten times a second.
    /// Sleeps on the condition while the window is closed, or while nothing plays and nothing changed
    private func windowLoop() {
        while true {
            condition.lock()
            while !(windowReady && skinVisible && (playing || windowDirty)) { condition.wait() }
            // The second after a preset's eleven commands, the pictures wait: MacAmp drops past 20 a second
            // shortcut: a skin_set just before a click can still crowd the limit, a send budget in Output if it shows
            let wait = Constants.presetInterval - Date().timeIntervalSince(lastPresetTime)
            if wait > 0 {
                condition.unlock()
                usleep(useconds_t(wait * 1_000_000))
                continue
            }
            windowDirty = false
            // Stopped, nothing moves the automatic gain: the marker sits under Volume's thumb
            let gain = playing ? effectiveGain : Enhancer.gain(volumeSlider: settings.volume)
            let items = overlay?.changes(settings, effectiveGain: gain) ?? []
            condition.unlock()
            if !items.isEmpty { output.send(["cmd": "skin_set", "controls": items]) }
            usleep(Constants.windowMicroseconds) // while playing, the automatic gain moves the marker: ten looks a second
        }
    }

    /// Looks at the ring only while MacAmp plays; otherwise sleeps on the condition
    private func audioLoop() {
        var current: Ring?
        var enhancer: Enhancer?
        while true {
            condition.lock()
            while !(playing && ring != nil) { condition.wait() }
            let ring = self.ring!
            let settings = self.settings
            let flush = flushed
            flushed = false
            condition.unlock()
            if current !== ring || enhancer == nil {
                current = ring
                enhancer = Enhancer(rate: ring.rate, channels: ring.channels, settings: settings)
            }
            if enhancer!.settings != settings { enhancer!.apply(settings) }
            if flush { enhancer!.reset() }
            if !pass(ring, &enhancer!) { usleep(Constants.pollMicroseconds) }
            let gain = enhancer!.effectiveGain
            condition.withLock { effectiveGain = gain }
        }
    }
}

// MARK: - Self-check (build.sh)

/// The filters against the figures worked out from the original, a ring as MacAmp makes it, and the sound checked
// MARK: - Help and About

/// The About window: the history and the remake
private let aboutParagraphs = [
    "ENHANCER 0.17 REMAKE",
    "HISTORY",
    "Enhancer 0.17 is a Winamp DSP plug-in by Adrian Iosif, released on 20 October 2001 with the line \"Take control of your sound!\". It was made for the PCs of its time: MP3s ripped at 128 kbps, small desktop speakers, and a Pentium 233 as the minimum for all its effects in stereo.",
    "It kept a loyal following: when later Winamp versions stopped loading it, Darren Owen (DrO) wrote a compatibility wrapper in 2013 that kept it alive. The original was never open source and its author's site is long gone.",
    "THE REMAKE",
    "In 2026, a quarter of a century later, this remake brought it to MacAmp. Its author was written to and didn't answer, so the original plug-in's code was reverse-engineered and its sound processing rebuilt step by step, with the same filters, curves and constants. A null test against the original, run in an emulator, matches it to within the last bit or two of 16-bit audio. The window is its own skin, remastered for Retina screens. The design and the sound are Adrian Iosif's; this is a tribute, not a replacement.",
]

/// The Help window: each setting, then and now
private let helpParagraphs = [
    "THE SETTINGS",
    "Each setting below: what it does, why it existed in 2001, and how to use it today.",
    "Volume: the most gain, -20 to +20 dB (the thumb's number x 4 - 20). An automatic gain pulls it back when the sound would clip, and a look-ahead limiter keeps every peak inside 16 bits; the thumb shows the gain in use, MAX the setting. Then: masters were quieter, so the default +8.8 dB had room. Now: music comes mastered loud, so keep it at 5 (0 dB) or lower, or the limiter works all the time and flattens the dynamics.",
    "Harmonic Bass: takes the bass below about 120 Hz, drives it through a curve that adds overtones, and mixes them back. The ear hears the overtones and rebuilds the low note even when the speaker can't play it (psychoacoustic bass). Then: for small PC speakers. Now: still useful on laptop speakers and earbuds; keep it low on big speakers and good headphones.",
    "Harmonic Bass Range: how hard the bass is driven, from 1 to 3 times, so how many overtones it gets.",
    "Drum Bass: a resonant band around 90 to 110 Hz on each side, which follows the punch of kick drums. Then and now: punch for the beat; a little goes a long way.",
    "Drum Bass Range: moves that band from about 89 to 113 Hz. Pick the pitch your speakers can play; on headphones any setting works.",
    "Dry Signal: the untouched sound, -20 to 0 dB. Lower it to hear more of the effects. Now: leave it at 10.",
    "Harmonic Treble: an exciter. It picks a band of highs and adds harmonics, so the top sounds brighter. Then: it restored the highs that 128 kbps MP3 had thrown away. Now: AAC and lossless files keep their highs, so use little or none, or it gets harsh; it still helps old low-bitrate files.",
    "Harmonic Treble Range: low settings work around 13 kHz (cymbals), high ones around 9 kHz (voices).",
    "Ambience: a reverb in the Schroeder and Moorer design, five combs and four diffusers per side, the right side longer for width. Then: a sense of space for dry PC sound. Now: it sounds a little metallic next to modern reverbs; a touch adds width on laptop speakers, otherwise leave it off.",
    "Ambience Range: how long the reverb lasts, from about 1 to 4 seconds.",
    "Power: off lets the sound through untouched. To compare fairly, match the loudness first: louder always seems better.",
    "Boost: cuts some of the low end, then lifts the level by 4 dB with a soft top, for a louder, more aggressive sound. Then: for quiet recordings. Now: rarely needed.",
    "Presets: the original's 36 settings, then three of ours for today's music: Modern master, AirPods Pro 3 and MacBook Pro speakers. Click one in the list to load it.",
]

/// The paragraphs wrapped to the window, a blank line between them
private func wrapped(_ paragraphs: [String]) -> [String] {
    paragraphs.enumerated().flatMap { index, paragraph in
        var lines = index == 0 ? [String]() : [""]
        var line = ""
        for word in paragraph.split(separator: " ") {
            if !line.isEmpty && line.count + 1 + word.count > Constants.helpColumns {
                lines.append(line)
                line = ""
            }
            line += line.isEmpty ? String(word) : " " + word
        }
        return lines + [line]
    }
}

private let helpLines = wrapped(helpParagraphs)
private let aboutLines = wrapped(aboutParagraphs)

private func selfTest() -> Bool {
    var failures: [String] = []
    func check(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
    func near(_ a: Double, _ b: Double, _ tolerance: Double) -> Bool { abs(a - b) <= tolerance }

    // The sections and the taper, against the numbers in the description
    let s1 = Section(frequencySquared: 62_500, rate: 44_100)
    check(near(s1.b0, 3.09875e-4, 1e-9) && near(s1.a1, 1.97665516, 1e-8) && near(s1.a2, 0.97697743, 1e-8), "S1")
    let s3 = Section(k: 1 / (0.2 * Double.pi * Double.pi), s: 5e-6, rho: 500, rate: 44_100)
    check(near(s3.b0, 2.00949e-4, 1e-9) && near(s3.a1, 1.98971692, 1e-8), "S3")
    let drum = Section(k: 1 / (2e-6 * Double.pi * Double.pi * 4 * 90 * 90), s: 2e-6, rho: 1300, rate: 44_100)
    check(near(drum.b0, 1.62929e-4, 1e-9) && near(drum.a1, 1.99073960, 1e-8), "drum section")
    check(taper(0) == 0 && near(taper(50), 0.2596, 1e-4) && taper(100) == 1, "taper")
    check([0, 1, 4, 5, 72, 96, 100].map(Overlay.label) == ["off", "1", "1", "1", "7", "10", "10"], "thumb labels")
    check(presets.count == 39 && presets.allSatisfy { $0.sliders.count == 10 && $0.sliders.allSatisfy((0...100).contains) }, "presets")
    // Every word kept, no line past the window
    for (lines, paragraphs) in [(helpLines, helpParagraphs), (aboutLines, aboutParagraphs)] {
        check(lines.allSatisfy { $0.count <= Constants.helpColumns }, "help width")
        check(lines.joined(separator: " ").split(separator: " ") == paragraphs.joined(separator: " ").split(separator: " "), "help words")
    }

    // A ring as MacAmp makes it: Power off leaves every sample as it was
    let frames = 1024, channels = 2
    let path = NSTemporaryDirectory() + "dsp_enhancer017-selftest.ring"
    let size = Constants.dataOffset + 2 * frames * channels * 4
    guard FileManager.default.createFile(atPath: path, contents: Data(count: size)),
          let handle = FileHandle(forUpdatingAtPath: path) else { return false }
    var header = Data()
    for value: UInt32 in [Constants.magic, Constants.version, 44_100, UInt32(channels), UInt32(frames), 4410] {
        withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
    }
    handle.write(header)
    handle.seek(toFileOffset: UInt64(Constants.dataOffset))
    var samples = Data()
    for _ in 0..<256 { for value: Float in [0.5, 0] { withUnsafeBytes(of: value) { samples.append(contentsOf: $0) } } }
    handle.write(samples)
    handle.seek(toFileOffset: UInt64(Constants.writtenOffset))
    withUnsafeBytes(of: UInt64(256)) { handle.write(Data($0)) }
    try? handle.close()
    defer { unlink(path) }
    guard let ring = Ring(path: path) else { return false }
    var off = Enhancer(rate: ring.rate, channels: channels, settings: Settings(power: false))
    check(pass(ring, &off) && ring.processed == 256 && !pass(ring, &off) && ring.output[510] == 0.5 && ring.output[511] == 0,
          "power off")

    /// The loudest sample of each side over the second half of a second of a tone, and the level at the end of a burst
    func run(_ settings: Settings, hz: Double, amplitude: Double, rate: Double = 44_100, seconds: Double = 1,
             burst: Double = .infinity) -> (peak: [Double], tail: Double) {
        var enhancer = Enhancer(rate: rate, channels: 2, settings: settings)
        let count = Int(rate * seconds)
        var top = [0.0, 0.0], tail = 0.0
        for n in 0..<count {
            let t = Double(n) / rate
            let v = t < burst ? Float(amplitude * sin(2 * Double.pi * hz * t)) : 0
            var frame: [Float] = [v, v]
            frame.withUnsafeMutableBufferPointer { enhancer.process($0.baseAddress!) }
            if n > count / 2 { top = [max(top[0], Double(abs(frame[0]))), max(top[1], Double(abs(frame[1])))] }
            if t > burst + 0.15 { tail = max(tail, Double(abs(frame[0]))) }
        }
        return (top, tail)
    }
    /// All effects off, Dry at 0 dB, Volume at 0 dB
    func plain(_ change: (inout Settings) -> Void = { _ in }) -> Settings {
        var settings = Settings(sliders: [50, 0, 50, 0, 50, 100, 0, 50, 0, 50])
        change(&settings)
        return settings
    }
    let flat = run(plain(), hz: 1_000, amplitude: 0.25).peak[0]
    check(near(flat, 0.25, 0.002), "all effects off: as it was (\(flat))")
    let bassOff = run(plain(), hz: 60, amplitude: 0.05).peak[0]
    let bassOn = run(plain { $0.sliders[1] = 100 }, hz: 60, amplitude: 0.05).peak[0]
    check(bassOn > 2 * bassOff, "Harmonic Bass raises the lows (\(bassOff) -> \(bassOn))")
    let drumOn = run(plain { $0.sliders[3] = 100 }, hz: 95, amplitude: 0.05).peak[0]
    check(drumOn > 1.5 * run(plain(), hz: 95, amplitude: 0.05).peak[0], "Drum Bass raises ~95 Hz (\(drumOn))")
    let trebleOn = run(plain { $0.sliders[6] = 100 }, hz: 11_000, amplitude: 0.05).peak[0]
    check(trebleOn > 1.5 * run(plain(), hz: 11_000, amplitude: 0.05).peak[0], "Harmonic Treble raises the highs (\(trebleOn))")
    check(run(plain { $0.sliders[8] = 100 }, hz: 1_000, amplitude: 0.25, burst: 0.2).tail > 0.001
          && run(plain(), hz: 1_000, amplitude: 0.25, burst: 0.2).tail == 0, "Ambience rings on after the sound")
    // Loud: Volume +20 dB on a full-scale tone stays inside 16 bits, with and without Boost, at 44.1 and 96 kHz
    for boost in [false, true] {
        for rate in [44_100.0, 96_000] {
            let settings = Settings(boost: boost, sliders: [100, 100, 100, 100, 100, 100, 100, 100, 100, 100])
            let loud = run(settings, hz: 80, amplitude: 1, rate: rate).peak
            // the sides differ (the crossed reverb), but neither passes 16 bits
            check(loud.allSatisfy { $0 <= 32_767 / Constants.scale } && loud.max()! > 0.5, "loud, boost \(boost), \(rate) Hz: \(loud)")
        }
    }
    // Ambience at every rate MacAmp may run: each reverb tap stays inside its comb, and a second of sound with the
    // longest tail plays through without reading past a buffer (it crashed at 22.05 kHz and below before)
    for rate in [8_000.0, 11_025, 16_000, 22_050, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000] {
        check(Reverb(rate: rate, right: false).tapsInside && Reverb(rate: rate, right: true).tapsInside, "reverb taps at \(rate) Hz")
        let wet = run(plain { $0.sliders[8] = 100; $0.sliders[9] = 100 }, hz: 1_000, amplitude: 0.25, rate: rate, burst: 0.2)
        check(wet.peak.allSatisfy(\.isFinite) && wet.tail.isFinite && wet.tail > 0, "Ambience at \(rate) Hz (\(wet.tail))")
    }
    let quiet = run(plain { $0.boost = true }, hz: 1_000, amplitude: 0.1).peak[0]
    check(quiet > 0.14, "Boost makes quiet louder (\(quiet))")
    for failure in failures { print("FAILED: \(failure)") }
    return failures.isEmpty
}

if CommandLine.arguments.contains("--selftest") {
    let ok = selfTest()
    print(ok ? "dsp_enhancer017 self-test passed" : "dsp_enhancer017 self-test FAILED")
    exit(ok ? 0 : 1)
}
Plugin().run()
