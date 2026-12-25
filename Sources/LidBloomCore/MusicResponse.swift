import Foundation

public enum MusicSource: String, CaseIterable, Codable, Sendable {
    case beat = "Beat", bass = "Bass", treble = "Treble", volume = "Volume"

    public var detail: String {
        switch self {
        case .beat: "Flashes on drum hits and sharp accents."
        case .bass: "Follows deep kicks and sustained bass notes."
        case .treble: "Picks up hi-hats, cymbals and bright accents."
        case .volume: "Follows the overall loudness of the mix."
        }
    }
}

public enum QuietLight: String, CaseIterable, Codable, Sendable {
    case steady = "Steady", breathe = "Breathe", pulse = "Pulse", heartbeat = "Heartbeat", dark = "Dark"

    public var effect: LogoEffect {
        switch self {
        case .steady, .dark: .none
        case .breathe: .breathe
        case .pulse: .pulse
        case .heartbeat: .heartbeat
        }
    }
}

public enum ListeningMode: String, CaseIterable, Codable, Sendable {
    case automatic = "Auto"
    case always = "Always"
}

public struct MusicSettings: Codable, Equatable, Sendable {
    public var listening = ListeningMode.automatic
    public var source: MusicSource = .beat
    public var sensitivity = 0.73
    public var fadeOut = 0.28
    public var idle = QuietLight.steady
    /// Fraction of the active peak, including a battery-driven peak.
    public var idleBrightness = 0.4
    public var idleDelay = 1.5
    /// Fractions of the entire LED range per second. Zero disables that limit.
    public var maxRise = 12.0
    public var maxFall = 8.0
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        listening = try c.decodeIfPresent(ListeningMode.self, forKey: .listening) ?? .automatic
        source = try c.decode(MusicSource.self, forKey: .source)
        sensitivity = try c.decode(Double.self, forKey: .sensitivity)
        fadeOut = try c.decode(Double.self, forKey: .fadeOut)
        idle = try c.decodeIfPresent(QuietLight.self, forKey: .idle) ?? idle
        idleBrightness = try c.decodeIfPresent(Double.self, forKey: .idleBrightness) ?? idleBrightness
        idleDelay = try c.decodeIfPresent(Double.self, forKey: .idleDelay) ?? idleDelay
        maxRise = try c.decodeIfPresent(Double.self, forKey: .maxRise) ?? maxRise
        maxFall = try c.decodeIfPresent(Double.self, forKey: .maxFall) ?? maxFall
    }
}

/// Per-channel two-pole bass and treble filters. Keep filter state across IO buffers
/// and calculate energy before merging channels so opposite stereo phases don't cancel.
public struct BandMeter: Sendable {
    private var bass1 = 0.0, bass2 = 0.0, low1 = 0.0, low2 = 0.0
    private let bassRate: Double
    private let trebleRate: Double

    public init(sampleRate: Double) {
        bassRate = 1 - exp(-2 * .pi * 170 / sampleRate)
        trebleRate = 1 - exp(-2 * .pi * 3500 / sampleRate)
    }

    public mutating func add(_ sample: Double, to energy: inout MusicEnergy) {
        bass1 += bassRate * (sample - bass1)
        bass2 += bassRate * (bass1 - bass2)
        low1 += trebleRate * (sample - low1)
        let high = sample - low1
        low2 += trebleRate * (high - low2)
        let treble = high - low2
        energy.full += sample * sample
        energy.bass += bass2 * bass2
        energy.treble += treble * treble
        energy.samples += 1
    }
}

public struct MusicEnergy: Sendable {
    public fileprivate(set) var full = 0.0, bass = 0.0, treble = 0.0
    public fileprivate(set) var samples = 0
    public init() {}

    /// Full-mix RMS above -60 dBFS. Silence is independent of the selected band
    /// and of the envelope's release, including between two detected beats.
    public var audible: Bool { samples > 0 && full > 0.000001 * Double(samples) }
}

/// Detect attacks against a slower moving baseline. A short peak hold keeps a hit
/// observable across the 30 ms lighting clock even for very small audio buffers.
public struct MusicResponse: Sendable {
    private var meter = LoudnessMeter()
    private var baseline = 0.0, beat = 0.0, cooldown = 0.0
    private var previousSource: MusicSource?
    public private(set) var loudness = 0.0

    public init() {}

    public mutating func add(_ energy: MusicEnergy, seconds dt: Double, settings: MusicSettings) {
        guard energy.samples > 0, dt > 0 else { return }
        if previousSource != settings.source {
            self = MusicResponse()
            previousSource = settings.source
        }
        let sensitivity = min(1, max(0, settings.sensitivity))
        let release = min(1, max(0.08, settings.fadeOut))
        let n = Double(energy.samples)
        let full = sqrt(energy.full / n)
        let bass = sqrt(energy.bass / n)
        let high = sqrt(energy.treble / n)
        let value: Double
        switch settings.source {
        case .volume: value = full
        case .bass: value = bass
        case .treble: value = high * 1.5
        case .beat: value = full + 0.7 * bass + 0.3 * high
        }
        meter.range = 10 + 25 * sensitivity
        meter.release = release * 8.686 / meter.range
        meter.add(rms: value, seconds: dt)

        if settings.source == .beat {
            let ratio = value / max(0.001, baseline)
            baseline += (value - baseline) * (1 - exp(-dt / 0.14))
            cooldown -= dt
            let threshold = 2.65 - 1.42 * sensitivity
            if cooldown <= 0, ratio > threshold, value > 0.002 {
                beat = meter.loudness * min(1, 0.55 + 0.65 * (ratio - threshold))
                cooldown = 0.14
            } else if cooldown < 0.085 {
                beat *= exp(-3 * dt / release)
            }
            loudness = beat < 0.01 ? 0 : beat
        } else {
            // Keep out-of-band bleed from being amplified to full scale by normalization.
            let share = settings.source == .volume ? 1.0 : min(1, value / max(0.0001, full) * (2 + 6 * sensitivity))
            let target = meter.loudness * share
            loudness = max(target, loudness * exp(-3 * dt / release))
            if loudness < 0.01 { loudness = 0 }
        }
    }
}
