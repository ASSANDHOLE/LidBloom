#if DEBUG
import CoreGraphics
import Foundation
import LidBloomCore

/// Debug settings preview. LIDBLOOM_SIMULATE=1 substitutes this emitter and a
/// synthetic sound source. The lid preview uses the measured spring curve in
/// docs/corebrightnessd.md. Hardware timing and keyboard behavior require a live check.
@MainActor
final class SimulatedEmitterService: LightEmitterService {
    let hardware = SimulatedHardware()
    private var mode = 2 { didSet { hardware.isOn = mode != 0 } }
    private var fadeDuration = 0.0
    private var state = 2
    private var lastStateSent = 2
    private var fade: (from: Double, start: Double, length: Double)?
    private var restingLevel = 1.0

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private var level: Double {
        guard let fade else { return restingLevel }
        let end: Double = state == 2 ? 1 : 0
        let s = (now - fade.start) / fade.length
        return fade.from + (end - fade.from) * Self.progress(s)
    }

    /// The hardware's fade curve: a critically damped spring (as `FakeDaemon.progress`).
    private static func progress(_ s: Double) -> Double {
        let k = 6.51
        return s >= 1 ? 1 : 1 - (1 + k * s) * exp(-k * s)
    }

    func value(forKey key: String) -> Any? {
        switch key {
        case "LEBacklightMode": NSNumber(value: mode)
        case "DisplayLogicalState": NSNumber(value: lastStateSent)
        case "LEPWMState": ["Factor": NSNumber(value: level)]
        default: nil
        }
    }

    func setValue(_ value: NSNumber, forKey key: String) -> Bool {
        switch key {
        case "LEBacklightMode": mode = value.intValue
        case "LEPWMFactorFadeDuration": fadeDuration = value.doubleValue
        case "DisplayLogicalState":
            lastStateSent = value.intValue
            guard value.intValue != state else { break }
            let from = level
            restingLevel = from
            state = value.intValue
            // 0 is the daemon's automatic duration, about 0.3 s.
            fade = (from, now, fadeDuration > 0 ? fadeDuration : 0.3)
        default: break
        }
        return true
    }

    func setKeyboardValue(_ value: NSNumber, forKey key: String) {
        if key == "DisplayLogicalState" { lastStateSent = value.intValue }
    }

    func setDisplaysValue(_ value: NSNumber, forKey key: String) {}
}

/// What the status reader sees with the simulated logo: a logo that's there, on or off as the simulated
/// daemon's setting says, and the real built-in display's sleep state.
final class SimulatedHardware: HardwareReading, @unchecked Sendable {
    private let lock = NSLock()
    private var _isOn = true
    var isOn: Bool {
        get { lock.withLock { _isOn } }
        set { lock.withLock { _isOn = newValue } }
    }

    func nvramValue(forKey key: String) -> Data? {
        key == LogoHardware.nvramKey ? Data((isOn ? "true" : "false").utf8) : nil
    }

    func serviceProperties(named name: String) -> [String: Any]? {
        guard name == LogoHardware.pwmDeviceName else { return nil }
        return ["enabled": isOn && isBuiltInDisplayAwake() != false, "high-period": 201, "low-period": 759]
    }

    func isBuiltInDisplayAwake() -> Bool? {
        // A Mac without a built-in display (e.g. a Mac mini) counts as awake.
        Self.hasBuiltInDisplay ? SystemHardware().isBuiltInDisplayAwake() : true
    }

    func isExternalDisplayAwake() -> Bool? { SystemHardware().isExternalDisplayAwake() }

    private static let hasBuiltInDisplay: Bool = {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) != 0 }
    }()
}

@MainActor private final class SimulatedSound: SoundLevelSource {
    private var settings = MusicSettings()
    func configure(_ settings: MusicSettings) { self.settings = settings }
    func start() throws {}
    func stop() {}
    var loudness: Double {
        let t = ProcessInfo.processInfo.systemUptime
        let pace: Double = switch settings.source {
        case .beat: 0.56
        case .bass: 0.95
        case .treble: 0.38
        case .volume: 1.45
        }
        let phase = t.truncatingRemainder(dividingBy: pace)
        return (0.5 + settings.sensitivity / 2) * exp(-2 * phase / settings.fadeOut)
    }
}

extension LogoController {
    /// The controller with the simulated logo in place of the real one.
    static func simulated() -> LogoController {
        let service = SimulatedEmitterService()
        return LogoController(
            reader: LogoStatusReader(hardware: service.hardware),
            emitter: LightEmitter(service: service, clock: LightEmitter.uptime),
            soundSource: SimulatedSound()
        )
    }
}
#endif
